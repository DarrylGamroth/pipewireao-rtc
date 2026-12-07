module MediaSessionTransportTests
using Test, PipeWireAORTC, PipeWireAO, Clocks
const S = PipeWireAORTC.MediaSession

struct OpenCore end
Base.isopen(::OpenCore) = true
mutable struct Runtime
    clock::Clocks.CachedNanoClock
    source_clock::Clocks.CachedNanoClock
    core::OpenCore
    transport_error::Union{Nothing,String}
    parameters_io::Dict{Tuple{UInt32,Cint},S.Parameters}
    barriers::Dict{Cint,S.Barrier}
    machine::S.Machine{Clocks.CachedNanoClock}
end
function runtime()
    clock = Clocks.CachedNanoClock(-100)
    return Runtime(
        clock,
        Clocks.CachedNanoClock(-100),
        OpenCore(),
        nothing,
        Dict{Tuple{UInt32,Cint},S.Parameters}(),
        Dict{Cint,S.Barrier}(),
        S.Machine(1; clock),
    )
end

@testset "Owned observation queue bounds and order" begin
    first = S.CoreDone(UInt32(0), Cint(1))
    second = S.CoreError(UInt32(0), Cint(2), "remote failure")
    queue = S.EventQueue(2)
    @test S.next_event!(queue) === nothing
    @test S.stage!(queue, first)
    @test S.stage!(queue, second)
    @test !S.stage!(queue, first)
    overflow = something(queue.overflow)
    @test overflow.event === S.CoreDone && overflow.records == 2
    @test overflow.event_bytes == S.event_size(first)
    @test overflow.bytes == S.event_size(first) + S.event_size(second)
    @test occursin("2/2 records", S.observation_overflow_message(queue, overflow))
    @test S.next_event!(queue) === first
    @test S.stage!(queue, first)
    @test S.next_event!(queue) === second
    @test S.next_event!(queue) === first
    @test queue.count == queue.bytes == 0
    @test queue.overflow === overflow

    large = S.ParamReceived(UInt32(1), Cint(1), SPA.PARAM_PROPS, Pod("x"^4096))
    queue = S.EventQueue(2; byte_limit = S.event_size(first))
    @test !S.stage!(queue, large)
    @test queue.count == queue.bytes == 0
    overflow = something(queue.overflow)
    @test overflow.event === S.ParamReceived && overflow.records == overflow.bytes == 0
    @test overflow.event_bytes == S.event_size(large)
    @test occursin("rejected ParamReceived", S.observation_overflow_message(queue, overflow))
    @test !S.stage!(queue, large)
    @test queue.overflow === overflow
    @test S.stage!(queue, first)
    @test queue.bytes == S.event_size(first)
    @test S.next_event!(queue) === first
    @test queue.bytes == 0
    @test_throws ArgumentError S.EventQueue(0)
    @test_throws ArgumentError S.EventQueue(1; byte_limit = 0)
end

@testset "Enumeration and core barriers require exact sequences" begin
    r = runtime()
    pending = S.Parameters(SPA.PARAM_PROPS, Pod[], 0, nothing)
    r.parameters_io[(UInt32(4), Cint(7))] = pending
    pod = Pod(Int32(5))
    S.update!(r, S.ParamReceived(UInt32(4), Cint(8), SPA.PARAM_PROPS, pod))
    @test isempty(pending.records)
    S.update!(r, S.ParamReceived(UInt32(4), Cint(7), SPA.PARAM_PROPS, pod))
    @test only(pending.records) === pod
    @test pending.bytes == sizeof(pod)
    @test !S.parameter_error!(r, UInt32(5), Cint(7), "other object")
    @test S.parameter_error!(r, UInt32(4), Cint(7), "refused")
    @test pending.error == "refused"
    S.update!(r, S.ParamReceived(UInt32(4), Cint(7), SPA.PARAM_FORMAT, pod))
    @test pending.error == "parameter enumeration identity changed"

    barrier = S.Barrier(false, nothing)
    r.barriers[Cint(9)] = barrier
    S.update!(r, S.CoreDone(UInt32(1), Cint(9)))
    S.update!(r, S.CoreDone(UInt32(0), Cint(10)))
    @test !barrier.done
    S.update!(r, S.CoreDone(UInt32(0), Cint(9)))
    @test barrier.done
    S.update!(r, S.CoreError(UInt32(0), Cint(9), "sync refused"))
    @test barrier.error == "sync refused" && r.transport_error === nothing
end

@testset "Link negotiation wakes on native progress and cancellation" begin
    r = runtime()
    first = something(r.machine.effect)
    ticket = S.EffectTicket(
        first.session, first.epoch, first.serial, first.operation, first.origin,
        first.deadline, S.ConnectLinks(), nothing,
    )
    for cancel in (false, true)
        job = S.Job(ticket, false)
        checked = Ref(0)
        waiting = @async try
            S.await_condition!(r, job) do
                checked[] += 1
                checked[] == 2
            end
        catch err
            err
        end
        yield()
        @test checked[] == 1 && !istaskdone(waiting)
        if cancel
            S.cancel_job!(job)
            @test fetch(waiting) isa S.Cancelled
            @test checked[] == 1
        else
            notify(job.link_progress)
            @test fetch(waiting) === true
            @test checked[] == 2
        end
    end
end

@testset "Transport sends validate fresh signed time and cancellation" begin
    r = runtime()
    ticket = something(r.machine.effect)
    job = S.Job(ticket, false)
    @test S.now(r) == -100
    @test S.check_job(r, job) === nothing
    # Advancing only the source clock proves that a cached duty-cycle timestamp
    # cannot authorize a send after the absolute request deadline.
    Clocks.update!(r.source_clock, ticket.deadline)
    @test_throws ArgumentError S.check_job(r, job)
    Clocks.update!(r.source_clock, Int64(-100))
    job.cancelled = true
    @test_throws S.Cancelled S.check_job(r, job)
    job.cancelled = false
    r.transport_error = "core disconnected"
    @test_throws ArgumentError S.check_job(r, job)
end

struct SendingProxy
    sent::Base.RefValue{Bool}
end
struct SendingRuntime{M}
    clock::Clocks.CachedNanoClock
    source_clock::Clocks.CachedNanoClock
    core::OpenCore
    transport_error::Nothing
    machine::M
    proxy::SendingProxy
end
S.find_object(runtime::SendingRuntime, ::UInt64) = (; runtime.proxy)
S.assert_identity!(runtime::SendingRuntime, ::UInt64) =
    Clocks.update!(runtime.source_clock, something(runtime.machine.effect).deadline)
PipeWireAO.set_param!(proxy::SendingProxy, ::UInt32, ::Pod) = (proxy.sent[] = true; nothing)

@testset "Expiry during identity validation prevents the native send" begin
    for send in (S.setparam!, S.queryparam!)
        clock = Clocks.CachedNanoClock(-100)
        machine = S.Machine(1; clock)
        runtime = SendingRuntime(
            clock,
            Clocks.CachedNanoClock(-100),
            OpenCore(),
            nothing,
            machine,
            SendingProxy(Ref(false)),
        )
        job = S.Job(something(machine.effect), false)
        @test_throws ArgumentError send(runtime, job, UInt64(1), "Props", Pod(nothing))
        @test Clocks.time_nanos(runtime.source_clock) == job.ticket.deadline
        @test !runtime.proxy.sent[]
    end
end

struct OwnerProxy{M}
    owner::Task
    machine::M
    sends::Base.RefValue{Int}
    payload::Base.RefValue{Pod}
    failure::Union{Nothing,ArgumentError,InterruptException}
end
function PipeWireAO.set_param!(proxy::OwnerProxy, ::UInt32, pod::Pod)
    @assert current_task() === proxy.owner
    @assert proxy.machine.mutated
    proxy.sends[] += 1
    proxy.payload[] = pod
    proxy.failure === nothing || throw(proxy.failure)
    return nothing
end

mutable struct OwnerRuntime{M}
    owner::Task
    source_clock::Clocks.CachedNanoClock
    core::OpenCore
    transport_error::Nothing
    machine::M
    active_job::S.Job
    proxy::OwnerProxy{M}
    bound::Base.RefValue{Bool}
end
S.find_object(runtime::OwnerRuntime, ::UInt64) = (; runtime.proxy)
function S.assert_identity!(runtime::OwnerRuntime, ::UInt64)
    runtime.bound[] || throw(ArgumentError("binding changed"))
    return nothing
end

function owner_runtime(; failure = nothing, quit = false)
    clock = Clocks.CachedNanoClock(Int64(0))
    machine = S.Machine(1; clock, installed = true)
    for _ in 1:10
        S.complete!(machine, S.current_effect(machine))
    end
    command = quit ? S.Request(S.Quit()) : S.Request(S.SetProperties(); token = 7, payload = "graph")
    S.submit!(machine, command)
    owner = current_task()
    job = S.Job(S.current_effect(machine), false)
    return OwnerRuntime(
        owner, Clocks.CachedNanoClock(Int64(0)), OpenCore(), nothing, machine, job,
        OwnerProxy(owner, machine, Ref(0), Ref(Pod(nothing)), failure), Ref(true),
    )
end

const WRITE = S.SetParam(UInt64(1), SPA.PARAM_PROPS, Pod(nothing))

function request_write(r, request = WRITE, job = r.active_job)
    try
        return S.request_effect!(r, job, request)
    catch err
        return err
    end
end

function worker_result(worker)
    timedwait(() -> istaskdone(worker), 5) === :ok || error("effect task stayed blocked")
    return fetch(worker)
end

@testset "The owner records submission before executing the write" begin
    for failure in (nothing, ArgumentError("native write failed"), InterruptException())
        r = owner_runtime(; failure)
        worker = @async request_write(r)
        try
            yield()
            @test !istaskdone(worker) && r.proxy.sends[] == 0 && !r.machine.mutated
            foreign = @async try
                S.service_effect_request!(r)
            catch err
                err
            end
            @test worker_result(foreign) isa Exception
            @test r.proxy.sends[] == 0 && !r.machine.mutated
            @test S.service_effect_request!(r) == 1
            # The next turn cannot submit again, even before the worker wakes.
            @test S.service_effect_request!(r) == 0
            @test r.proxy.sends[] == 1 && r.machine.mutated
            @test worker_result(worker) === failure

            # A native error can follow submission. Quit must still say the
            # previous operation's outcome is unknown.
            S.submit!(r.machine, S.Request(S.Quit()))
            reply = only(S.take_replies!(r.machine))
            @test reply.token == 7 && reply.error == "Cancelled by shutdown" && reply.unknown
        finally
            S.cancel_job!(r.active_job)
        end
    end
end

@testset "An unapproved write retires without possible mutation" begin
    for reason in (:quit, :retired, :effect_deadline, :control_deadline, :binding)
        r = owner_runtime()
        job = r.active_job
        control_deadline = job.ticket.deadline - Int64(1)
        @test 0 < control_deadline < job.ticket.deadline
        request = reason === :control_deadline ?
            S.SetParam(WRITE.handle, WRITE.param, WRITE.pod, control_deadline) : WRITE
        worker = @async request_write(r, request)
        try
            yield()
            @test !istaskdone(worker) && r.proxy.sends[] == 0 && !r.machine.mutated
            if reason in (:quit, :retired)
                S.submit!(r.machine, S.Request(S.Quit()))
                @test S.take_cancelled!(r.machine) === job.ticket
                reason === :quit && S.cancel_job!(job)
                reply = only(S.take_replies!(r.machine))
                @test reply.token == 7 && !reply.unknown
            elseif reason === :effect_deadline
                Clocks.update!(r.source_clock, job.ticket.deadline)
            elseif reason === :control_deadline
                Clocks.update!(r.source_clock, control_deadline)
            else
                r.bound[] = false
            end
            S.service_effect_request!(r)
            @test !r.machine.mutated && r.proxy.sends[] == 0
            @test worker_result(worker) isa (reason in (:quit, :retired) ? S.Cancelled : ArgumentError)
        finally
            S.cancel_job!(job)
        end
    end
end

@testset "An expired write reports an unknown outcome only after submission" begin
    C = S.ControlCodec
    controller = C.ControllerIdentity(UInt32(11), UInt64(12), Int64(13))
    identity = S.Identity(11, 12, 13, 14)
    for submitted in (false, true)
        runtime = owner_runtime()
        job = runtime.active_job
        machine = runtime.machine
        gate = S.Ingress.Gate(machine.session; clock = machine.clock, owner_pid = 19)
        S.Ingress.controllers!(gate, [S.Ingress.Controller(identity, "client")])
        S.Ingress.take_actions!(gate)
        command = S.RunnerCodec.RunnerCommand(
            :properties_set, "graph", Dict("algorithm:gain" => S.RunnerCodec.RunnerScalar(:int, Int32(1))),
        )
        header = C.RequestHeader(controller, Int64(machine.session), Int64(7), job.ticket.operation,
                                 S.SESSION_EFFECT_TIMEOUT_NS + Int64(1))
        S.Ingress.receive!(gate, S.RunnerCodec.encode_request(header, command), Int64(0))
        ticket = only(action.ticket for action in S.Ingress.take_actions!(gate)
                      if action isa S.Ingress.DispatchRequest)
        if submitted
            worker = @async request_write(runtime)
            yield()
            @test S.service_effect_request!(runtime) == 1
            @test worker_result(worker) === nothing
        end
        worker = @async request_write(runtime)
        try
            yield()
            Clocks.update!(runtime.source_clock, job.ticket.deadline)
            @test S.service_effect_request!(runtime) == 1
            error = worker_result(worker)
            @test error isa ArgumentError
            @test runtime.proxy.sends[] == Int(submitted)

            # The owner consumes the worker failure before ticking the machine.
            Clocks.update!(machine.clock, job.ticket.deadline)
            S.fail!(machine, job.ticket, sprint(showerror, error); submitted = false)
            for _ in 1:3
                S.effect_pending(machine) || break
                S.complete!(machine, S.current_effect(machine))
            end
            reply = only(S.take_replies!(machine))
            @test reply.unknown == submitted
            @test job.ticket.deadline < ticket.deadline
            S.Ingress.tick!(gate)
            S.Ingress.complete!(gate, ticket, S.reply_pod(ticket, reply); unknown = reply.unknown)
            wire = S.SessionCodec.decode_completion(gate.completion)
            expected = "ArgumentError: session effect expired" * (submitted ? "; effect outcome unknown" : "")
            @test wire.error.message == expected
        finally
            S.cancel_job!(job)
        end
    end
end

@testset "The native envelope uses the time remaining when the owner sends" begin
    C = PipeWireAORTC.ControlCodec
    B = PipeWireAORTC.OwnerBootstrapCodec
    profile, command = B.PROFILE, B.Command(:connect)
    deadline = Int64(100)
    t = C.ControllerIdentity(UInt32(21), UInt64(22), Int64(23))
    op = S.ControlClient.operation_id(profile, command)
    for (initial, elapsed, remaining) in ((100, 37, 63), (45, 37, 45), (100, 100, 0))
        r = owner_runtime()
        header = C.RequestHeader(t, Int64(24), Int64(25), op, Int64(initial))
        request = S.SendOwnerCommand(UInt64(1), deadline, profile, command, header)
        worker = @async request_write(r, request)
        try
            yield()
            @test r.proxy.sends[] == 0 && !r.machine.mutated
            Clocks.update!(r.source_clock, Int64(elapsed))
            @test S.service_effect_request!(r) == 1
            result = worker_result(worker)
            if remaining == 0
                @test result isa ArgumentError
                @test r.proxy.sends[] == 0 && !r.machine.mutated
            else
                @test result === nothing && r.proxy.sends[] == 1
                sent, payload = C.decode_request(r.proxy.payload[])
                @test sent == C.RequestHeader(t, header.endpoint_instance, header.token, op, Int64(remaining))
                @test S.ControlClient.decode_request(profile, sent, payload) === command
            end
        finally
            S.cancel_job!(r.active_job)
        end
    end
end

@testset "Concurrent workers can submit on one job and all wake on cancellation" begin
    for cancel in (false, true)
        r = owner_runtime()
        workers = [@async request_write(r) for _ in 1:3]
        try
            yield()
            @test all(worker -> !istaskdone(worker), workers)
            @test r.proxy.sends[] == 0
            if cancel
                S.cancel_job!(r.active_job)
                @test all(worker -> worker_result(worker) isa S.Cancelled, workers)
                @test !r.machine.mutated && r.proxy.sends[] == 0
            else
                @test timedwait(5) do
                    S.service_effect_request!(r)
                    all(istaskdone, workers)
                end === :ok
                @test r.proxy.sends[] == length(workers) && r.machine.mutated
                @test all(worker -> worker_result(worker) === nothing, workers)
            end
        finally
            S.cancel_job!(r.active_job)
        end
    end
end

@testset "A retired job cannot post into the reused effect request slot" begin
    r = owner_runtime()
    first = r.active_job
    slot = first.requests
    S.submit!(r.machine, S.Request(S.Quit()))
    @test S.take_cancelled!(r.machine) === first.ticket
    r.active_job = S.Job(S.current_effect(r.machine), false, slot)
    current = @async request_write(r)
    try
        yield()
        @test !istaskdone(current)
        stale = @async request_write(r, WRITE, first)
        @test worker_result(stale) isa S.Cancelled
        @test r.proxy.sends[] == 0 && !r.machine.mutated
        @test S.service_effect_request!(r) == 1
        @test worker_result(current) === nothing && r.proxy.sends[] == 1
        @test slot.request === nothing
    finally
        S.cancel_job!(r.active_job)
    end
end

@testset "Quit retains acknowledged progress and the first unsubmitted target" begin
    r = owner_runtime(; quit = true)
    job = r.active_job
    first = S.QuitTarget(:source, "first", UInt32(1), UInt64(21), UInt32(321), Int64(101))
    second = S.QuitTarget(:source, "second", UInt32(2), UInt64(22), UInt32(322), Int64(102))
    worker = @async try
        S.request_effect!(r, job, first)
        S.request_effect!(r, job, WRITE)
        S.request_effect!(r, job, S.QuitTargetAcknowledged())
        S.request_effect!(r, job, second)
        S.request_effect!(r, job, WRITE)
    catch err
        err
    end
    try
        yield()
        @test isempty(r.machine.quit_targets) && r.proxy.sends[] == 0
        for progress in (true, false, true, true)
            @test S.service_effect_request!(r, !progress) == 0
            @test S.service_effect_request!(r, progress) == 1
            yield()
        end
        @test !istaskdone(worker) && r.proxy.sends[] == 1

        S.required_lost!(r.machine, "required native owner disappeared")
        @test S.take_cancelled!(r.machine) === job.ticket
        S.cancel_job!(job)
        @test worker_result(worker) isa S.Cancelled
        @test r.proxy.sends[] == 1
        failure = r.machine.quit_failure
        @test failure.submitted && failure.ticket === job.ticket
        @test [(a.target, a.submitted, a.acknowledged) for a in failure.targets] ==
            [(first, true, true), (second, false, false)]
        @test S.current_effect(r.machine).effect isa S.Disconnect
    finally
        S.cancel_job!(job)
    end
end

function measure_write_handoff()
    r = owner_runtime()
    start = Base.Event()
    rounds = 10
    worker = @async begin
        wait(start)
        for _ in 1:rounds
            S.request_effect!(r, r.active_job, WRITE)
        end
    end
    try
        yield()
        @assert r.proxy.sends[] == 0 && !r.machine.mutated
        stats = @timed begin
            notify(start)
            for _ in 1:rounds
                yield()
                @assert S.service_effect_request!(r) == 1
            end
            yield()
        end
        @assert r.proxy.sends[] == rounds && r.machine.mutated
        @assert worker_result(worker) === nothing
        return stats.bytes, Base.gc_alloc_count(stats.gcstats)
    finally
        S.cancel_job!(r.active_job)
        notify(start)
    end
end

@testset "Warmed write handoff allocates zero bytes" begin
    # Reuse the Job, worker and owned Pod across writes.
    measure_write_handoff()
    @test measure_write_handoff() == (0, 0)
end

end

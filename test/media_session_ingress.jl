module MediaSessionIngressTests
using Test, PipeWireAO, PipeWireAORTC
import Clocks
import PipeWireAORTC: ControlCodec, ControlClient, RunnerCodec, SessionCodec
module Session
import PipeWireAORTC.MediaSession: Identity,
    QUIT_OPERATION,
    SESSION_STOP_OPERATION,
    START_GROUP_OPERATION,
    STATUS_OPERATION,
    GROUPS_OPERATION,
    PROPERTIES_OPERATION,
    PROPERTY_GENERATION_OPERATION,
    PARAMETER_GENERATION_OPERATION,
    PROPERTIES_SET_OPERATION,
    STOP_GROUP_OPERATION
include(joinpath(@__DIR__, "..", "src", "media_session", "ingress.jl"))
end
const I = Session.Ingress
const S = PipeWireAORTC.MediaSession
const C = ControlCodec
const R = RunnerCodec
const SPA = PipeWireAO.SPA
const CONTROLLER = C.ControllerIdentity(UInt32(11), UInt64(12), Int64(13))
const FACTS = I.Controller(S.Identity(11, 12, 13, 14), "client")
str(values::Pod...) = SPA.Struct(Pod[values...])
function select_actions(::Type{T}, actions) where {T}
    selected = T[]
    for action in actions
        add_selected!(selected, action)
    end
    return selected
end
add_selected!(selected::Vector{T}, action::T) where {T} = (push!(selected, action); nothing)
add_selected!(selected, action) = nothing
function gate()
    clock = Clocks.CachedNanoClock(Int64(10_000_000_000))
    g = I.Gate(17; clock, owner_pid = 19)
    @test length(I.take_actions!(g)) == 1
    I.controllers!(g, [FACTS])
    @test length(I.take_actions!(g)) == 1
    return g, clock
end
function request(
    token,
    operation = :groups,
    args...;
    budget = Int64(5_000_000_000),
    controller = CONTROLLER,
    endpoint = Int64(17),
)
    command = R.RunnerCommand(operation, args...)
    return R.encode_request(
        C.RequestHeader(
            controller, endpoint, Int64(token), R.operation_id(command), budget
        ),
        command,
    )
end
function write_request(token; budget = Int64(5_000_000_000), value = Int32(1))
    command = R.RunnerCommand(
        :properties_set, "graph", Dict("algorithm:gain" => R.RunnerScalar(:int, value))
    )
    return R.encode_request(
        C.RequestHeader(CONTROLLER, Int64(17), Int64(token), UInt32(13), budget), command
    )
end
function reply(ticket; failure = false, quit = false)
    header = C.ReplyHeader(
        ticket.header.controller,
        Int64(17),
        ticket.header.token,
        ticket.header.operation,
        Int32(failure ? -5 : 0),
    )
    payload = if failure
        str(Pod("session"), Pod("cancelled"), Pod(SPA.Id(UInt32(3))))
    elseif quit
        str(Pod(SPA.Id(UInt32(1))), Pod(SPA.Id(UInt32(1))), Pod(str(Pod(true))))
    elseif ticket.header.operation == 13
        str(
            Pod(SPA.Id(UInt32(3))),
            Pod(SPA.Id(UInt32(6))),
            Pod(str(Pod("graph"), Pod(str()), Pod(false))),
        )
    elseif ticket.header.operation == 14
        str(
            Pod(SPA.Id(UInt32(3))),
            Pod(SPA.Id(UInt32(6))),
            Pod(str(Pod("graph"), Pod("matrix"), Pod(nothing), Pod(false))),
        )
    else
        str(Pod(SPA.Id(UInt32(3))), Pod(SPA.Id(UInt32(2))), Pod(str(Pod(str()))))
    end
    C.encode_completion(header, payload; endpoint = :lifecycle)
end
function admit!(g, pod; received = Int64(10_000_000_000))
    I.receive!(g, pod, received)
    return I.take_actions!(g)
end
rejection(g) = first(C.decode_rejection(g.rejection; endpoint = :lifecycle))
completion(g) = first(C.decode_completion(g.completion; endpoint = :lifecycle))
@testset "pure ingress validation and retained terminal records" begin
    g, clock = gate()
    initial = g.completion
    actions = admit!(g, nothing)
    @test rejection(g).controller === nothing && rejection(g).result == -22
    @test g.completion == initial
    @test isempty(select_actions(I.DispatchRequest, actions))
    @test rejection(g).operation == 0
    @test isempty(
        select_actions(I.DispatchRequest, admit!(g, request(1; endpoint = Int64(18))))
    )
    @test rejection(g).result == -116
    actions = admit!(g, request(1))
    ticket = only(select_actions(I.DispatchRequest, actions)).ticket
    @test ticket.controller == FACTS.identity
    @test ticket.deadline == Int64(15_000_000_000)
    @test g.last_token == 1
    @test isempty(select_actions(I.DispatchRequest, admit!(g, request(1))))
    @test length(select_actions(I.PublishRecords, admit!(g, request(1)))) == 1
    @test isempty(select_actions(I.DispatchRequest, admit!(g, request(2))))
    @test rejection(g).result == -16
    @test g.pending === ticket
    I.complete!(g, ticket, reply(ticket))
    @test length(select_actions(I.PublishRecords, I.take_actions!(g))) == 1
    @test g.pending === nothing && completion(g).token == 1
    terminal = g.completion
    @test isempty(select_actions(I.DispatchRequest, admit!(g, request(1))))
    @test g.completion == terminal
    admit!(g, request(1; budget = Int64(4_000_000_000)))
    @test rejection(g).result == -116
    @test g.completion == terminal
    admit!(g, request(2; budget = Int64(60_000_000_001)))
    @test rejection(g).result == -22
    @test rejection(g).controller === nothing
    Clocks.update!(clock, Int64(20_000_000_000))
    admit!(g, request(2); received = Int64(10_000_000_000))
    @test rejection(g).result == -110
    @test g.last_token == 1
    I.state!(g, R.Fault)
    @test length(select_actions(I.PublishRecords, I.take_actions!(g))) == 1
    @test_throws MethodError I.state!(g, UInt32(6))
end
@testset "controller proof and sticky retirement" begin
    g, _ = gate()
    I.controllers!(g, [I.Controller(FACTS.identity, "changed")])
    I.take_actions!(g)
    admit!(g, request(1))
    @test rejection(g).result == -116
    I.controllers!(g, [FACTS])
    I.take_actions!(g)
    @test isempty(select_actions(I.DispatchRequest, admit!(g, request(1))))
    @test rejection(g).result == -116
    g, _ = gate()
    I.controllers!(g, [I.Controller(FACTS.identity, "client"; input_ports = 1)])
    I.take_actions!(g)
    admit!(g, request(1))
    @test rejection(g).result == -116
    for flag in (:full_info, :bound)
        invalid =
            flag === :full_info ?
            I.Controller(FACTS.identity, "client"; full_info = false) :
            I.Controller(FACTS.identity, "client"; bound = false)
        g, _ = gate()
        I.controllers!(g, [invalid])
        I.take_actions!(g)
        admit!(g, request(1))
        @test rejection(g).result == -116
    end
    g, _ = gate()
    I.controllers!(g, I.Controller[])
    I.take_actions!(g)
    I.controllers!(g, [FACTS])
    I.take_actions!(g)
    admit!(g, request(1))
    @test rejection(g).result == -116
    I.controller_removed!(g, FACTS.identity.global_id, FACTS.identity.serial + 1)
    I.take_actions!(g)
    @test length(g.controllers) == 1
    I.controller_removed!(g, FACTS.identity.global_id, FACTS.identity.serial)
    I.take_actions!(g)
    @test isempty(g.controllers)
    @test_throws ArgumentError I.controllers!(g, [FACTS, FACTS])
end
@testset "receipt budget and dispatched controller loss" begin
    g, clock = gate()
    ticket = only(
        select_actions(
            I.DispatchRequest,
            admit!(g, request(1, :session_start); received = Int64(8_000_000_000)),
        ),
    ).ticket
    @test ticket.deadline == Int64(13_000_000_000)
    Clocks.update!(clock, Int64(13_000_000_000))
    I.tick!(g)
    actions = I.take_actions!(g)
    @test length(select_actions(I.AuthorityFailed, actions)) == 1
    @test completion(g).result == -5
    previous = g.completion
    I.complete!(g, ticket, reply(ticket))
    I.take_actions!(g)
    @test g.completion == previous
    g, _ = gate()
    only(select_actions(I.DispatchRequest, admit!(g, request(1, :start_group, "science"))))
    I.controllers!(g, I.Controller[])
    @test length(select_actions(I.AuthorityFailed, I.take_actions!(g))) == 1
    @test completion(g).result == -5
end
@testset "Abandoned observations preserve other controllers" begin
    other = I.Controller(S.Identity(21, 22, 23, 24), "other")
    peer = C.ControllerIdentity(UInt32(21), UInt64(22), Int64(23))
    observations = (
        (:status,), (:groups,), (:properties, "graph"),
        (:property_generation, "graph", "node"),
        (:parameter_generation, "graph", "node"),
    )
    @testset "$command, $cause" for command in observations,
        cause in (:expiry, :controller_loss, :replacement)
        g, clock = gate()
        I.state!(g, R.Running)
        I.controllers!(g, [FACTS, other])
        I.take_actions!(g)
        actions = admit!(g, request(1, command...))
        ticket = only(select_actions(I.DispatchRequest, actions)).ticket
        if cause === :expiry
            Clocks.update!(clock, ticket.deadline)
            I.tick!(g)
        elseif cause === :controller_loss
            I.controller_removed!(g, FACTS.identity.global_id, FACTS.identity.serial)
        else
            replacement = I.Controller(S.Identity(11, 32, 33, 34), FACTS.name)
            I.controllers!(g, [replacement, other])
        end
        @test isempty(select_actions(I.AuthorityFailed, I.take_actions!(g)))
        @test g.pending === nothing
        failed = R.decode_completion(g.completion)
        @test failed.header.controller == CONTROLLER && failed.header.token == 1
        @test failed.header.operation == ticket.header.operation && failed.header.result == -5
        @test !occursin("outcome unknown", failed.error.message)

        previous = g.completion
        next_request = request(2, :groups; controller = peer)
        actions = admit!(g, next_request; received = Clocks.time_nanos(clock))
        current = only(select_actions(I.DispatchRequest, actions)).ticket
        for failure in (false, true)
            I.complete!(g, ticket, reply(ticket; failure))
            @test isempty(I.take_actions!(g))
            @test g.pending === current && g.completion == previous
        end
        I.complete!(g, current, reply(current))
        @test completion(g).controller == peer && completion(g).token == 2
        @test completion(g).result == 0
    end
end

@testset "property and parameter changes proceed without persistence" begin
    parameter = R.RunnerCommand(
        :parameter, "graph", "matrix", "F32_LE", UInt32[2, 2], "schema", "/tmp/parameter"
    )
    header = C.RequestHeader(
        CONTROLLER, Int64(17), Int64(1), R.operation_id(parameter), Int64(5_000_000_000)
    )
    for pod in (write_request(1), R.encode_request(header, parameter))
        g, _ = gate()
        initial = g.completion
        actions = admit!(g, pod)
        ticket = only(select_actions(I.DispatchRequest, actions)).ticket
        @test g.pending === ticket
        @test g.completion == initial
        @test isempty(select_actions(I.PublishRecords, actions))
        I.complete!(g, ticket, reply(ticket))
        @test length(select_actions(I.PublishRecords, I.take_actions!(g))) == 1
        @test completion(g).result == 0 && g.pending === nothing
        result = R.decode_completion(g.completion).result
        @test result.outcome == R.Submitted
        @test !result.details.active_adoption_observed
        terminal = g.completion
        I.complete!(g, ticket, reply(ticket; failure = true))
        @test isempty(I.take_actions!(g)) && g.completion == terminal
    end
end
@testset "Quit supersedes dispatched work without overwriting its reply" begin
    for quit_first in (false, true)
        g, _ = gate()
        old = only(select_actions(I.DispatchRequest, admit!(g, write_request(1)))).ticket
        actions = admit!(g, request(2, :quit))
        quit = only(select_actions(I.DispatchRequest, actions)).ticket
        @test g.pending === quit && g.retired === old
        admit!(g, request(3))
        @test rejection(g).result == -108
        if quit_first
            I.complete!(g, quit, reply(quit; quit = true); terminal = true)
            I.take_actions!(g)
            @test completion(g).token == 2 && g.retired === old
            I.complete!(g, old, reply(old; failure = true); unknown = true)
        else
            I.complete!(g, old, reply(old; failure = true); unknown = true)
            I.take_actions!(g)
            @test g.pending === quit && g.retired === nothing
            I.complete!(g, quit, reply(quit; quit = true); terminal = true)
        end
        I.take_actions!(g)
        @test completion(g).token == 2
        @test g.pending === nothing && g.retired === nothing
        retained, prior_rejection = g.completion, g.rejection
        duplicate = only(admit!(g, request(2, :quit)))
        @test duplicate isa I.PublishRecords && duplicate.completion == retained
        @test duplicate.rejection == prior_rejection
        @test only(admit!(g, request(3))) isa I.PublishRecords
        @test rejection(g).result == -Base.Libc.ESHUTDOWN && g.completion == retained
    end
end
@testset "Only an admitted Quit closes ingress, including after its deadline" begin
    g, clock = gate()
    now = Clocks.time_nanos(clock)
    expired = only(admit!(g, request(1, :quit; budget = Int64(1)); received = now - 1))
    @test expired isa I.PublishRecords && rejection(g).result == -Base.Libc.ETIMEDOUT
    old = only(admit!(g, write_request(1; budget = Int64(1)))).ticket
    quit = only(admit!(g, request(2, :quit; budget = Int64(2)))).ticket
    Clocks.update!(clock, old.deadline)
    I.tick!(g)
    @test length(select_actions(I.AuthorityFailed, I.take_actions!(g))) == 1
    @test g.pending === quit && g.retired === nothing && completion(g).token == 1
    Clocks.update!(clock, quit.deadline)
    I.tick!(g)
    @test length(select_actions(I.AuthorityFailed, I.take_actions!(g))) == 1
    @test g.pending === nothing && completion(g).token == 2 && completion(g).result < 0
    failed = g.completion
    I.complete!(g, quit, reply(quit; quit = true); terminal = true)
    @test isempty(I.take_actions!(g)) && g.completion == failed
    @test only(admit!(g, request(3))) isa I.PublishRecords
    @test rejection(g).result == -Base.Libc.ESHUTDOWN && g.completion == failed
end
@testset "Only a fenced Stop can lose its controller without revoking Quit" begin
    other = I.Controller(S.Identity(21, 22, 23, 24), "other")
    peer = C.ControllerIdentity(UInt32(21), UInt64(22), Int64(23))
    for offset in (-1, 0, 1), fenced in (false, true)
        g, clock = gate()
        I.state!(g, R.Running)
        I.controllers!(g, [FACTS, other])
        I.take_actions!(g)
        actions = admit!(g, request(1, :session_stop; budget = Int64(1_000_000)))
        stop = only(select_actions(I.DispatchRequest, actions)).ticket
        Clocks.update!(clock, stop.deadline + offset)
        quit = only(admit!(g, request(2, :quit; controller = peer))).ticket
        fenced && I.supersede_stop!(g, stop, "Cancelled by shutdown")
        I.controller_removed!(g, CONTROLLER.global_id, CONTROLLER.serial)
        @test length(select_actions(I.AuthorityFailed, I.take_actions!(g))) == !fenced
        @test g.pending === quit && g.retired === nothing
        failed = R.decode_completion(g.completion)
        @test failed.header.controller == CONTROLLER && failed.header.token == 1
        @test occursin("outcome unknown", failed.error.message) == !fenced
        # A stale cancellation cannot replace the first record or spare an expired Quit.
        retained = g.completion
        I.supersede_stop!(g, stop, "late cancellation")
        @test g.completion == retained && isempty(I.take_actions!(g))
        Clocks.update!(clock, quit.deadline)
        I.supersede_stop!(g, stop, "late cancellation")
        @test length(select_actions(I.AuthorityFailed, I.take_actions!(g))) == 1
        @test completion(g).token == 2 && completion(g).result < 0
    end
end
tick_bytes(g) = @allocated I.tick!(g)
@testset "Polling live ingress requests allocates zero bytes" begin
    g, _ = gate()
    property = only(admit!(g, write_request(1))).ticket
    tick_bytes(g)
    @test tick_bytes(g) == 0
    @test g.pending === property && isempty(I.take_actions!(g))
    quit = only(admit!(g, request(2, :quit))).ticket
    tick_bytes(g)
    @test tick_bytes(g) == 0
    @test g.pending === quit && g.retired === property && isempty(I.take_actions!(g))
end
@testset "Stop supersedes only a pending execution-group mutation" begin
    for operation in (:start_group, :stop_group)
        g, clock = gate()
        I.state!(g, R.Running)
        I.take_actions!(g)
        old = only(
            select_actions(
                I.DispatchRequest,
                admit!(g, request(1, operation, "science"; budget = Int64(1))),
            ),
        ).ticket
        # Rejected preemption changes neither correlation slot.
        admit!(g, request(1, :session_stop))
        @test rejection(g).result == -Base.Libc.ESTALE
        @test g.pending === old && g.retired === nothing
        admit!(
            g, request(2, :session_stop; budget = Int64(1)); received = old.deadline - 2
        )
        @test rejection(g).result == -Base.Libc.ETIMEDOUT
        @test g.pending === old && g.retired === nothing
        actions = admit!(g, request(2, :session_stop))
        stop = only(select_actions(I.DispatchRequest, actions)).ticket
        @test g.pending === stop && g.retired === old
        @test isempty(select_actions(I.DispatchRequest, admit!(g, request(3))))
        @test rejection(g).result == -Base.Libc.EBUSY

        # The fenced ticket's cancellation comes from the machine. Its former
        # request deadline cannot fault the replacement Stop.
        Clocks.update!(clock, old.deadline)
        I.complete!(g, old, reply(old; failure = true); unknown = true)
        @test isempty(select_actions(I.AuthorityFailed, I.take_actions!(g)))
        @test completion(g).token == 1 && completion(g).operation == old.header.operation
        @test g.pending === stop && g.retired === nothing
        I.complete!(g, old, reply(old; failure = true))
        @test isempty(I.take_actions!(g))
    end
    g, _ = gate()
    I.state!(g, R.Running)
    I.take_actions!(g)
    pending = only(select_actions(I.DispatchRequest, admit!(g, request(1)))).ticket
    admit!(g, request(2, :session_stop))
    @test rejection(g).result == -Base.Libc.EBUSY
    @test g.pending === pending && g.retired === nothing

    g, _ = gate()
    I.state!(g, R.Running)
    I.take_actions!(g)
    pending = only(
        select_actions(I.DispatchRequest, admit!(g, request(1, :stop_group, "science"))),
    ).ticket
    I.state!(g, R.Fault)
    I.take_actions!(g)
    admit!(g, request(2, :session_stop))
    @test rejection(g).result == -Base.Libc.EBUSY
    @test g.pending === pending && g.retired === nothing
end
@testset "administrative payloads retain exact public arity" begin
    g, _ = gate()
    header = C.RequestHeader(
        CONTROLLER, Int64(17), Int64(1), UInt32(15), Int64(5_000_000_000)
    )
    admit!(g, C.encode_request(header, str(Pod(true))))
    @test rejection(g).result == -22 && rejection(g).controller === nothing
    actions = admit!(g, C.encode_request(header, str()))
    @test only(select_actions(I.DispatchRequest, actions)).ticket.command ===
        SessionCodec.WarmupCommand()
end
@testset "bounded controller evidence and request output" begin
    g = I.Gate(17; clock = Clocks.CachedNanoClock(Int64(10_000_000_000)), owner_pid = 19)
    I.take_actions!(g)
    rows = [
        I.Controller(S.Identity(i, i + 100, i + 200, i + 300), "client-$i") for i in 2:33
    ]
    I.controllers!(g, rows)
    publication = only(select_actions(I.PublishRecords, I.take_actions!(g)))
    fields = Dict(SPA.Props(publication.capability).values)
    @test length(
        pod_value(SPA.Struct, fields["pipewireao.rtc.session.controllers"]).values
    ) == 32
    @test sizeof(publication.capability) <= 64 * 1024
    existing = last(rows).identity
    controller = C.ControllerIdentity(
        existing.global_id, existing.serial, Int64(existing.instance)
    )
    pending = only(
        select_actions(I.DispatchRequest, admit!(g, request(1; controller))),
    ).ticket
    extra = I.Controller(S.Identity(1, 151, 251, 351), "new-client")
    # An unadmitted observation may precede a retained controller in a snapshot.
    I.controllers!(g, [extra; rows])
    actions = I.take_actions!(g)
    @test isempty(select_actions(I.AuthorityFailed, actions))
    @test g.pending === pending
    @test I.admitted_controller(g, existing.global_id) == last(rows)
    @test I.admitted_controller(g, extra.identity.global_id) === nothing
    refused = C.ControllerIdentity(UInt32(1), UInt64(151), Int64(251))
    @test isempty(select_actions(I.DispatchRequest, admit!(g, request(2; controller = refused))))
    @test rejection(g).controller == refused && rejection(g).result == -Base.Libc.ESTALE
    @test g.pending === pending
    I.complete!(g, pending, reply(pending))
    @test length(select_actions(I.PublishRecords, I.take_actions!(g))) == 1
    @test completion(g).token == 1 && completion(g).result == 0
    I.controllers!(g, I.Controller[])
    I.take_actions!(g)
    I.controllers!(g, [extra])
    publication = only(select_actions(I.PublishRecords, I.take_actions!(g)))
    fields = Dict(SPA.Props(publication.capability).values)
    @test isempty(
        pod_value(SPA.Struct, fields["pipewireao.rtc.session.controllers"]).values
    )
    @test length(g.controllers) == 32
    I.controller_removed!(g, UInt32(2), UInt64(102))
    I.take_actions!(g)
    I.controllers!(g, [extra])
    publication = only(select_actions(I.PublishRecords, I.take_actions!(g)))
    fields = Dict(SPA.Props(publication.capability).values)
    @test length(
        pod_value(SPA.Struct, fields["pipewireao.rtc.session.controllers"]).values
    ) == 1
    @test length(g.controllers) == 32
    # Undrained output is bounded even when callers ignore the drain contract.
    for _ in 1:I.MAX_ACTIONS
        I.state!(g, R.Offline)
    end
    @test_throws ArgumentError I.state!(g, R.Offline)
    @test length(g.actions) == I.MAX_ACTIONS
end
@testset "native removal proof permits bounded sequential clients" begin
    g = I.Gate(17; clock = Clocks.CachedNanoClock(Int64(10_000_000_000)), owner_pid = 19)
    I.take_actions!(g)
    for index in 1:40
        facts = I.Controller(
            S.Identity(index, index + 100, index + 200, index + 300), "client-$index"
        )
        I.controllers!(g, [facts])
        I.take_actions!(g)
        controller = C.ControllerIdentity(
            facts.identity.global_id, facts.identity.serial, Int64(facts.identity.instance)
        )
        ticket =
            only(select_actions(I.DispatchRequest, admit!(g, request(index; controller)))).ticket
        I.complete!(g, ticket, reply(ticket))
        I.take_actions!(g)
        @test completion(g).token == index
        I.controller_removed!(g, facts.identity.global_id, facts.identity.serial)
        I.take_actions!(g)
        @test isempty(g.controllers)
    end
end
@testset "unknown success cannot publish a successful scientific claim" begin
    g, _ = gate()
    ticket = only(select_actions(I.DispatchRequest, admit!(g, write_request(1)))).ticket
    I.complete!(g, ticket, reply(ticket); unknown = true)
    @test length(select_actions(I.PublishRecords, I.take_actions!(g))) == 1
    @test completion(g).result == -5
    @test occursin("outcome unknown", R.decode_completion(g.completion).error.message)
end
@testset "late or expired mutations cannot become successful" begin
    for cause in (:expiry, :controller_loss)
        g, clock = gate()
        ticket = only(select_actions(I.DispatchRequest, admit!(g, write_request(1)))).ticket
        if cause === :expiry
            Clocks.update!(clock, ticket.deadline)
            I.tick!(g)
        else
            I.controllers!(g, I.Controller[])
        end
        actions = I.take_actions!(g)
        @test length(select_actions(I.AuthorityFailed, actions)) == 1
        @test completion(g).result == -5 && g.pending === nothing
        previous = g.completion
        I.complete!(g, ticket, reply(ticket))
        @test isempty(I.take_actions!(g)) && g.completion == previous
    end
    g, clock = gate()
    Clocks.advance!(clock, Int64(5_000_000_000))
    actions = admit!(g, write_request(1))
    @test isempty(select_actions(I.DispatchRequest, actions))
    @test rejection(g).result == -110 && g.pending === nothing
end

@testset "A replacement controller can Quit after a property outcome becomes unknown" begin
    g, _ = gate()
    mutation = only(select_actions(I.DispatchRequest, admit!(g, write_request(1)))).ticket
    identity = S.Identity(FACTS.identity.global_id, 22, 23, 24)
    replacement = C.ControllerIdentity(identity.global_id, identity.serial, Int64(23))

    I.controllers!(g, [I.Controller(identity, FACTS.name)])
    actions = I.take_actions!(g)
    @test length(select_actions(I.AuthorityFailed, actions)) == 1
    failed_record = last(select_actions(I.PublishRecords, actions)).completion
    failed = R.decode_completion(failed_record)
    @test failed.header.controller == CONTROLLER && failed.header.token == 1
    @test failed.header.result == -5
    @test occursin("outcome unknown", something(failed.error).message)

    @test isempty(select_actions(I.DispatchRequest, admit!(g, request(2, :quit))))
    @test rejection(g).result == -Base.Libc.ESTALE
    actions = admit!(g, request(2, :quit; controller = replacement))
    quit = only(select_actions(I.DispatchRequest, actions)).ticket

    # The old removal can arrive after the new NodeInfo for the reused global ID.
    I.controller_removed!(g, FACTS.identity.global_id, FACTS.identity.serial)
    @test isempty(select_actions(I.AuthorityFailed, I.take_actions!(g)))
    I.complete!(g, mutation, reply(mutation))
    @test isempty(I.take_actions!(g)) && g.completion == failed_record

    I.complete!(g, quit, reply(quit; quit = true); terminal = true)
    published = only(select_actions(I.PublishRecords, I.take_actions!(g)))
    accepted = R.decode_completion(published.completion)
    @test accepted.header.controller == replacement && accepted.header.token == 2
    @test accepted.result.outcome == R.Accepted && accepted.result.details.shutdown
end

@testset "signed nanosecond receipts retain exact boundaries" begin
    for origin in (Int64(-10_000_000_000), (Int64(1) << 53) + 37)
        clock = Clocks.CachedNanoClock(origin)
        g = I.Gate(17; clock, owner_pid = 19)
        I.take_actions!(g)
        I.controllers!(g, [FACTS])
        I.take_actions!(g)
        actions = admit!(g, request(1, :session_start; budget = Int64(1)); received = origin)
        ticket = only(select_actions(I.DispatchRequest, actions)).ticket
        @test ticket.deadline === origin + Int64(1)
        I.tick!(g)
        @test isempty(I.take_actions!(g))
        Clocks.advance!(clock, Int64(1))
        I.tick!(g)
        @test length(select_actions(I.AuthorityFailed, I.take_actions!(g))) == 1
        @test completion(g).result == -5
    end
    clock = Clocks.CachedNanoClock(typemax(Int64) - 1)
    g = I.Gate(17; clock, owner_pid = 19)
    I.take_actions!(g)
    I.controllers!(g, [FACTS])
    I.take_actions!(g)
    actions = admit!(g, request(1; budget = Int64(2)); received = typemax(Int64) - 1)
    @test isempty(select_actions(I.DispatchRequest, actions))
    @test rejection(g).result == -22 && rejection(g).controller === nothing
    @test g.pending === nothing && g.last_token == 0
    @test_throws MethodError I.receive!(g, request(1), 10.0)
    @test_throws TypeError I.Gate(17; clock = () -> Int64(0))
end

@testset "canonical lifecycle and administrative codec interfaces" begin
    g, _ = gate()
    @test g.lifecycle === R.Offline
    I.state!(g, R.Configuring)
    publication = only(select_actions(I.PublishRecords, I.take_actions!(g)))
    fields = Dict(SPA.Props(publication.capability).values)
    @test pod_value(SPA.Id, fields["pipewireao.rtc.session.lifecycle"]).value ==
        UInt32(R.Configuring)
    admit!(g, nothing)
    @test SessionCodec.decode_rejection(g.rejection).lifecycle === R.Configuring
    header = C.RequestHeader(
        CONTROLLER,
        Int64(17),
        Int64(1),
        SessionCodec.operation_id(SessionCodec.AdmitCommand()),
        Int64(5_000_000_000),
    )
    actions = admit!(g, SessionCodec.encode_request(header, SessionCodec.AdmitCommand()))
    @test only(select_actions(I.DispatchRequest, actions)).ticket.command ===
        SessionCodec.AdmitCommand()
    @test I.QUIT_OPERATION === S.QUIT_OPERATION
end

@testset "Calibration controls belong to the admitted connection" begin
    g, _ = gate()
    other = I.Controller(S.Identity(21, 22, 23, 24), "other")
    peer = C.ControllerIdentity(UInt32(21), UInt64(22), Int64(23))
    I.controllers!(g, [FACTS, other])
    reserve(token, flag; controller = CONTROLLER) = request(
        token, :properties_set, "@session",
        Dict("calibration:reserved" => R.RunnerScalar(:bool, flag)); controller,
    )
    admit!(g, reserve(1, true))
    @test g.reservation === nothing
    I.state!(g, R.Running)
    I.take_actions!(g)
    actions = admit!(g, reserve(2, true))
    @test isempty(select_actions(I.DispatchRequest, actions))
    @test g.reservation == FACTS.identity
    @test SessionCodec.decode_completion(g.completion).header.token == 2
    for command in (
        reserve(3, false; controller = peer),
        reserve(4, true; controller = peer),
        request(5, :reset; controller = peer),
        request(6, :properties_set, "graph", Dict("x:closed" => R.RunnerScalar(:bool, true));
            controller = peer),
    )
        @test isempty(select_actions(I.DispatchRequest, admit!(g, command)))
        @test rejection(g).result == -Base.Libc.EBUSY
    end
    @test g.reservation == FACTS.identity
    # An observer may claim the same token just before the owner releases.
    actions = admit!(g, request(7, :groups; controller = peer))
    observation = only(select_actions(I.DispatchRequest, actions)).ticket
    I.complete!(g, observation, reply(observation))
    I.take_actions!(g)
    admit!(g, reserve(7, false))
    @test rejection(g).result == -Base.Libc.ESTALE
    @test SessionCodec.decode_rejection(g.rejection).error.message ==
        "Session token already used or superseded"
    @test g.reservation == FACTS.identity
    admit!(g, reserve(8, false))
    @test g.reservation === nothing
    admit!(g, reserve(9, true))
    I.controller_removed!(g, FACTS.identity.global_id, FACTS.identity.serial)
    @test length(select_actions(I.AuthorityFailed, I.take_actions!(g))) == 1
    @test g.reservation === nothing

    # Stop holds the graph and source without resetting offsets or conditions.
    # A disconnected owner cannot restore either before the next Start.
    g, _ = gate()
    I.state!(g, R.Running)
    admit!(g, reserve(1, true))
    I.state!(g, R.Ready)
    I.controller_removed!(g, FACTS.identity.global_id, FACTS.identity.serial)
    @test length(select_actions(I.AuthorityFailed, I.take_actions!(g))) == 1
    @test g.reservation === nothing

    for op in (:status, :groups, :session_stop, :quit)
        g, _ = gate()
        I.controllers!(g, [FACTS, other])
        I.state!(g, R.Running)
        I.take_actions!(g)
        admit!(g, reserve(1, true))
        actions = admit!(g, request(2, op; controller = peer))
        @test length(select_actions(I.DispatchRequest, actions)) == 1
    end
end
end

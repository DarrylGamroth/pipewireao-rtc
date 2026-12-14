"""Bounded cold owner ingress; the sole owner applies staged effects outside callbacks."""
module ControlEndpoint

using PipeWireAO
using Hsm: @hsmdef, @statedef, @on_initial, @on_event
import Hsm
import Clocks
import ..ControlCodec
import ..ControlClient

const Envelope = ControlCodec
const Client = ControlClient
const SPA = PipeWireAO.SPA
const MAX_CONTROLLERS = 32
const REPLAY_REQUEST = Int32(1)
const CONTROLLER_DISAPPEARED = ErrorException("native controller disappeared")
const TICKET_EXPIRED = ErrorException("native owner request deadline expired")
const TERMINAL_CONTROLLER_REVOKED = ErrorException("native terminal controller proof was revoked")

"Recognize loss of the exact ticket or terminal proof without hiding transport failures."
ticket_unavailable(error) = error === CONTROLLER_DISAPPEARED || error === TICKET_EXPIRED ||
    error === TERMINAL_CONTROLLER_REVOKED || error === Client.DEADLINE_EXPIRED

"One actual registry incarnation, verified using full NodeInfo."
mutable struct Controller
    global_id::UInt32
    serial::UInt64
    identity::Union{Nothing,Envelope.ControllerIdentity}
    name::String
    pid::UInt32
    node::Union{Nothing,Node}
    proxy_id::UInt32
    verified::Bool
    retired::Bool
    removed::Bool
end

"One admitted command with an absolute signed nanosecond deadline."
struct Ticket{C}
    header::Envelope.RequestHeader
    command::C
    payload::Vector{UInt8}
    deadline::Int64
end

"""Native-lock serialized ticket admission; effects execute outside dispatch.

Hsm owns Idle/Staged/Applying and closed-admission phases. `pending` and
`terminal_request` retain exact tickets; the latter also records ordinary
completed requests for canonical replay. Read-only `applying` and `terminal`
properties project the admission state. `closed` is the resource lifetime flag.
"""
@hsmdef mutable struct Endpoint{P<:Client.AbstractProfile,C,L,F,N<:Clocks.AbstractNanoClock}
    profile::P
    loop::ThreadLoop
    registry::Union{Nothing,Registry}
    filter::Union{Nothing,Filter}
    instance::Int64
    lifecycle::L
    publisher::F
    controllers::Vector{Controller}
    const pending_controller_binds::Dict{UInt32,Controller}
    pending::Union{Nothing,Ticket{C}}
    last_token::Int64
    terminal_request::Union{Nothing,Ticket{C}}
    completion::Pod
    rejection::Pod
    failure::Union{Nothing,String}
    closed::Bool
    retained_controller::Union{Nothing,Envelope.ControllerIdentity}
    const clock::N
    last_at::Union{Nothing,Int64}
end

@statedef Endpoint :Open
@statedef Endpoint :Idle :Open
@statedef Endpoint :Pending :Open
@statedef Endpoint :Staged :Pending
@statedef Endpoint :Applying :Pending
# A successful terminal completion closes admission before publication. If
# publication fails, retain both the applying ticket and the closed gate.
@statedef Endpoint :TerminalApplying :Pending
@statedef Endpoint :AdmissionClosed

@on_initial function (endpoint::Endpoint, ::Root)
    return Hsm.transition!(endpoint, :Idle)
end

Base.getproperty(endpoint::Endpoint, name::Symbol) =
    if name === :applying
        Hsm.current(endpoint) in (:Applying, :TerminalApplying)
    elseif name === :terminal
        Hsm.current(endpoint) in (:TerminalApplying, :AdmissionClosed)
    else
        getfield(endpoint, name)
    end
Base.propertynames(endpoint::Endpoint, private::Bool = false) =
    private ? (fieldnames(typeof(endpoint))..., :applying, :terminal) :
    (
        :profile,
        :loop,
        :registry,
        :filter,
        :instance,
        :lifecycle,
        :publisher,
        :controllers,
        :pending,
        :applying,
        :last_token,
        :terminal_request,
        :completion,
        :rejection,
        :failure,
        :closed,
        :terminal,
        :retained_controller,
    )

@on_event function (endpoint::Endpoint, ::Idle, ::AdmissionChecked, result)
    result[] = Int32(0)
    return Hsm.EventHandled
end
@on_event function (endpoint::Endpoint, ::Pending, ::AdmissionChecked, result)
    result[] = Int32(-Base.Libc.EBUSY)
    return Hsm.EventHandled
end
@on_event function (endpoint::Endpoint, ::TerminalApplying, ::AdmissionChecked, result)
    result[] = Int32(-Base.Libc.ESHUTDOWN)
    return Hsm.EventHandled
end
@on_event function (endpoint::Endpoint, ::AdmissionClosed, ::AdmissionChecked, result)
    result[] = Int32(-Base.Libc.ESHUTDOWN)
    return Hsm.EventHandled
end

@on_event function (endpoint::Endpoint, ::Idle, ::Requested, request)
    _replay_or_reject!(endpoint, request) && return Hsm.EventHandled
    ticket = _ticket(endpoint, request)
    if ticket === nothing
        _reject!(endpoint, request.header, Int32(-Base.Libc.EINVAL))
        return Hsm.EventHandled
    end
    endpoint.pending = ticket
    endpoint.last_token = request.header.token
    Hsm.transition!(endpoint, :Staged)
    publish!(endpoint)
    return Hsm.EventHandled
end
@on_event function (endpoint::Endpoint, ::Pending, ::Requested, request)
    _replay_or_reject!(endpoint, request) || _reject!(endpoint, request.header, Int32(-Base.Libc.EBUSY))
    return Hsm.EventHandled
end
@on_event function (endpoint::Endpoint, ::TerminalApplying, ::Requested, request)
    _replay_or_reject!(endpoint, request) || _reject!(endpoint, request.header, Int32(-Base.Libc.ESHUTDOWN))
    return Hsm.EventHandled
end
@on_event function (endpoint::Endpoint, ::AdmissionClosed, ::Requested, request)
    _replay_or_reject!(endpoint, request) || _reject!(endpoint, request.header, Int32(-Base.Libc.ESHUTDOWN))
    return Hsm.EventHandled
end

@on_event function (endpoint::Endpoint, ::Staged, ::Taken, result)
    ticket = something(endpoint.pending)
    if _now!(endpoint) >= ticket.deadline ||
        !controller_present(endpoint, ticket.header.controller)
        header = Envelope.ReplyHeader(
            ticket.header.controller,
            endpoint.instance,
            ticket.header.token,
            ticket.header.operation,
            Int32(-Base.Libc.ETIMEDOUT),
        )
        endpoint.completion = Client.encode_failure(
            endpoint.profile, header, endpoint.lifecycle, ticket.command
        )
        publish!(endpoint)
        endpoint.terminal_request = ticket
        endpoint.pending = nothing
        return Hsm.transition!(endpoint, :Idle)
    end
    result[] = ticket
    return Hsm.transition!(endpoint, :Applying)
end
@on_event function (endpoint::Endpoint, ::Root, ::Taken, _)
    return Hsm.EventHandled
end

@on_event function (endpoint::Endpoint, ::Applying, ::Checked, ticket)
    _check_ticket(endpoint, ticket)
    return Hsm.EventHandled
end
@on_event function (endpoint::Endpoint, ::Root, ::Checked, _)
    error("native owner ticket is not applying")
end

@on_event function (endpoint::Endpoint, ::Applying, ::Completed, delivered)
    ticket, completion, terminal = delivered.ticket,
    delivered.completion,
    delivered.terminal
    endpoint.pending === ticket || error("native owner ticket is not applying")
    header, _ = Envelope.decode_completion(
        completion; endpoint = Client.reply_endpoint(endpoint.profile)
    )
    Client.same_request(header, ticket.header) ||
        throw(ArgumentError("completion does not match staged ticket"))
    header.result == 0 && _check_ticket(endpoint, ticket)
    terminal &&
        header.result != 0 &&
        throw(ArgumentError("terminal admission requires a successful completion"))
    endpoint.completion = completion
    if terminal
        return Hsm.transition!(endpoint, :TerminalApplying)
    end
    return Hsm.EventHandled
end
@on_event function (endpoint::Endpoint, ::Root, ::Completed, _)
    error("native owner ticket is not applying")
end

@on_event function (endpoint::Endpoint, ::Applying, ::CompletionReady, ticket)
    _publish_completion!(endpoint, ticket)
    return Hsm.transition!(endpoint, :Idle)
end
@on_event function (endpoint::Endpoint, ::TerminalApplying, ::CompletionReady, ticket)
    _publish_completion!(endpoint, ticket)
    return Hsm.transition!(endpoint, :AdmissionClosed)
end
@on_event function (endpoint::Endpoint, ::Root, ::CompletionReady, _)
    error("native owner ticket is not applying")
end

@on_event function (endpoint::Endpoint, ::Root, ::LifecycleObserved, lifecycle)
    endpoint.lifecycle = lifecycle
    publish!(endpoint)
    return Hsm.EventHandled
end
@on_event function (endpoint::Endpoint, ::Root, ::Rejected, rejection)
    _reject!(endpoint, rejection.header, rejection.result)
    return Hsm.EventHandled
end

function metadata(identity::Envelope.ControllerIdentity, pid::UInt32)
    return (
        "pipewireao.rtc-control.protocol" => Client.PROTOCOL,
        "pipewireao.rtc-control.profile" => Client.CONTROLLER_PROFILE,
        "pipewireao.rtc-control.instance" => string(identity.instance),
        "pipewireao.rtc-control.owner-pid" => string(pid),
    )
end

function controller_info!(controller::Controller, info::NodeInfo)
    controller.retired && return nothing
    valid =
        info.id == controller.global_id &&
        info.error === nothing &&
        info.n_input_ports == 0 &&
        info.n_output_ports == 0
    if (info.change_mask & NODE_CHANGE_PROPERTIES) != 0
        serial = tryparse(UInt64, get(info.properties, "object.serial", ""))
        instance = tryparse(
            Int64, get(info.properties, "pipewireao.rtc-control.instance", "")
        )
        pid = tryparse(UInt32, get(info.properties, "pipewireao.rtc-control.owner-pid", ""))
        valid &=
            get(info.properties, "node.name", nothing) == controller.name &&
            serial == controller.serial &&
            instance !== nothing &&
            instance > 0 &&
            pid !== nothing &&
            pid > 0
        if valid
            identity = Envelope.ControllerIdentity(
                controller.global_id, controller.serial, instance
            )
            valid &= all(
                get(info.properties, key, nothing) == value for
                (key, value) in metadata(identity, pid)
            )
            if controller.identity !== nothing
                valid &= identity == controller.identity && pid == controller.pid
            end
            if valid
                controller.identity = identity
                controller.pid = pid
                controller.verified = true
            end
        end
    end
    valid || (controller.retired = true; controller.verified = false)
    return nothing
end

function capability(endpoint::Endpoint)
    names = Client.capability_names(endpoint.profile)
    rows = SPA.Struct(
        Pod[
            Pod(
                SPA.Struct(
                    Pod(SPA.Id(controller.global_id)),
                    Pod(reinterpret(Int64, controller.serial)),
                    Pod(something(controller.identity).instance),
                ),
            ) for
            controller in endpoint.controllers if controller.verified && !controller.retired
        ],
    )
    return Pod(
        props_param(
            SPA.Props(
                names[1] => Int32(1),
                names[2] => endpoint.instance,
                names[3] => SPA.Id(getpid()),
                names[4] => SPA.Id(UInt32(endpoint.lifecycle)),
                names[5] => endpoint.last_token,
                names[6] => rows,
            ),
        ),
    )
end

function healthy(endpoint::Endpoint)
    endpoint.closed && throw(InvalidStateException("native endpoint closed", :closed))
    endpoint.failure === nothing ||
        throw(InvalidStateException("native endpoint failed: $(endpoint.failure)", :failed))
    return nothing
end

function operational(endpoint::Endpoint)
    healthy(endpoint)
    isrunning(endpoint.loop) ||
        throw(InvalidStateException("native owner loop stopped", :stopped))
    try
        state = filter_state(something(endpoint.filter))
        state == PipeWireAO.LibPipeWire.PW_FILTER_STATE_UNCONNECTED &&
            throw(InvalidStateException("native owner filter disconnected", :disconnected))
    catch error
        endpoint.failure = sprint(showerror, error)
        rethrow()
    end
    return nothing
end

function publish!(endpoint::Endpoint)
    endpoint.closed && return nothing
    healthy(endpoint)
    try
        endpoint.publisher(
            something(endpoint.filter),
            [capability(endpoint), endpoint.completion, endpoint.rejection],
        )
    catch error
        endpoint.failure = sprint(showerror, error)
        rethrow()
    end
    return nothing
end

function refresh_controllers!(endpoint::Endpoint)
    healthy(endpoint)
    filter!(endpoint.pending_controller_binds) do (_, controller)
        if controller.retired && bound_id(something(controller.node)) != typemax(UInt32)
            close_controller_proxy!(controller)
            return false
        end
        return true
    end
    endpoint.retained_controller === nothing || return nothing
    registry = something(endpoint.registry)
    globals = find_globals(registry; interface = "PipeWire:Interface:Node")
    changed = false
    for controller in endpoint.controllers
        matches = filter(
            global_object ->
                global_object.id == controller.global_id &&
                get(global_object.properties, "object.serial", nothing) ==
                string(controller.serial),
            globals,
        )
        if isempty(matches) && !controller.retired
            controller.removed = true
            controller.retired = true
            controller.verified = false
            changed = true
        end
    end
    for controller in endpoint.controllers
        controller.retired && retire_controller_proxy!(endpoint, controller)
    end
    # A changed proof on a still-live registry incarnation is permanently
    # revoked. Retain its bounded tombstone until that incarnation disappears.
    filter!(
        controller ->
            !controller.retired || any(
                global_object ->
                    global_object.id == controller.global_id &&
                    get(global_object.properties, "object.serial", nothing) ==
                    string(controller.serial),
                globals,
            ),
        endpoint.controllers,
    )
    abandoned = count(values(endpoint.pending_controller_binds)) do pending
        !any(controller -> controller === pending, endpoint.controllers)
    end
    for global_object in globals
        length(endpoint.controllers) + abandoned < MAX_CONTROLLERS || break
        any(controller -> controller.global_id == global_object.id, endpoint.controllers) &&
            continue
        any(controller -> controller.global_id == global_object.id,
            values(endpoint.pending_controller_binds)) && continue
        name = get(global_object.properties, "node.name", "")
        startswith(name, Client.CONTROLLER_NODE_PREFIX) || continue
        serial = tryparse(UInt64, get(global_object.properties, "object.serial", ""))
        if isempty(name) ||
            ncodeunits(name) > 128 ||
            serial === nothing ||
            serial == 0 ||
            global_object.id in (UInt32(0), typemax(UInt32))
            continue
        end
        # Registry announcements are sparse. Bind a bounded set of candidate
        # names, then admit only the exact full NodeInfo proof, never the name.
        controller = Controller(
            global_object.id, serial, nothing, name, UInt32(0), nothing, UInt32(0),
            false, false, false,
        )
        controller.node = bind(
            registry,
            global_object,
            Node;
            on_info = (node, info) -> begin
                controller_info!(controller, info)
                publish!(endpoint)
                nothing
            end,
            on_bound = (proxy, global_id) -> begin
                if controller.retired
                    # Let a queued RemoveID arrive before destroying this node.
                    publish!(endpoint)
                else
                    delete!(endpoint.pending_controller_binds, controller.proxy_id)
                end
                nothing
            end,
            on_removed = node -> begin
                # Preserve an earlier proof/error revocation; its later removal
                # must never reclassify that incarnation as a clean release.
                controller.removed |= !controller.retired
                controller.retired = true
                controller.verified = false
                # The native proxy has already been marked removed.
                if pop!(endpoint.pending_controller_binds, controller.proxy_id, nothing) !== nothing
                    close_controller_proxy!(controller)
                end
                publish!(endpoint)
                nothing
            end,
            on_error = (node, sequence, error) -> begin
                controller.retired = true
                controller.verified = false
                publish!(endpoint)
                nothing
            end,
        )
        # Record the proxy ID under the loop lock before its native reply arrives.
        controller.proxy_id = proxy_id(controller.node)
        endpoint.pending_controller_binds[controller.proxy_id] = controller
        push!(endpoint.controllers, controller)
        changed = true
    end
    changed && publish!(endpoint)
    return nothing
end

function close_controller_proxy!(controller::Controller)
    node = controller.node
    node === nothing && return nothing
    close(node)
    controller.node = nothing
    return nothing
end

function retire_controller_proxy!(endpoint::Endpoint, controller::Controller)
    controller.retired = true
    controller.verified = false
    # Destroying a still-unbound proxy can ask the core to destroy a resource
    # the server has not created. Keep it until a bound or RemoveID event.
    haskey(endpoint.pending_controller_binds, controller.proxy_id) ||
        close_controller_proxy!(controller)
    return nothing
end

# The registry reports a failed bind on the new proxy's local ID. A local ID
# stays reserved until the proxy is destroyed and native removal is acknowledged.
function controller_bind_failed(endpoint::Endpoint, id::UInt32, error::PipeWireError)
    id != 0 && error.code in (-Base.Libc.ENOENT, -Base.Libc.ESTALE) || return false
    controller = get(endpoint.pending_controller_binds, id, nothing)
    return controller !== nothing && bound_id(something(controller.node)) == typemax(UInt32)
end
controller_bind_failed(::Nothing, id::UInt32, error::PipeWireError) = false

"Retain the accepted controller and stop discovery before ordinary-owner science."
function retain_controller!(endpoint::Endpoint, ticket::Ticket)
    with_thread_loop_lock(endpoint.loop) do _
        check_ticket(endpoint, ticket)
        identity = ticket.header.controller
        if endpoint.retained_controller !== nothing
            endpoint.retained_controller == identity ||
                throw(ArgumentError("native endpoint already retained another controller"))
            return nothing
        end
        for controller in endpoint.controllers
            controller.identity == identity && continue
            retire_controller_proxy!(endpoint, controller)
        end
        filter!(controller -> controller.identity == identity, endpoint.controllers)
        length(endpoint.controllers) == 1 ||
            error("accepted native controller was not unique")
        stop_global_tracking!(something(endpoint.registry))
        endpoint.retained_controller = identity
    end
    return nothing
end

controller_present(endpoint::Endpoint, identity::Envelope.ControllerIdentity) = any(
    controller ->
        controller.identity == identity && controller.verified && !controller.retired,
    endpoint.controllers,
)

"Read terminal delivery state without treating pre-terminal revocation as release."
function terminal_release(endpoint::Endpoint, ticket::Ticket)
    with_thread_loop_lock(endpoint.loop) do _
        operational(endpoint)
        endpoint.terminal_request === ticket && endpoint.pending === nothing ||
            error("native terminal request has not completed")
        endpoint.terminal || error("native terminal admission remains open")
        header, _ = Envelope.decode_completion(
            endpoint.completion; endpoint = Client.reply_endpoint(endpoint.profile)
        )
        Client.same_request(header, ticket.header) && header.result == 0 ||
            error("native terminal request has no successful completion")
        endpoint.retained_controller == ticket.header.controller ||
            error("native terminal controller was not retained")
        controller = only(endpoint.controllers)
        controller.identity == ticket.header.controller ||
            error("native terminal controller incarnation changed")
        controller.removed && return :removed
        controller.verified && !controller.retired || throw(TERMINAL_CONTROLLER_REVOKED)
        return _now!(endpoint) < ticket.deadline ? :waiting : :expired
    end
end

"Keep the cold endpoint available for a reader until exact release or its budget."
function wait_terminal_release!(endpoint::Endpoint, ticket::Ticket)
    while true
        release = terminal_release(endpoint, ticket)
        release === :waiting || return release
        at = with_thread_loop_lock(endpoint.loop) do _
            something(endpoint.last_at)
        end
        sleep(min(Client.remaining_ns(ticket.deadline, at), Client.SUPERVISION_INTERVAL_NS) / 1e9)
    end
end

function rejection!(
    endpoint::Endpoint, header::Union{Nothing,Envelope.RequestHeader}, result::Int32
)
    Hsm.dispatch!(endpoint, :Rejected, (; header, result))
    return nothing
end

function _reject!(endpoint::Endpoint, header, result)
    reply =
        header === nothing ? Envelope.ReplyHeader(endpoint.instance, result) :
        Envelope.ReplyHeader(
            header.controller, endpoint.instance, header.token, header.operation, result
        )
    endpoint.rejection = Client.encode_rejection(
        endpoint.profile, reply, endpoint.lifecycle
    )
    publish!(endpoint)
    return nothing
end

function _correlation(endpoint::Endpoint, header::Envelope.RequestHeader, bytes)
    header.endpoint_instance == endpoint.instance || return Int32(-Base.Libc.ESTALE)
    controller_present(endpoint, header.controller) || return Int32(-Base.Libc.ESTALE)
    header.token < endpoint.last_token && return Int32(-Base.Libc.ESTALE)
    for previous in (endpoint.pending, endpoint.terminal_request)
        previous === nothing && continue
        if header.token == previous.header.token
            return header.controller == previous.header.controller &&
                   header.operation == previous.header.operation &&
                   bytes == previous.payload ? REPLAY_REQUEST : Int32(-Base.Libc.EALREADY)
        end
    end
    header.token > endpoint.last_token || return Int32(-Base.Libc.ESTALE)
    return nothing
end

function admission(endpoint::Endpoint, header::Envelope.RequestHeader, bytes)
    result = _correlation(endpoint, header, bytes)
    result === nothing || return result
    admitted = Ref(Int32(0))
    Hsm.dispatch!(endpoint, :AdmissionChecked, admitted)
    return admitted[]
end

function _replay_or_reject!(endpoint::Endpoint, request)
    result = _correlation(endpoint, request.header, request.bytes)
    result === nothing && return false
    if result == REPLAY_REQUEST
        publish!(endpoint)
    else
        _reject!(endpoint, request.header, result)
    end
    return true
end

function _ticket(endpoint::Endpoint{P,C}, request) where {P,C}
    budget = Client.budget_ns(endpoint.profile, request.header.budget_ns)
    deadline = try
        Base.Checked.checked_add(request.received, budget)
    catch
        return nothing
    end
    return Ticket{C}(request.header, request.command, request.bytes, deadline)
end

# Native callbacks retain their own receipt; native submission checks read this
# source again under the loop lock, independently of any Agent decision cache.
function _now!(endpoint::Endpoint)
    at = Clocks.time_nanos(endpoint.clock)::Int64
    if endpoint.last_at !== nothing && at < endpoint.last_at
        endpoint.failure = "native owner clock regressed"
        throw(Client.UnknownOutcome(endpoint.failure))
    end
    endpoint.last_at = at
    return at
end

requested_event(header, command, bytes, received) = (; header, command, bytes, received)

function stage!(endpoint::Endpoint{P,C}, pod::Pod) where {P,C}
    received = _now!(endpoint)
    operational(endpoint)
    header = nothing
    # Only request decoding is classified as invalid input. Publication failure
    # is fatal and must never turn an accepted, executable ticket into rejection.
    decoded = try
        header, payload = Envelope.decode_request(pod)
        command = Client.decode_request(endpoint.profile, header, payload)
        (command, copy(Pod(payload).data))
    catch error
        return rejection!(endpoint, header, Int32(-Base.Libc.EINVAL))
    end
    command, bytes = decoded
    Hsm.dispatch!(endpoint, :Requested, requested_event(header, command, bytes, received))
    return nothing
end

"Create an inactive no-port endpoint on the owner's existing Core/ThreadLoop."
function Endpoint(
    profile::P,
    ::Type{C},
    loop::ThreadLoop,
    core::CoreConnection,
    name::AbstractString,
    instance::Int64,
    lifecycle::L;
    publisher = update_params!,
    properties_extra = Dict{String,String}(),
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
) where {P<:Client.AbstractProfile,C,L}
    instance > 0 || throw(ArgumentError("native owner instance must be positive"))
    0 < ncodeunits(name) <= 128 && isvalid(name) && !occursin('\0', name) ||
        throw(ArgumentError("native owner name must be bounded nonempty UTF-8"))
    L === Client.lifecycle_type(profile) ||
        throw(ArgumentError("wrong native owner lifecycle type"))
    initial = Envelope.encode_completion(
        Envelope.ReplyHeader(instance, Int32(0)),
        SPA.Struct();
        endpoint = Client.reply_endpoint(profile),
    )
    rejected = Client.encode_rejection(
        profile, Envelope.ReplyHeader(instance, Int32(-Base.Libc.EINVAL)), lifecycle
    )
    endpoint = Endpoint{P,C,L,typeof(publisher),typeof(clock)}(
        profile,
        loop,
        nothing,
        nothing,
        instance,
        lifecycle,
        publisher,
        Controller[],
        Dict{UInt32,Controller}(),
        nothing,
        0,
        nothing,
        initial,
        rejected,
        nothing,
        false,
        nothing,
        clock,
        nothing,
    )
    try
        with_thread_loop_lock(loop) do _
            endpoint.registry = Registry(core)
            properties = Dict(
                "node.name" => String(name),
                "media.class" => "Control",
                "pipewireao.rtc-control.protocol" => Client.PROTOCOL,
                "pipewireao.rtc-control.profile" => Client.profile_name(profile),
                "pipewireao.rtc-control.instance" => string(instance),
                "pipewireao.rtc-control.owner-pid" => string(getpid()),
            )
            any(key -> haskey(properties, key), keys(properties_extra)) && throw(
                ArgumentError("extra native properties cannot replace common identity")
            )
            merge!(properties, properties_extra)
            endpoint.filter = Filter(
                core,
                String(name);
                properties,
                on_param_changed = (filter, port, id, pod) -> begin
                    if port === nothing && id == SPA.PARAM_PROPS && pod !== nothing
                        stage!(endpoint, pod)
                    end
                    nothing
                end,
            )
            # Connect publishes the initial set. A pre-connect update appends
            # another copy of every record on the native filter.
            connect!(
                something(endpoint.filter);
                flags = FILTER_ASYNC | FILTER_INACTIVE,
                params = [capability(endpoint), endpoint.completion, endpoint.rejection],
            )
        end
        return endpoint
    catch primary
        try
            close(endpoint)
        catch cleanup
            throw(CompositeException([primary, cleanup]))
        end
        rethrow()
    end
end

function poll!(endpoint::Endpoint)
    with_thread_loop_lock(endpoint.loop) do _
        operational(endpoint)
        refresh_controllers!(endpoint)
    end
    return nothing
end

"Take the sole staged ticket for execution outside the PipeWire loop lock."
function take!(endpoint::Endpoint{P,C}) where {P,C}
    return with_thread_loop_lock(endpoint.loop) do _
        operational(endpoint)
        refresh_controllers!(endpoint)
        result = Ref{Union{Nothing,Ticket{C}}}(nothing)
        Hsm.dispatch!(endpoint, :Taken, result)
        return result[]
    end
end

function check_ticket(endpoint::Endpoint, ticket::Ticket)
    with_thread_loop_lock(endpoint.loop) do _
        operational(endpoint)
        Hsm.dispatch!(endpoint, :Checked, ticket)
    end
    return nothing
end

function _check_ticket(endpoint::Endpoint, ticket::Ticket)
    endpoint.pending === ticket || error("native owner ticket is not applying")
    refresh_controllers!(endpoint)
    controller_present(endpoint, ticket.header.controller) || throw(CONTROLLER_DISAPPEARED)
    _now!(endpoint) < ticket.deadline || throw(TICKET_EXPIRED)
    return nothing
end

function complete!(
    endpoint::Endpoint, ticket::Ticket, completion::Pod; terminal::Bool = false
)
    with_thread_loop_lock(endpoint.loop) do _
        operational(endpoint)
        Hsm.dispatch!(endpoint, :Completed, (; ticket, completion, terminal))
        # Separate run-to-completion steps, one native-lock transaction. The
        # terminal gate closes before publication; only successful publication
        # retires the applying ticket.
        Hsm.dispatch!(endpoint, :CompletionReady, ticket)
    end
    return nothing
end

function _publish_completion!(endpoint::Endpoint, ticket::Ticket)
    endpoint.pending === ticket || error("native owner ticket is not applying")
    publish!(endpoint)
    endpoint.terminal_request = ticket
    endpoint.pending = nothing
    return nothing
end

function state!(endpoint::Endpoint{P,C,L}, lifecycle::L) where {P,C,L}
    with_thread_loop_lock(endpoint.loop) do _
        operational(endpoint)
        Hsm.dispatch!(endpoint, :LifecycleObserved, lifecycle)
    end
    return nothing
end

function Base.close(endpoint::Endpoint)
    endpoint.closed && return nothing
    failures = Exception[]
    with_thread_loop_lock(endpoint.loop) do _
        endpoint.closed = true
        for controller in Iterators.flatten(
            (endpoint.controllers, values(endpoint.pending_controller_binds)),
        )
            try
                close_controller_proxy!(controller)
            catch error
                push!(failures, error)
            end
        end
        empty!(endpoint.pending_controller_binds)
        for resource in (endpoint.filter, endpoint.registry)
            resource === nothing && continue
            try
                close(resource)
            catch error
                push!(failures, error)
            end
        end
    end
    isempty(failures) || throw(CompositeException(failures))
    return nothing
end

"""Owned native resources for a cold control endpoint.

The serialized caller owns resource lifetime and effects. Callback observations
and endpoint state are protected by the native ThreadLoop lock; `wake` is only an
atomic notification hint. Registry-listener removal precedes endpoint/core/context
destruction, and every cleanup failure is retained.
"""
mutable struct Transport{P<:Client.AbstractProfile,C,E,L}
    profile::P
    loop::ThreadLoop
    context::Context{ThreadLoop}
    core::C
    endpoint::E
    registry_listener::L
    acknowledged_sequence::Base.RefValue{Cint}
    wake::Base.Threads.Atomic{Bool}
    closed::Bool
end

"""
    Transport(profile, remote, name, instance, lifecycle; clock, application_name, loop_name)

Own the ThreadLoop, Context, Core and inactive control endpoint for one serialized
owner. The profile implements `ControlClient.command_type` and the existing
server codecs. The caller supplies the initial lifecycle and owns `close`.
Native callbacks only stage requests and wake hints; they do not apply effects.
"""
function Transport(
    profile::P,
    remote::AbstractString,
    name::AbstractString,
    instance::Int64,
    lifecycle;
    clock::Clocks.AbstractNanoClock = Clocks.SystemNanoClock(),
    application_name::Union{Nothing,AbstractString} = nothing,
    loop_name::AbstractString = "rtc-control",
) where {P<:Client.AbstractProfile}
    path = Client.private_remote(remote)
    commands = Client.command_type(profile)
    loop = ThreadLoop(loop_name)
    context = core = endpoint = registry_listener = nothing
    endpoint_ref = Ref{Union{Nothing,Endpoint}}(nothing)
    acknowledged_sequence = Ref{Cint}(-1)
    wake = Base.Threads.Atomic{Bool}(false)
    connection_failure = Ref{Union{Nothing,String}}(nothing)
    try
        transport = with_thread_loop_lock(loop) do _
            properties =
                application_name === nothing ? Dict{String,String}() :
                Dict("application.name" => String(application_name))
            opened_context = Context(loop; properties)
            context = opened_context
            opened_core = CoreConnection(
                opened_context;
                properties = Dict("remote.name" => path),
                on_done = (core, id, sequence) -> begin
                    id == 0 && (acknowledged_sequence[] = sequence)
                    nothing
                end,
                on_error = (core, id, sequence, error) -> begin
                    current = endpoint_ref[]
                    controller_bind_failed(current, id, error) && return nothing
                    connection_failure[] = sprint(showerror, error)
                    current === nothing || (current.failure = connection_failure[])
                    wake[] = true
                    nothing
                end,
            )
            core = opened_core
            opened_endpoint = Endpoint(
                profile,
                commands,
                loop,
                opened_core,
                name,
                instance,
                lifecycle;
                clock,
                publisher = (filter, params) -> begin
                    wake[] = true
                    update_params!(filter, params)
                end,
            )
            endpoint = opened_endpoint
            # Endpoint opened its registry on this core. Keep that concrete
            # type for the listener and the enclosing transport.
            registry = something(opened_endpoint.registry)::Registry{typeof(opened_core)}
            listener = add_listener!(
                registry;
                on_global_added = (registry, global_object) -> (wake[] = true; nothing),
                on_global_removed = (registry, id) -> (wake[] = true; nothing),
            )
            registry_listener = listener
            endpoint_ref[] = opened_endpoint
            connection_failure[] === nothing || (opened_endpoint.failure = connection_failure[])
            Transport(
                profile, loop, opened_context, opened_core, opened_endpoint,
                listener, acknowledged_sequence, wake, false,
            )
        end
        start!(loop)
        return transport
    catch primary
        failures = Exception[primary]
        try
            with_thread_loop_lock(loop) do _
                for resource in (registry_listener, endpoint, core, context)
                    resource === nothing && continue
                    try
                        close(resource)
                    catch cleanup
                        push!(failures, cleanup)
                    end
                end
            end
        catch cleanup
            push!(failures, cleanup)
        end
        try
            close(loop)
        catch cleanup
            push!(failures, cleanup)
        end
        length(failures) == 1 && rethrow()
        throw(CompositeException(failures))
    end
end

"Read the prepared atomic wake hint without polling native objects."
@inline has_pending(runtime::Transport) = runtime.wake[]

"Consume the old wake hint before polling; callbacks can publish a new hint."
function poll!(runtime::Transport)
    Base.Threads.atomic_xchg!(runtime.wake, false)
    return poll!(runtime.endpoint)
end

"Take a staged ticket outside callbacks, consuming only the preceding wake hint."
function take!(runtime::Transport)
    Base.Threads.atomic_xchg!(runtime.wake, false)
    return take!(runtime.endpoint)
end
"""Publish the result of an accepted ticket after the sole owner has applied it."""
function complete!(
    runtime::Transport,
    ticket::Ticket,
    lifecycle,
    details...;
    result::Int32 = Int32(0),
    message::AbstractString = "",
    terminal::Bool = false,
)
    header = Envelope.ReplyHeader(
        ticket.header.controller,
        runtime.endpoint.instance,
        ticket.header.token,
        ticket.header.operation,
        result,
    )
    completion = Client.encode_completion(
        runtime.profile, header, lifecycle, details..., message
    )
    complete!(runtime.endpoint, ticket, completion; terminal)
    return nothing
end

"""Synchronize a terminal publication before removing the public endpoint."""
function flush_terminal!(
    runtime::Transport, deadline::Union{Int64,Float64}; check = () -> nothing
)
    deadline = Client._deadline_ns(deadline)
    sequence = with_thread_loop_lock(runtime.loop) do _
        operational(runtime.endpoint)
        Client._supervise(check)
        Client.deadline_check(deadline, Client.NO_CHECK, _now!(runtime.endpoint))
        PipeWireAO.sync!(runtime.core)
    end
    while true
        Client._supervise(check)
        observed, at = with_thread_loop_lock(runtime.loop) do _
            operational(runtime.endpoint)
            at = _now!(runtime.endpoint)
            Client.deadline_check(deadline, Client.NO_CHECK, at)
            (runtime.acknowledged_sequence[] == sequence, at)
        end
        observed && return nothing
        sleep(min(Client.remaining_ns(deadline, at), Client.SUPERVISION_INTERVAL_NS) / 1e9)
    end
end

function Base.close(runtime::Transport)
    runtime.closed && return nothing
    runtime.closed = true
    failures = Exception[]
    try
        with_thread_loop_lock(runtime.loop) do _
            for resource in
                (runtime.registry_listener, runtime.endpoint, runtime.core, runtime.context)
                try
                    close(resource)
                catch error
                    push!(failures, error)
                end
            end
        end
    catch error
        push!(failures, error)
    end
    try
        close(runtime.loop)
    catch error
        push!(failures, error)
    end
    isempty(failures) || throw(CompositeException(failures))
    return nothing
end


end # module ControlEndpoint

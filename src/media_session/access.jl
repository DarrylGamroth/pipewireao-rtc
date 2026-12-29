include("viewers.jl")

# PipeWire permission.h. Execute also allows Registry.destroy on a visible
# object, so grant read alone on graphs, ports, links and other clients.
const PERM_READ = UInt32(0o400)
const PERM_WRITE = UInt32(0o200)
const PERM_EXECUTE = UInt32(0o100)

struct AccessAdded <: AbstractEvent
    id::UInt32
    serial::UInt64
end

"""Native client permissions owned by the same task as session admission."""
struct SessionAccess
    socket::String
    unit::Union{Nothing,String}
    clients::Dict{UInt32,UInt64}
    writers::Set{UInt32}
    viewers::Dict{UInt32,Viewer}
end
SessionAccess(remote, unit) =
    SessionAccess(
        basename(remote), unit, Dict{UInt32,UInt64}(), Set{UInt32}(), Dict{UInt32,Viewer}()
    )

function session_access(remote, spec, deployment, manager)
    if !DeploymentConfiguration.has_managed_graphs(spec)
        manager === nothing || throw(ArgumentError("unexpected manager descriptor"))
        return nothing
    end
    if deployment !== nothing && get(deployment.record["owners"]["core"], "external", false)
        manager === nothing || throw(ArgumentError("independent core received a manager descriptor"))
        unit = deployment.request.unit
        SystemdOwners.session_instance(unit)
        return SessionAccess(ControlClient.private_remote(remote), unit)
    end
    manager !== nothing ||
        throw(ArgumentError("session-controlled graphs require an exclusive manager connection"))
    return SessionAccess(remote, nothing)
end

function verify_manager(access, props)
    site = access.unit !== nothing
    socket = site ? access.socket : access.socket * "-manager"
    label = site ? "rtc-manager-v1" : "unrestricted"
    get(props, "pipewire.access", "") == label &&
    get(props, "pipewire.sec.socket", "") == socket &&
    get(props, "pipewire.sec.pid", "") == string(getpid()) &&
    get(props, "pipewire.sec.uid", "") == string(Libc.getuid()) ||
        throw(ArgumentError("MediaSession lacks exclusive manager access"))
    return nothing
end

function verify_site_manager(access, registry, info, client_id)
    get(info.properties, DeploymentConfiguration.MANAGER_UNIT_KEY, nothing) == access.unit ||
        throw(ArgumentError("independent core has no access policy for $(access.unit)"))
    client = PipeWireAO.find_global(registry, client_id)
    client !== nothing && client.type == PipeWireAO.CLIENT_INTERFACE ||
        throw(ArgumentError("independent core refused MediaSession manager access"))
    return verify_manager(access, client.properties)
end

# Never grant wildcard access. In particular, read permission on a Factory
# permits creating objects. Client nodes are needed for the controller marker.
function visible_object(object, endpoint = nothing)
    object.id == endpoint && return false
    object.type == PipeWireAO.FACTORY_INTERFACE &&
        return get(object.properties, "factory.name", "") == PipeWireAO.CLIENT_NODE_FACTORY
    return object.type in (
        PipeWireAO.CLIENT_INTERFACE, PipeWireAO.NODE_INTERFACE,
        PipeWireAO.PORT_INTERFACE, PipeWireAO.LINK_INTERFACE,
    )
end

function grant!(session, id, serial, permissions)
    client = find_object(session, id)
    client !== nothing && !client.removed && client.serial == serial &&
        registry_serial(session, id) == serial || return
    PipeWireAO.update_permissions!(client.proxy, permissions)
end

function authorize_controllers!(session, access)
    isopen(session.endpoint) || return
    endpoint = node_id(session.endpoint)
    endpoint == typemax(UInt32) && return
    target = PipeWireAO.find_global(session.registry, endpoint)
    target === nothing && return
    # A retired endpoint's numeric ID must never authorize a replacement Node.
    get(target.properties, "client.id", "") == string(session.client_id) ||
        throw(ArgumentError("session endpoint lost its manager binding"))
    writers = Set{UInt32}()
    for fact in session.controller_facts
        id = fact.identity.global_id
        Ingress.admitted_controller(session.ingress, id) === nothing && continue
        marker = find_object(session, id)
        marker === nothing && continue
        client = _node_client(marker)
        haskey(access.clients, client) || continue
        peer = find_object(session, client)
        peer === nothing && continue
        get(peer.global_properties, "pipewire.sec.pid", "") == string(fact.identity.pid) ||
            continue
        push!(writers, client)
    end
    for (id, serial) in access.clients
        (id in writers) == (id in access.writers) && continue
        mask = id in writers ? PERM_READ | PERM_WRITE | PERM_EXECUTE : UInt32(0)
        grant!(session, id, serial, [Permission(endpoint, mask)])
    end
    empty!(access.writers)
    union!(access.writers, writers)
end

# A daemon module such as queue uses pw_context_connect_self. It has no
# listening socket and already owns its internal connection. Never add it to
# the peer grant set. Only accept the daemon's own transport credentials.
function internal_core_client(access, props, pid)
    return !haskey(props, "pipewire.sec.socket") &&
           get(props, "pipewire.sec.pid", "") == string(pid) &&
           get(props, "pipewire.sec.uid", "") == string(Libc.getuid()) &&
           get(props, "pipewire.access", "") ==
           (access.unit === nothing ? "default" : "rtc-denied")
end

function update!(session, event::AccessAdded)
    access = something(session.access)
    object = PipeWireAO.find_global(session.registry, event.id)
    object !== nothing && _serial(object.properties) == event.serial || return
    isopen(session.endpoint) || return
    endpoint = node_id(session.endpoint)
    if object.id == endpoint
        authorize_controllers!(session, access)
        return
    elseif object.type == PipeWireAO.NODE_INTERFACE
        request_viewer!(session, access, object)
    elseif object.type == PipeWireAO.CLIENT_INTERFACE
        props = object.properties
        if object.id == session.client_id
            return verify_manager(access, props)
        end
        internal_core_client(access, props, session.configuration["core.owner"]["pid"]) &&
            return
        # An unverified contender has no grant and cannot publish a marker.
        access.unit !== nothing && get(props, "pipewire.access", "") == "rtc-request" && return
        get(props, "pipewire.access", "") == "rtc" ||
            throw(ArgumentError("unexpected access on managed PipeWire core"))
        get(props, "pipewire.sec.uid", "") == string(Libc.getuid()) &&
        get(props, "pipewire.sec.socket", "") == access.socket || return
        bind_object!(session, object)
        permissions = Permission[
            Permission(item.id, PERM_READ) for item in PipeWireAO.globals(session.registry)
            if visible_object(item, endpoint)
        ]
        # Restoring Core read resumes the suspended client.
        push!(permissions, Permission(UInt32(0), PERM_READ | PERM_EXECUTE))
        grant!(session, event.id, event.serial, permissions)
        access.clients[event.id] = event.serial
    end
    for (id, serial) in access.clients
        id == event.id && continue
        grant!(session, id, serial, [Permission(event.id, PERM_READ)])
    end
end

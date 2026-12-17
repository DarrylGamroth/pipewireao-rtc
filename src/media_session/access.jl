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
    clients::Dict{UInt32,UInt64}
    writers::Set{UInt32}
end
SessionAccess(remote) = SessionAccess(basename(remote), Dict{UInt32,UInt64}(), Set{UInt32}())

# Never grant wildcard access. In particular, read permission on a Factory
# permits creating objects. Client nodes are needed for the controller marker.
function visible_object(object, endpoint = nothing)
    object.id == endpoint && return false
    object.type == "PipeWire:Interface:Factory" &&
        return get(object.properties, "factory.name", "") == "client-node"
    return object.type in (
        "PipeWire:Interface:Client", "PipeWire:Interface:Node",
        "PipeWire:Interface:Port", "PipeWire:Interface:Link",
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

function update!(session, event::AccessAdded)
    access = something(session.access)
    object = PipeWireAO.find_global(session.registry, event.id)
    object !== nothing && _serial(object.properties) == event.serial || return
    isopen(session.endpoint) || return
    endpoint = node_id(session.endpoint)
    if object.id == endpoint
        authorize_controllers!(session, access)
        return
    elseif object.type == "PipeWire:Interface:Client"
        props = object.properties
        if object.id == session.client_id
            get(props, "pipewire.access", "") == "unrestricted" &&
            get(props, "pipewire.sec.socket", "") == access.socket * "-manager" &&
            get(props, "pipewire.sec.pid", "") == string(getpid()) ||
                throw(ArgumentError("MediaSession lacks manager access"))
            return
        end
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

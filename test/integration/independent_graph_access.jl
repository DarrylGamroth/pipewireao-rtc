# Pass the directory containing libpipewire-module-rtc-access.so.
# With an installed session template, --discovery-only checks SDK bootstrap
# without trying to create a transient instance of the installed unit.
using PipeWireAO, PipeWireAORTC, Test, UUIDs
import Clocks
include(joinpath(@__DIR__, "..", "control_private_core.jl"))
include("attachment_fixture.jl")

const PREFIX = String(PipeWireAO.LibPipeWire.PipeWireAO_jll.artifact_dir)

function attach(socket, directory, pid, unit)
    path, snapshot = attachment_fixture(socket, directory, pid, PREFIX; unit)
    clock = Clocks.SystemNanoClock()
    attachment = (; snapshot..., deadline = Clocks.time_nanos(clock) + 20_000_000_000)
    return RTC.Session(path; attachment, clock)
end

function manage(socket, directory, pid, unit)
    session = attach(socket, directory, pid, unit)
    try
        wait_proof(30, "controller admission") do
            RTC.Agent.do_work(session)
            session.controller !== nothing
        end
        # Even a second connection from this exact MainPID must be denied.
        @test_throws "manager access" attach(socket, directory, pid, unit)
        target = only(find_globals(session.registry; properties = ("node.name" => "graph",)))
        @test target.permissions & RTC.PERM_WRITE != 0
        node = PipeWireAO.bind(session.registry, target, Node)
        try
            pod = Pod(PipeWireAO.props_param(SPA.Props(["test" => Pod(true)])))
            set_param!(node, SPA.PARAM_PROPS, pod)
            serial = PipeWireAO.sync!(session.core)
            wait_proof(5, "manager sync") do
                PipeWireAO.iterate!(session.loop)
                any(e -> e isa RTC.CoreDone && e.sequence == serial, session.queue.records)
            end
        finally
            close(node)
        end
    finally
        close(session)
    end
end

function check_site(modules; discovery_only = false)
    unit = "pipewireao-session@access-$(first(string(uuid4()), 8)).service"
    with_control_private_core(; remote_name = "unrestricted") do socket, dir, daemon
        chmod(dirname(socket), 0o700)
        pid = getpid(daemon)
        @test_throws "access policy" Launch.verify_external_core(
            PREFIX, socket, pid, Dict(ENV); manager_unit = unit
        )
        @test_throws "access policy" attach(socket, dir, pid, unit)
    end
    site_access = (; unit, directory = realpath(modules))
    bus = get(ENV, "DBUS_SESSION_BUS_ADDRESS", "unix:path=$(ENV["XDG_RUNTIME_DIR"])/bus")
    with_control_private_core(; site_access, remote_name = "access-test") do socket, dir, daemon
        pid = getpid(daemon)
        @test !ispath(socket * "-manager")
        @test isnothing(Launch.verify_external_core(PREFIX, socket, pid, Dict(ENV); manager_unit = unit))
        @test_throws "access policy" Launch.verify_external_core(
            PREFIX, socket, pid, Dict(ENV); manager_unit = "wrong.service"
        )
        @test_throws "manager access" attach(socket, dir, pid, unit)
        loop = MainLoop()
        context = Context(loop)
        errors = Cint[]
        peer = CoreConnection(context; properties = Dict("remote.name" => socket),
            on_error = (_, _, _, err) -> push!(errors, err.code))
        registry = Registry(peer)
        changes = Ref(0)
        graph = Filter(peer, "graph"; properties = Dict("node.name" => "graph"),
            on_param_changed = (_, _, id, _) -> id == SPA.PARAM_PROPS && (changes[] += 1))
        try
            PipeWireAO.connect!(graph; flags = PipeWireAO.FILTER_INACTIVE | PipeWireAO.FILTER_ASYNC)
            wait_proof(10, "publish before MediaSession") do
                PipeWireAO.iterate!(loop)
                node_id(graph) != typemax(UInt32)
            end
            id = node_id(graph)
            # The bootstrap client and MediaSession must agree on the SDK factory.
            factories = filter(PipeWireAO.globals(registry)) do item
                item.type == "PipeWire:Interface:Factory"
            end
            @test RTC.visible_object(only(factories))
            @test find_global(registry, id) === nothing
            discovery_only && return
            for round in 1:2
                julia = Base.julia_cmd().exec[1]
                project = dirname(Base.active_project())
                env = ["--setenv=$key" for key in ("JULIA_DEPOT_PATH", "PIPEWIREAO_CONFIG_DIR",
                    "PIPEWIREAO_MODULE_DIR", "PIPEWIREAO_SPA_PLUGIN_DIR", "LD_LIBRARY_PATH")]
                cmd = `systemd-run --user --pipe --wait --collect --unit=$unit
                    -p RuntimeMaxSec=180 $env $julia --startup-file=no --threads=1,0
                    --project=$project $(@__FILE__) --manager $socket $dir $pid $unit`
                command = addenv(cmd, "DBUS_SESSION_BUS_ADDRESS" => bus)
                child = run(pipeline(command; stdout, stderr); wait = false)
                wait_proof(200, "independent manager cycle") do
                    PipeWireAO.iterate!(loop)
                    process_exited(child)
                end
                success(child) || error("manager cycle $round failed")
                @test changes[] == round
                @test node_id(graph) == id
                target = find_global(registry, id)
                @test target.permissions == RTC.PERM_READ
                proxy = PipeWireAO.bind(registry, target, Node)
                try
                    pod = Pod(PipeWireAO.props_param(SPA.Props(["test" => Pod(false)])))
                    set_param!(proxy, SPA.PARAM_PROPS, pod)
                    wait_proof(5, "direct graph write refusal") do
                        PipeWireAO.iterate!(loop)
                        !isempty(errors)
                    end
                    @test popfirst!(errors) == -Base.Libc.EACCES
                    @test changes[] == round
                finally
                    close(proxy)
                end
            end
        finally
            foreach(close, (graph, registry, peer, context, loop))
        end
    end
end

if first(ARGS) == "--manager"
    manage(ARGS[2], ARGS[3], parse(Int, ARGS[4]), ARGS[5])
elseif first(ARGS) == "--discovery-only"
    @testset "Independent SDK client-node discovery" begin
        check_site(only(ARGS[2:end]); discovery_only = true)
    end
else
    @testset "Independent graph write authority across RTC restarts" check_site(only(ARGS))
end

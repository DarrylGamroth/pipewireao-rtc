import PipeWireAO
using Test, PipeWireAORTC, Sockets
using PipeWireAORTC: SessionConfiguration

@testset "SDK directories and native library resolve together" begin
    D = PipeWireAORTC.DeploymentConfiguration
    for relative in ("lib", "lib64", joinpath("lib", "platform"))
        mktempdir() do prefix
            directory = joinpath(prefix, relative)
            mkpath(joinpath(directory, "pipewire-ao-5.0"))
            mkpath(joinpath(directory, "spa-ao-5.0"))
            mkpath(joinpath(prefix, "bin"))
            touch(joinpath(prefix, "bin", "pipewire-ao"))
            touch(joinpath(prefix, "bin", "pwao-spa-json-dump"))
            library = touch(joinpath(directory, "libpipewire-ao-5.0.so"))
            paths = D.installed_paths(prefix)
            @test D.sdk_library(paths["library"]) == library
            @test paths["modules"] == joinpath(directory, "pipewire-ao-5.0")
            @test paths["spa"] == joinpath(directory, "spa-ao-5.0")
            duplicate = mkpath(joinpath(prefix, "lib", "duplicate"))
            touch(joinpath(duplicate, "libpipewire-ao-5.0.so"))
            @test_throws D.DeploymentError D.installed_paths(prefix)
        end
    end
end

@testset "RTC-owned managed SDK selection" begin
    launch = PipeWireAORTC.SessionLaunch
    sdk = PipeWireAO.LibPipeWire.PipeWireAO_jll.artifact_dir
    paths = PipeWireAORTC.DeploymentConfiguration.installed_paths(sdk)
    env = Dict("LD_LIBRARY_PATH" => paths["library"], "PIPEWIREAO_MODULE_DIR" => paths["modules"])
    @test launch.check_managed_sdk(paths, env) === nothing
    @test_throws "PIPEWIREAO_PREFIX" launch.check_managed_sdk(
        paths, merge(env, Dict("PIPEWIREAO_MODULE_DIR" => "/other"))
    )
    mktempdir() do root
        daemon = joinpath(root, "pipewire-ao")
        selected = merge(paths, Dict("daemon" => daemon))
        for (compiled, linked) in (("5.0.1", "5.0.2"), ("5.0.2", "5.0.1"), ("6.0.0", "6.0.0"))
            write(daemon, "#!/bin/sh\necho Compiled with libpipewire $compiled\necho Linked with libpipewire $linked\n")
            chmod(daemon, 0o700)
            @test_throws "PIPEWIREAO_PREFIX" launch.check_managed_sdk(selected, env)
        end
    end
end

@testset "graph run control determines whether exclusive access is required" begin
    deployment = PipeWireAORTC.DeploymentConfiguration
    graph = Dict("node.name" => "test.graph")
    spec = Dict("graphs" => [graph])
    @test deployment.has_managed_graphs(spec)
    graph["ownership"] = "external"
    graph["run-control"] = "session"
    @test deployment.has_managed_graphs(spec)
    graph["run-control"] = "application"
    @test !deployment.has_managed_graphs(spec)
    @test !deployment.has_managed_graphs(Dict())
end

@testset "declared core-hosted session nodes" begin
    spec = Dict(
        "name" => "core-session",
        "source-owner" => "simulator",
        "owners" => [
            Dict(
                "role" => "simulator",
                "control-protocol" => "pipewireao.source-control/1",
                "control-node" => "simulator-wfs",
            ),
        ],
    )
    session = Dict(
        "sources" => [Dict("node.name" => "simulator-wfs")],
        "sinks" => [Dict("node.name" => "core-sink")],
        "graphs" => [],
        "links" =>
            [Dict("output" => "simulator-wfs:output_1", "input" => "core-sink:input_1")],
    )
    bindings = Dict(
        "RUNTIME" => "/tmp/core-session",
        "REMOTE" => "rtc-core-session",
        "SESSION_UUID" => "00000000-0000-0000-0000-000000000001",
        "SESSION_CONTROL_INSTANCE" => "21",
        "SESSION_CONTROLLER_INSTANCE" => "22",
        "ADMISSION_CONTROLLER_INSTANCE" => "23",
    )
    records = Dict(
        role => Dict{String,Any}(
            "role" => role,
            "pid" => pid,
            "state" => "running",
            "start-ticks" => 1,
            "invocation" => role * "-invocation",
            "cgroup" => "/owners/" * role,
        ) for (role, pid) in (("simulator", 42), ("core", 43))
    )
    records["simulator"]["control-instance"] = "24"
    mapping = Dict("simulator-wfs" => "simulator", "core-sink" => "core")
    configuration = SessionConfiguration.session_configuration(
        spec, session, bindings, records; node_owners = mapping
    )
    policy = configuration["pipewireao.session"]
    @test policy["startup.timeout-ms"] == 300000
    @test Set(keys(configuration)) ==
        Set(("context.properties", "context.modules", "pipewireao.session"))
    @test all(!startswith(key, "wireplumber.") for key in keys(configuration))
    @test Set(keys(policy)) ⊇ Set((
        "session",
        "owners",
        "source",
        "auxiliary-sources",
        "node.pids",
        "core.owner",
        "instance",
        "controller.instance",
        "session.uuid",
        "node.name",
        "controller.node.name",
        "admission.controller-instance",
        "startup.timeout-ms",
        "properties",
    ))
    @test policy["properties"]["pipewireao.rtc.session.session-uuid"] ==
        bindings["SESSION_UUID"]
    @test !haskey(policy, "journal.path")
    @test !haskey(policy["properties"], "pipewireao.rtc.session.journal")

    acquisition = merge(first(spec["owners"]), Dict(
        "control-protocol" => "pipewireao.rtc.calibration-lifecycle/1",
        "instrument" => 42017,
    ))
    rendered = SessionConfiguration.session_configuration(
        merge(spec, Dict("owners" => [acquisition])), session, bindings, records;
        node_owners = mapping,
    )["pipewireao.session"]
    @test rendered["source"]["instrument"] === UInt32(42017)
    @test only(rendered["owners"])["instrument"] === UInt32(42017)

    mktempdir() do directory
        for setting in (:path, :property)
            stale = deepcopy(configuration)
            old_policy = stale["pipewireao.session"]
            if setting === :path
                old_policy["journal.path"] = joinpath(
                    directory, "missing", "history.sqlite3"
                )
            else
                old_policy["properties"]["pipewireao.rtc.session.journal"] = "pipewireao.configuration/1"
            end
            path = joinpath(directory, "stale.conf")
            PipeWireAORTC.ScienceExport.write_spa_config(path, stale)
            withenv("PIPEWIREAO_CONFIG_NAME" => path) do
                @test_throws r"session journaling is retired; regenerate" PipeWireAORTC.MediaSession.Session(
                    path
                )
            end
            @test !ispath(joinpath(directory, "missing"))
        end
    end

    @testset "independent source binds the sealed data ports" begin
        launch = PipeWireAORTC.SessionLaunch
        owner = only(deepcopy(spec["owners"]))
        independent = merge(spec, Dict("owners" => [owner]))
        for protocol in ("unsupported/1", "", nothing)
            invalid = merge(owner, Dict{String,Any}(
                "control-protocol" => protocol,
                "bootstrap-protocol" => "pipewireao.rtc.owner-bootstrap/1",
            ))
            original = deepcopy(invalid)
            @test_throws "unsupported primary source protocol" launch.external_source!(independent, invalid)
            @test invalid == original
        end
        launch.external_source!(independent, owner)
        @test owner == Dict("role" => "simulator", "control-protocol" => "external-stream")
        independent_records = deepcopy(records)
        delete!(independent_records["simulator"], "control-instance")
        policy = SessionConfiguration.session_configuration(
            independent, session, bindings, independent_records; node_owners = mapping
        )["pipewireao.session"]
        @test policy["source"] == merge(owner, Dict("pid" => 42))
        @test policy["owners"] == [policy["source"]]
        @test policy["node.pids"] == Dict("simulator-wfs" => 42, "core-sink" => 43)
        @test policy["session"]["links"] == session["links"]
        @test isempty(policy["auxiliary-sources"])
        D = PipeWireAORTC.DeploymentConfiguration
        D.validate_external_owner!(owner, "simulator", [], Set{String}())
        mktempdir() do directory
            remote = joinpath(directory, "private-core")
            socket = listen(remote)
            try
                independent_records["core"]["external"] = true
                local_bindings = merge(bindings, Dict("REMOTE" => remote))
                config = SessionConfiguration.session_configuration(
                    independent, session, local_bindings, independent_records; node_owners = mapping)
                @test config["context.properties"]["remote.name"] == remote
                @test D.substitute("@RUNTIME@/@REMOTE@", local_bindings) == remote
                @test D.substitute("@RUNTIME@/rtc", local_bindings) == joinpath(bindings["RUNTIME"], "rtc")
                symlink(remote, joinpath(directory, "alias"))
                @test_throws ArgumentError SessionConfiguration.session_configuration(
                    independent, session, merge(local_bindings, Dict("REMOTE" => joinpath(directory, "alias"))),
                    independent_records; node_owners = mapping)
            finally
                close(socket)
            end
        end
        @test_throws D.DeploymentError D.validate_external_owner!(
            merge(owner, Dict("control-node" => "held")), "simulator", [], Set{String}())
        @test_throws D.DeploymentError D.validate_external_owner!(owner, "other", [], Set{String}())
    end

    spec["startup-timeout-ms"] = 900000
    budget_configuration = SessionConfiguration.session_configuration(
        spec, session, bindings, records; node_owners = mapping
    )
    @test budget_configuration["pipewireao.session"]["startup.timeout-ms"] == 900000
    delete!(spec, "startup-timeout-ms")
    @test policy["core.owner"] == Dict("pid" => 43, "nodes" => ["core-sink"])
    @test policy["node.pids"] == Dict("simulator-wfs" => 42, "core-sink" => 43)
    @test mapping == Dict("simulator-wfs" => "simulator", "core-sink" => "core")
    mapping["core-sink"] = "simulator"
    configuration = SessionConfiguration.session_configuration(
        spec, session, bindings, records; node_owners = mapping
    )
    policy = configuration["pipewireao.session"]
    @test isempty(policy["core.owner"]["nodes"])
    mktempdir() do runtime
        private = merge(bindings, Dict("RUNTIME" => runtime))
        D = PipeWireAORTC.DeploymentConfiguration
        links = D.session_links(session)
        path = SessionConfiguration.write_session_config(
            spec, session, private, records, runtime; node_owners = mapping, links
        )
        @test path == joinpath(runtime, "rtc/rtc.conf")
        @test isfile(path)
        prefix = String(PipeWireAO.LibPipeWire.PipeWireAO_jll.artifact_dir)
        saved = D.decode(path, prefix)["pipewireao.session"]["session"]
        @test saved["links"] == session["links"]
    end
    for count in (1, 36, 64)
        selected = merge(session, Dict("links" => fill(only(session["links"]), count)))
        compiled = SessionConfiguration.session_configuration(
            spec, selected, bindings, records; node_owners = mapping
        )
        @test length(compiled["pipewireao.session"]["session"]["links"]) == count
    end
    @test_throws SessionConfiguration.ConfigurationError SessionConfiguration.session_configuration(
        spec, merge(session, Dict("links" => [])), bindings, records; node_owners = mapping
    )
    @test_throws PipeWireAORTC.DeploymentConfiguration.DeploymentError SessionConfiguration.session_configuration(
        spec,
        merge(session, Dict("links" => fill(only(session["links"]), 65))),
        bindings,
        records;
        node_owners = mapping,
    )
    records["core"]["pid"] = 0
    @test_throws SessionConfiguration.ConfigurationError SessionConfiguration.session_configuration(
        spec, session, bindings, records; node_owners = mapping
    )
end

@testset "bounded cold startup budget" begin
    D = PipeWireAORTC.DeploymentConfiguration
    @test D.startup_timeout_ms(Dict()) == 300000
    for timeout in (1000, 300000, 900000, 3600000)
        @test D.startup_timeout_ms(Dict("startup-timeout-ms" => timeout)) == timeout
    end
    for timeout in (0, -1, true, 1000.0, "900000", 3600001)
        @test_throws D.DeploymentError D.startup_timeout_ms(
            Dict("startup-timeout-ms" => timeout)
        )
    end
end

@testset "exact headless RTC invocation and protected environment" begin
    D = PipeWireAORTC.DeploymentConfiguration
    contract = Dict(
        "argv" => ["@PACKAGE@/rtc/bin/pipewireao-rtc", "-c", "@RUNTIME@/rtc/rtc.conf"],
        "environment" => Dict{String,String}(),
    )
    @test D.validate_session_runtime(contract) === nothing
    @test D.session_executable(
        Dict("session-runtime" => contract), "/package", "/prefix"
    ) == "/package/rtc/bin/pipewireao-rtc"
    for argv in (
        ["@PACKAGE@/wireplumber/bin/wireplumber", "-c", "@RUNTIME@/rtc/rtc.conf"],
        [
            "@PACKAGE@/rtc/bin/pipewireao-rtc",
            "-c",
            "@RUNTIME@/rtc/rtc.conf",
            "-p",
            "ao-rtc",
        ],
        [
            "@PACKAGE@/rtc/bin/pipewireao-rtc",
            "-c",
            "@RUNTIME@/wireplumber/wireplumber.conf",
        ],
        ["@PACKAGE@/rtc/bin/pipewireao-rtc", "--config", "@RUNTIME@/rtc/rtc.conf"],
    )
        @test_throws D.DeploymentError D.validate_session_runtime(
            merge(contract, Dict("argv" => argv))
        )
    end
    for key in D.SESSION_PRIVATE_ENVIRONMENT
        @test_throws D.DeploymentError D.validate_session_runtime(
            merge(contract, Dict("environment" => Dict(key => "/untrusted")))
        )
    end
    registered = deepcopy(contract)
    registered["argv"][1] = "@PACKAGE@/rtc/bin/pipewireao-rtc"
    @test D.session_executable(
        Dict("runtime" => Dict(), "session-runtime" => registered),
        "/application",
        "/prefix",
    ) == "/application/rtc/bin/pipewireao-rtc"
    registered["argv"][1] = "@PREFIX@/bin/pipewireao-rtc"
    @test_throws D.DeploymentError D.session_executable(
        Dict("runtime" => Dict(), "session-runtime" => registered),
        "/application",
        "/prefix",
    )
    julia = D.selected_julia_executable(Base.julia_cmd().exec[1])
    project = realpath(dirname(Base.active_project()))
    code = "using PipeWireAORTC; exit(PipeWireAORTC.MediaSession.main(ARGS))"
    binding = Dict{String,Any}(
        "julia" => julia,
        "project" => project,
        "config" => "/runtime/rtc/rtc.conf",
        "argv" => [
            julia,
            "--startup-file=no",
            "--threads=1,0",
            "--project=" * project,
            "-e",
            code,
            "--",
            "-c",
            "/runtime/rtc/rtc.conf",
        ],
    )
    @test_throws D.DeploymentError D.verify_session_process(getpid(), binding)
    tampered = merge(binding, Dict("argv" => [julia, "-c", "/runtime/rtc/rtc.conf"]))
    @test_throws D.DeploymentError D.verify_session_process(getpid(), tampered)
    image = "/installed/image with spaces.so"
    # Include high major and minor bits as represented in Linux dev_t.
    id = Dict("device" => 0x12345000abcdefff, "inode" => 570)
    activation = Dict("julia" => julia, "project" => project, "julia-sysimage" => image,
                      "files" => Dict(image => id))
    with_image = D.session_process_binding(activation, binding["config"])
    cached = D.session_process_binding(merge(activation, Dict("installed-cache" => true)), binding["config"])
    @test cached["installed-cache"] === true
    @test "--compiled-modules=strict" in cached["argv"]
    @test_throws r"invalid headless RTC process arguments" D.verify_session_process(
        getpid(), merge(cached, Dict("argv" => with_image["argv"]))
    )
    @test_throws r"invalid installed RTC cache selection" D.verify_session_process(
        getpid(), merge(cached, Dict("installed-cache" => false))
    )
    selected = realpath(unsafe_string(Base.JLOptions().image_file))
    file = stat(selected)
    current = Dict("sysimage" => selected, "device" => file.device, "inode" => file.inode)
    @test open("/proc/self/maps") do maps
        any(line -> D.matches_sysimage_mapping(line, current), eachline(maps))
    end
    mapping = "1000-2000 r-xp 0000 12345def:abcff 570           $image"
    @test D.matches_sysimage_mapping(mapping, with_image)
    @test D.matches_sysimage_mapping(mapping * " (deleted)", with_image)
    @test !D.matches_sysimage_mapping(replace(mapping, " 570 " => " 571 "), with_image)
    @test !D.matches_sysimage_mapping(replace(mapping, "abcff" => "abdff"), with_image)
    @test with_image["sysimage"] == image
    @test with_image["argv"][4] == "--sysimage=" * image
    @test_throws r"invalid headless RTC process arguments" D.verify_session_process(
        getpid(), merge(with_image, Dict("sysimage" => "/other/image.so"))
    )
    @test_throws r"invalid headless RTC sysimage path" D.verify_session_process(
        getpid(), merge(with_image, Dict("sysimage" => "relative.so"))
    )
    @test_throws r"not the exact prepared headless RTC executable" D.verify_session_process(
        getpid(), with_image
    )
    template = read(
        joinpath(PipeWireAORTC.resource_root(), "pipewireao-session@.service.in"), String
    )
    @test occursin("ExecStart=@RTC_INSTALLED_COMMAND@ -c %t/pipewireao-session-%i/\${INVOCATION_ID}/rtc/rtc.conf", template)
    @test !occursin("-p ao-rtc", template)
end

@testset "ledger validation verifies the prepared native process" begin
    R = PipeWireAORTC.SessionRuntime
    C = PipeWireAORTC.Common
    D = PipeWireAORTC.DeploymentConfiguration
    mktempdir() do root
        invocation = "0"^32
        runtime = mkpath(joinpath(root, invocation))
        handle = R.Handle(
            "pipewireao-session@test.service",
            root,
            invocation,
            getpid(),
            UInt64(1),
            "/test",
            false,
            nothing,
        )
        C.write_json(
            joinpath(runtime, "launch.json"),
            Dict(
                "version" => 2,
                "unit" => handle.unit,
                "invocation" => invocation,
                "runtime" => runtime,
                "session_pid" => getpid(),
                "session_start_ticks" => 1,
                "session_executable" => "/sealed/rtc/bin/pipewireao-rtc",
                "session_process" => Dict(
                    "julia" => "/sealed/julia/bin/julia",
                    "project" => "/sealed/julia/env",
                    "config" => joinpath(runtime, "rtc/rtc.conf"),
                    "argv" => String[],
                ),
                "config" => joinpath(runtime, "rtc/rtc.conf"),
            ),
        )
        @test_throws D.DeploymentError R._ledger(handle)
        retained = R._retained_ledger(handle)
        @test retained["session_pid"] == getpid()
        @test retained["version"] == 2
        @test !haskey(retained, "wireplumber_pid") &&
            !haskey(retained, "wireplumber_start_ticks")
        # A stopped record still has every incarnation fence, even though it
        # cannot require a live native executable. Test each fence separately.
        path = joinpath(runtime, "launch.json")
        for (key, value) in (
            ("unit", "pipewireao-session@other.service"),
            ("invocation", "1"^32),
            ("runtime", joinpath(root, "other")),
            ("session_pid", getpid() + 1),
            ("session_start_ticks", 2),
        )
            changed = merge(retained, Dict(key => value))
            C.write_json(path, changed)
            @test_throws ArgumentError R._retained_ledger(handle)
        end
        C.write_json(path, retained)
        @test_throws D.DeploymentError R._ledger(handle)

        L = PipeWireAORTC.SessionLaunch
        @test L.validate_ledger(retained) === nothing
        for version in (1, 3, 2.0, "2", nothing)
            @test_throws ArgumentError L.validate_ledger(
                merge(retained, Dict("version" => version))
            )
        end
        @test_throws ArgumentError L.validate_ledger(Dict{String,Any}())
        old = merge(retained, Dict("version" => 1, "source_role" => "simulator"))
        C.write_json(path, old)
        before = read(path)
        @test_throws ArgumentError L.launch_record!(runtime, old)
        @test read(path) == before
        @test_throws ArgumentError L.load_record(runtime, invocation, "simulator")
        @test_throws ArgumentError L.cleanup_record!(runtime, old, invocation, "simulator")
        @test_throws ArgumentError L.cleanup_role!(old, "simulator", 0.0)
        @test_throws ArgumentError R._failed_start_record(root, handle.unit, invocation)
        @test_throws ArgumentError R._reconcile_failed_start!(
            root,
            handle.unit,
            root,
            joinpath(root, "missing.service"),
            true,
            ErrorException("injected start failure"),
        )
        @test_throws ArgumentError R.stop!(handle; deadline = 0.0)
        @test !handle.stop_attempted && read(path) == before
        @test_throws ArgumentError PipeWireAORTC.SessionAdmission.retire_record!(old, nothing)
        @test_throws ArgumentError L.start_analysis!(root, "", Dict(), old; deadline = 0, clock = nothing, paths = Dict(), project = root)
        @test read(path) == before
        L.launch_record!(runtime, retained)
        @test C.read_json(path) == retained

        # Final retained reports reject unsupported layouts before returning data.
        C.write_json(
            joinpath(root, "session.json"),
            Dict(
                "unit" => handle.unit,
                "runtime_root" => joinpath(root, "pipewireao-session-test"),
                "invocation" => invocation,
            ),
        )
        C.write_json(joinpath(root, "final-launch.json"), old)
        @test_throws ArgumentError R.final_record(root)
        C.write_json(joinpath(root, "final-launch.json"), retained)
        @test R.final_record(root) == retained
    end
end

module LaunchLedgerCleanupTests
const events = String[]
cancel_start_jobs!(args...; kwargs...) = push!(events, "cancel")
cancel_unit_starts!(invocation, unit; kwargs...) = push!(events, "cancel $unit")
cleanup_unit(unit; kwargs...) = push!(events, unit)
end

@testset "ledger versions fence cleanup before manager mutations" begin
    L = PipeWireAORTC.SessionLaunch
    C = PipeWireAORTC.Common
    invocation = "0123456789abcdef0123456789abcdef"
    mktempdir() do root
        runtime = mkpath(joinpath(root, invocation))
        path = joinpath(runtime, "launch.json")
        record = Dict(
            "version" => 1,
            "invocation" => invocation,
            "source_role" => "simulator",
            "owners" => Dict(),
            "error" => nothing,
        )
        C.write_json(path, record)
        before = read(path)
        withenv("INVOCATION_ID" => invocation) do
            empty!(LaunchLedgerCleanupTests.events)
            @test_throws ArgumentError L.cleanup_invocation!(
                root, invocation; source_role = "simulator", manager = LaunchLedgerCleanupTests
            )
            @test isempty(LaunchLedgerCleanupTests.events) && read(path) == before
            C.write_json(path, merge(record, Dict("version" => L.LEDGER_VERSION,
                                                 "source_role" => "detector")))
            @test_throws L.LaunchError L.cleanup_invocation!(
                root, invocation; source_role = "simulator", manager = LaunchLedgerCleanupTests
            )
            @test isempty(LaunchLedgerCleanupTests.events)
            for unreadable in (:missing, :malformed, :oversized)
                if unreadable === :missing
                    rm(path)
                elseif unreadable === :malformed
                    write(path, "{")
                else
                    write(path, " "^PipeWireAORTC.SystemdOwners.LAUNCH_RECORD_BYTES * "{}")
                end
                empty!(LaunchLedgerCleanupTests.events)
                @test_throws L.LaunchError L.cleanup_invocation!(
                    root, invocation; source_role = "simulator", manager = LaunchLedgerCleanupTests
                )
                @test LaunchLedgerCleanupTests.events == [
                    "cancel",
                    "cancel pipewireao-owner-$invocation-core.service",
                    "pipewireao-owner-$invocation-core.service",
                    "cancel pipewireao-owner-$invocation-simulator.service",
                    "pipewireao-owner-$invocation-simulator.service",
                ]
            end
        end
    end
end

@testset "Bounded launch records retain recovery identity" begin
    L = PipeWireAORTC.SessionLaunch
    S = PipeWireAORTC.SystemdOwners
    R = PipeWireAORTC.SessionRuntime
    mktempdir() do root
        id = "a"^32
        runtime = mkdir(joinpath(root, id))
        path = joinpath(runtime, "launch.json")
        owner = Dict{String,Any}("pid" => 42, "error" => "")
        record = Dict{String,Any}(
            "version" => L.LEDGER_VERSION, "runtime" => runtime, "invocation" => id,
            "source_role" => "detector", "owners" => Dict("detector" => owner), "padding" => "",
        )
        L.launch_record!(runtime, record)
        record["padding"] = "x"^(S.LAUNCH_RECORD_BYTES - filesize(path))
        L.launch_record!(runtime, record)
        @test filesize(path) == S.LAUNCH_RECORD_BYTES
        record["padding"] *= "x"
        @test_throws ArgumentError S.save_unit_record!(runtime, record)
        primary = ErrorException("owner failed")
        failure = try
            L.save_launch_failure!(runtime, record, primary)
        catch error
            error
        end
        @test failure isa CompositeException
        @test first(failure.exceptions) === primary
        @test last(failure.exceptions) isa ArgumentError
        @test filesize(path) == S.LAUNCH_RECORD_BYTES
        @test L.load_record(runtime, id, "detector")["invocation"] == id
        record["padding"] = ""
        diagnostic = repeat("α\\\"", 200_000)
        redirect_stderr(devnull) do
            for _ in 1:2
                L.analysis_error!(record, ErrorException(diagnostic))
                @test R._launch_record(root, id)["diagnostics_truncated"]
            end
            owner["error"] = diagnostic
            record["cleanup_errors"] = [diagnostic]
            S.save_unit_record!(runtime, record)
            S.write_launch_record(joinpath(root, "final-launch.json"), record)
        end
        saved = L.load_record(runtime, id, "detector")
        @test saved == S.read_launch_record(joinpath(root, "final-launch.json"))
        @test saved["owners"]["detector"]["pid"] == 42
        @test !isempty(saved["cleanup_errors"])
        @test saved["owners"]["detector"]["error"] != diagnostic
        @test owner["error"] == diagnostic
    end
end

module FailedStartPreflightTests
import Clocks
import PipeWireAORTC
const Common = PipeWireAORTC.Common
const Runtime = PipeWireAORTC.SessionRuntime
const _failed_start_record = Runtime._failed_start_record
_read_failed_start_ledger(args...) = Runtime._read_failed_start_ledger(args...)
const events = String[]
struct ManagerStopObserved <: Exception end
module S
import PipeWireAORTC.SystemdOwners: valid_invocation
import ..ManagerStopObserved
const queries = Ref(0)
function properties(args...; kwargs...)
    queries[] += 1
    queries[] == 1 || throw(ManagerStopObserved())
    return Dict(
        "LoadState" => "loaded",
        "FragmentPath" => "/retained/session.service",
        "InvocationID" => "0123456789abcdef0123456789abcdef",
        "MainPID" => "0",
        "ControlGroup" => "/test.slice/session.service",
    )
end
end
monotonic() = 0.0
remaining(args...) = 1.0
_owned_link(args...) = nothing
_exact_fragment(args...) = true
_unrun_instance(args...; kwargs...) = false
checked(args...; kwargs...) = push!(events, "stop")
end

@testset "failed-start preflight preserves unreadable-ledger emergency stop" begin
    R = PipeWireAORTC.SessionRuntime
    C = PipeWireAORTC.Common
    F = FailedStartPreflightTests
    source = read(
        joinpath(pkgdir(PipeWireAORTC), "src/deployment/session_runtime.jl"), String
    )
    position = first(findfirst("function _reconcile_failed_start!", source))
    expression, _ = Meta.parse(source, position)
    Core.eval(F, expression)
    invocation = "0123456789abcdef0123456789abcdef"
    unit = "pipewireao-session@test.service"
    mktempdir() do root
        runtime = mkpath(joinpath(root, invocation))
        path = joinpath(runtime, "launch.json")
        C.write_json(
            path,
            Dict(
                "version" => 1,
                "unit" => unit,
                "invocation" => invocation,
                "runtime" => runtime,
            ),
        )
        empty!(F.events)
        F.S.queries[] = 0
        @test_throws ArgumentError F._reconcile_failed_start!(
            root,
            unit,
            root,
            "/retained/session.service",
            true,
            ErrorException("start failed"),
        )
        @test isempty(F.events) && F.S.queries[] == 0
        for unreadable in (:missing, :malformed)
            unreadable === :missing ? rm(path) : write(path, "{")
            empty!(F.events)
            F.S.queries[] = 0
            @test_throws F.ManagerStopObserved F._reconcile_failed_start!(
                root,
                unit,
                root,
                "/retained/session.service",
                true,
                ErrorException("start failed"),
            )
            @test F.events == ["stop"]
            @test F.S.queries[] == 2
            # The later strict ledger read still rejects missing/malformed data.
            expected = try
                C.read_json(path)
            catch error
                error
            end
            @test_throws typeof(expected) R._failed_start_record(root, unit, invocation)
        end
    end
end

@testset "native session link admission agrees with cold exports" begin
    D = PipeWireAORTC.DeploymentConfiguration
    @test D.MAX_SESSION_LINKS == 64
    @test isempty(D.validate_session_links(Dict("links" => [])))
    link = Dict("output" => "source:out", "input" => "sink:in")
    for count in (36, 64)
        @test length(D.validate_session_links(Dict("links" => fill(link, count)))) == count
    end
    for links in (fill(Dict(), 65), "not a list")
        @test_throws D.DeploymentError D.validate_session_links(Dict("links" => links))
    end
    @test PipeWireAORTC.MediaSession.MAX_LINKS == D.MAX_SESSION_LINKS
end


@testset "Incompatible calibrated sensor link fails before launch" begin
    D = PipeWireAORTC.DeploymentConfiguration
    output = Dict("name" => "image", "direction" => "output", "schema" => "sensor/current")
    input = Dict("name" => "image", "direction" => "input", "schema" => "sensor/calibrated")
    links = [Dict("output" => "source:image", "input" => "controller:image")]
    session = Dict(
        "sources" => [Dict("node.name" => "source", "ports" => [output])],
        "graphs" => [Dict("node.name" => "controller", "ports" => [input])],
        "links" => links,
    )
    @test_throws D.DeploymentError D.validate_session_links(session)
    input["schema"] = output["schema"]
    declaration = only(D.validate_session_links(session))
    @test string(declaration.output) == links[1]["output"]
    @test string(declaration.input) == links[1]["input"]
    @test !declaration.passive
    @test D.port_address("node:algorithm:input") == D.PortAddress("node", "algorithm:input")
    @test string(D.port_address("node:algorithm:input")) == "node:algorithm:input"
    for address in ("node", ":input", "node:", "node:in\0put", 12)
        @test_throws D.DeploymentError D.port_address(address)
    end
    @test_throws D.DeploymentError D.link_declaration(merge(only(links), Dict("passive" => "false")))
end

@testset "Registered SDK uses its original artifact" begin
    launch = PipeWireAORTC.SessionLaunch
    sdk = String(PipeWireAO.LibPipeWire.PipeWireAO_jll.artifact_dir)
    paths = PipeWireAORTC.DeploymentConfiguration.installed_paths(sdk)
    spec = Dict("owners" => ["simulator"])
    mktempdir() do runtime
        launch.prepare_julia_overlay!((; prefix = sdk), paths, spec, runtime)
        @test isempty(readdir(runtime))

        custom = mkdir(joinpath(runtime, "site-sdk"))
        launch.prepare_julia_overlay!((; prefix = custom), paths, spec, runtime)
        @test islink(joinpath(runtime, "native-prefix", "lib"))
        @test isfile(joinpath(runtime, "julia-depot", "artifacts", "Overrides.toml"))
    end
end

@testset "Installed parameter service fragment identity" begin
    launch = PipeWireAORTC.SessionLaunch
    mktempdir() do directory
        package = mkdir(joinpath(directory, "first"))
        other_package = mkdir(joinpath(directory, "second"))
        alias = joinpath(directory, "alias")
        symlink(package, alias)
        template = launch.support_unit_name("parameters", "fixture", package)
        @test launch.support_unit_name("parameters", "fixture", alias) == template
        @test launch.support_unit_name("parameters", "fixture", other_package) != template

        fragment = joinpath(mkdir(joinpath(package, "systemd")), template)
        write(fragment, "[Service]\nType=exec\n")
        digest = PipeWireAORTC.Common.sha256_file(fragment)
        unit = replace(template, "@." => "@fixture.")
        instance = cp(fragment, joinpath(dirname(fragment), unit))
        linked_template = joinpath(directory, template)
        symlink(fragment, linked_template)
        @test launch.installed_fragment_matches(linked_template, fragment, digest, unit)
        @test launch.installed_fragment_matches(instance, fragment, digest, unit)
        @test !launch.installed_fragment_matches(instance, fragment, digest, nothing)

        foreign = cp(fragment, joinpath(mkdir(joinpath(other_package, "systemd")), unit))
        @test !launch.installed_fragment_matches(foreign, fragment, digest, unit)
        open(io -> write(io, "Restart=always\n"), instance, "a")
        @test !launch.installed_fragment_matches(instance, fragment, digest, unit)
    end
end

@testset "session priming guards follow graph owner declarations" begin
    entry = PipeWireAORTC.GraphStartup.ENTRY
    owner(arguments) = Dict(
        "role" => "controller",
        "argv" => ["julia", "-e", entry, "--", arguments...],
    )
    graph = Dict{String,Any}("node.name" => "science")
    session = Dict{String,Any}("graphs" => [graph])
    spec = Dict{String,Any}(
        "owners" => [owner(["--correction-property", "integrator:closed"])],
        "node-owners" => Dict("science" => "controller"),
    )
    @test SessionConfiguration.primed_session(spec, session) == session
    push!(only(spec["owners"])["argv"], "--prime-on-output=measurement")
    guarded = SessionConfiguration.primed_session(spec, session)
    @test only(guarded["graphs"])["primed-controls"] == ["integrator:closed"]
    @test !haskey(graph, "primed-controls")
    only(guarded["graphs"])["primed-controls"] = ["other:closed"]
    @test_throws SessionConfiguration.ConfigurationError SessionConfiguration.primed_session(
        spec, guarded
    )

    spec["owners"] = [owner([
        "--correction-property=a:closed", "--correction-property", "b:closed",
        "--prime-on-output=a:closed=measurement", "--prime-on-output", "b:closed=residual,valid",
    ])]
    @test only(SessionConfiguration.primed_session(spec, session)["graphs"])["primed-controls"] ==
        ["a:closed", "b:closed"]
    pop!(only(spec["owners"])["argv"])
    pop!(only(spec["owners"])["argv"])
    @test_throws ArgumentError SessionConfiguration.primed_session(spec, session)

    native = Dict("owners" => [Dict("role" => "controller", "argv" => ["native-controller"])])
    graph["primed-controls"] = ["native:closed"]
    @test SessionConfiguration.primed_session(native, session) == session
    graph["primed-controls"] = ["n$i:closed" for i in 1:17]
    @test SessionConfiguration.primed_session(native, session) == session
    D = PipeWireAORTC.DeploymentConfiguration
    for invalid in ("native:closed", ["unqualified"], ["a:closed", "a:closed"],
        ["a:closed:primed"], ["a:gain"], [1], ["a/invalid:closed"])
        graph["primed-controls"] = invalid
        @test_throws D.DeploymentError SessionConfiguration.primed_session(native, session)
    end
end

@testset "RTC publishes only declared graph topology" begin
    S = SessionConfiguration
    mktempdir() do package
        bindings = Dict("PACKAGE" => package, "PREFIX" => package, "RUNTIME" => package)
        owner = Dict("role" => "compute", "argv" => [
            PipeWireAORTC.GraphStartup.ENTRY, "--", "--graph", "@PACKAGE@/graph.json",
        ])
        spec = Dict("owners" => [owner])
        session = Dict("graphs" => [Dict("node.name" => name) for name in ("jfg", "native")])
        ownership = Dict("jfg" => "compute", "native" => "fgn")
        body = Dict(
            "nodes" => [
                Dict("name" => "in", "label" => "Gain", "config" => Dict(
                    "image_size" => [32, 64], "pixel_threshold" => 20,
                    "initial_flat" => [1, 2], "path" => "private",
                )),
                Dict("name" => "out", "label" => "Sink", "props" => Dict(
                    "gain" => -0.3, "closed" => false, "file" => "private", "array" => [1, 2],
                )),
            ],
            "links" => [Dict("output" => "in:y", "input" => "out:x")],
            "inputs" => ["in:x"],
            "outputs" => [Dict("name" => "result", "endpoint" => "out:y")],
        )
        document(name) = Dict("node.name" => name, "filter.graph" => body)
        write(joinpath(package, "graph.json"), S.JSON.json(document("jfg")))
        mkpath(joinpath(package, "fgn"))
        host = Dict("context.modules" => [
            Dict("name" => "libpipewire-module-ndarray-filter-chain", "args" => document("native")),
            Dict("name" => "libpipewire-module-ndarray-filter-chain", "args" => document("other")),
        ])
        write(joinpath(package, "fgn", "client-host.conf"), S.JSON.json(host))
        properties = S.graph_publication(spec, session, bindings, ownership)
        @test S.session_properties(spec, session, bindings, ownership) == properties
        json = properties[S.GRAPH_PROPERTY]
        @test properties[S.GRAPH_PROPERTY * ".sha256"] == bytes2hex(S.SHA.sha256(json))
        data = properties[S.PARAMETER_PROPERTY]
        metadata = S.JSON.parse(data)
        @test properties[S.PARAMETER_PROPERTY * ".sha256"] == bytes2hex(S.SHA.sha256(data))
        @test metadata["topology_sha256"] == properties[S.GRAPH_PROPERTY * ".sha256"]
        @test !occursin("private", data)
        for name in ("jfg", "native")
            stages = metadata["graphs"][name]
            @test stages["in"]["configuration"] ==
                Dict("image_size" => [32, 64], "pixel_threshold" => 20)
            @test stages["out"]["properties"] == Dict{String,Any}("gain" => -0.3, "closed" => false)
        end
        @test !occursin("private", json)
        publication = S.JSON.parse(json)
        @test publication["schema_version"] == 1
        @test [g["backend"] for g in publication["graphs"]] == ["Julia", "FGN"]
        @test publication["graphs"][1]["inputs"][1]["name"] == "x"
        @test publication["graphs"][2]["outputs"][1]["name"] == "result"
        @test isempty(S.graph_publication(spec, Dict(), bindings, ownership))
        argv = owner["argv"]
        append!(argv, ["--feedback", "x", "result"])
        updated = S.graph_publication(spec, session, bindings, ownership)
        published = S.JSON.parse(updated[S.GRAPH_PROPERTY])
        @test published["schema_version"] == 2
        julia_graph, native_graph = published["graphs"]
        @test native_graph == publication["graphs"][2]
        @test isempty(julia_graph["inputs"]) && isempty(julia_graph["outputs"])
        @test julia_graph["links"] == publication["graphs"][1]["links"]
        @test only(julia_graph["feedback"]) == Dict(
            "output" => "out:y", "input" => "in:x", "delay_frames" => 1,
        )
        @test updated[S.GRAPH_PROPERTY * ".sha256"] ==
            bytes2hex(S.SHA.sha256(updated[S.GRAPH_PROPERTY]))
        @test !occursin("private", updated[S.GRAPH_PROPERTY])
        for invalid in (["x"], ["x", "missing"], ["x", "result", "--feedback", "x", "result"])
            resize!(argv, 5)
            append!(argv, invalid)
            @test_throws ArgumentError S.graph_publication(spec, session, bindings, ownership)
        end
        resize!(argv, 4)
        body["links"][1]["input"] = "missing:port"
        @test_throws ArgumentError S.describe_graph(document("jfg"), "Julia")
        body["links"] = fill(Dict("output" => "in:y", "input" => "out:x"), 2500)
        write(joinpath(package, "graph.json"), S.JSON.json(document("jfg")))
        @test_throws ArgumentError S.graph_publication(spec, session, bindings, ownership)
        @test_logs (:warn, "RTC graph metadata unavailable") begin
            @test isempty(S.session_properties(spec, session, bindings, ownership))
        end
    end
end

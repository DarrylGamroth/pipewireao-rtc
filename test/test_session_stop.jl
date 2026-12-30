using Test, PipeWireAO, PipeWireAORTC, JSON
using PipeWireAORTC: SessionLaunch, SessionInstall

@testset "retired session helpers cannot perform effects" begin
    for command in ("prepare", "stop", "publish")
        @test_throws "unknown one-shot RTC command" PipeWireAORTC.SessionCLI.main([command])
    end
end

@testset "operator help and deployment arguments" begin
    main = PipeWireAORTC.SessionCLI.main
    @test redirect_stdout(() -> main(["--help"]), devnull) == 0
    @test_throws ArgumentError main(["deploy", "--instrument", "example"])
end

@testset "installed restart requires an explicit valid session" begin
    main = PipeWireAORTC.SessionCLI.main
    @test_throws ArgumentError main(["restart"])
    @test_throws ArgumentError main(["restart", "--session", "not-a-uuid"])
end

@testset "installed session launcher keeps the selected Julia project" begin
    launcher = SessionInstall.installed_launcher(
        "/sdk path/bin/julia"; environment = "/app path/env"
    )
    @test occursin("exec '/sdk path/bin/julia'", launcher)
    @test occursin("'--project=/app path/env'", launcher)
    @test occursin("--compiled-modules=strict", launcher)
    @test occursin(
        "using PipeWireAORTC; exit(PipeWireAORTC.SessionCLI.main(ARGS))", launcher
    )
    @test occursin("Base.exit_on_sigint(false)", launcher)
    @test_throws UndefKeywordError SessionInstall.installed_launcher("/sdk/bin/julia")
end

@testset "cooperative stop hooks are bound to one invocation" begin
    mktempdir() do root
        launcher = joinpath(root, "session-hook")
        write(launcher, SessionInstall.installed_launcher(
            "/bin/false"; environment = root,
        ))
        chmod(launcher, 0o700)
        invocation = "a"^32
        marker = joinpath(root, invocation * ".stopped")
        cleanup = `$launcher cleanup --invocation $invocation --runtime-root $root --source-role detector`
        direct = `$launcher retire-direct --unit pipewireao-session@fixture.service --runtime-root $root`
        success_env = ("INVOCATION_ID" => invocation, "SERVICE_RESULT" => "success",
            "EXIT_CODE" => "exited", "EXIT_STATUS" => "0")
        for hook in (cleanup, direct)
            @test !success(addenv(hook, success_env...))
        end
        touch(marker)
        project = joinpath(root, invocation * ".project")
        symlink(root, project)
        for hook in (cleanup, direct)
            @test success(addenv(hook, success_env...))
            @test islink(project)
            @test !success(addenv(addenv(hook, success_env...), "INVOCATION_ID" => "b"^32))
            @test !success(addenv(addenv(hook, success_env...), "EXIT_STATUS" => "1"))
            @test !success(addenv(addenv(hook, success_env...), "EXIT_CODE" => "killed"))
        end
        request = `$launcher request-stop --runtime-root $root`
        @test !success(addenv(request, "INVOCATION_ID" => "../foreign", "MAINPID" => "1"))
        @test success(addenv(request, "INVOCATION_ID" => invocation, "MAINPID" => ""))
        @test !isfile(joinpath(root, invocation * ".stop"))
    end
end

@testset "Site cooperative stop releases only its own project marker" begin
    mktempdir() do root
        id = "b"^32
        stopped = joinpath(root, id * ".stopped")
        marker = joinpath(root, id * ".project")
        launcher = joinpath(root, "launcher")
        write(launcher, SessionInstall.site_service_launcher("/bin/false", root))
        chmod(launcher, 0o700)
        cleanup = `$launcher cleanup --invocation $id --runtime-root $root --source-role detector`
        retire = `$launcher retire-direct --unit pipewireao-session@fixture.service --runtime-root $root`
        for hook in (cleanup, retire)
            command = addenv(
                hook, "INVOCATION_ID" => id, "SERVICE_RESULT" => "success",
                "EXIT_CODE" => "exited", "EXIT_STATUS" => "0",
            )
            symlink(root, marker)
            @test !success(command) && islink(marker)
            symlink(launcher, stopped)
            @test !success(command) && islink(marker)
            rm(stopped)
            touch(stopped)
            for change in ("EXIT_STATUS" => "1", "INVOCATION_ID" => "c"^32,
                           "SERVICE_RESULT" => "failed", "INVOCATION_ID" => "")
                @test !success(addenv(command, change)) && islink(marker)
            end
            @test success(command)
            @test !islink(marker)
            rm(stopped)
        end
    end
end

@testset "exact installed graceful stop hook" begin
    request = SessionLaunch.Request(
        "/sdk",
        "/prefix",
        "pipewireao-session@test.service",
        "/sdk/bin/pipewireao-rtc-session",
        "/run/user/1000/pipewireao-session-test",
    )
    hook = "{ path=/sdk/bin/pipewireao-rtc-session ; argv[]=/sdk/bin/pipewireao-rtc-session request-stop --runtime-root /run/user/1000/pipewireao-session-test ; ignore_errors=no ; start_time=[n/a] ; stop_time=[n/a] ; pid=0 ; code=(null) ; status=0 }"
    @test SessionLaunch.stop_hook_valid(hook, request)
    exec = PipeWireAORTC.SystemdOwners.ExecCommand
    argv = [request.launcher, "request-stop", "--runtime-root", request.runtime_root]
    cleanup = [request.launcher, "cleanup", "--invocation", "\${INVOCATION_ID}",
               "--runtime-root", request.runtime_root, "--source-role", "sensor"]
    cleanup_text = replace(hook, join(argv, " ") => join(cleanup, " "))
    for commands in (cleanup_text, [exec(request.launcher, cleanup, false)])
        @test SessionLaunch.cleanup_hook_valid(commands, request, "sensor")
        @test !SessionLaunch.cleanup_hook_valid(commands, request, "other")
        @test !SessionLaunch.stop_hook_valid(commands, request)
    end
    command = exec(request.launcher, argv, false)
    @test SessionLaunch.stop_hook_valid([command], request)
    for commands in (typeof(command)[], [command, command], [exec("/other", argv, false)],
        [exec(request.launcher, argv[1:end-1], false)], [exec(request.launcher, argv, true)])
        @test !SessionLaunch.stop_hook_valid(commands, request)
    end
    retire = [request.launcher, "retire-direct", "--unit", request.unit,
              "--runtime-root", request.runtime_root]
    @test SessionLaunch.direct_retirement_hook_valid([exec(request.launcher, retire, false)], request)
    @test !SessionLaunch.direct_retirement_hook_valid([exec(request.launcher, retire, true)], request)
    @test !SessionLaunch.direct_retirement_hook_valid([command], request)
    for changed in (
        replace(hook, "request-stop" => "stop --unit " * request.unit),
        replace(hook, "request-stop" => "control"),
        replace(hook, "ignore_errors=no" => "ignore_errors=yes"),
        replace(hook, "session-test ;" => "session-foreign ;"),
        hook * " " * hook,
        "",
        "/sdk/bin/pipewireao-rtc-session",
    )
        @test !SessionLaunch.stop_hook_valid(changed, request)
    end
    template = read(
        joinpath(dirname(@__DIR__), "assets/deployment/pipewireao-session@.service.in"),
        String,
    )
    @test "ExecStop=@LAUNCHER@ request-stop --runtime-root %t/pipewireao-session-%i" in
        split(template, '\n')
    @test first(findfirst("ExecStop=", template)) <
        first(findfirst("ExecStopPost=", template))
    @test "Type=notify" in split(template, '\n')
    @test "NotifyAccess=main" in split(template, '\n')
    @test !occursin("ExecStartPost=", template)
    @test "KillMode=control-group" in split(template, '\n')
    @test "KillSignal=SIGINT" in split(template, '\n')
    @test "TimeoutStopSec=300" in split(template, '\n')
end

@testset "installed admission binds native identity to the prepared invocation" begin
    Admission = PipeWireAORTC.SessionAdmission
    pid = Int(getpid())
    endpoint = (
        session_id = "a5555555-5555-4555-8555-555555555555",
        instance = Int64(29),
        remote = "/runtime/core",
        node_name = "pipewireao.rtc.session.fixture",
        owner_pid = UInt32(pid),
        global_id = UInt32(3),
        serial = UInt64(81),
    )
    request = SessionLaunch.Request(
        "/package", "/prefix", "pipewireao-session@fixture.service",
        "/package/bin/pipewireao-rtc-session", "/runtime",
    )
    record = Dict{String,Any}(
        "version" => SessionLaunch.LEDGER_VERSION, "name" => "fixture",
        "session_uuid" => endpoint.session_id, "session_control_instance" => endpoint.instance,
        "session_pid" => pid, "remote" => endpoint.remote,
    )
    context = Admission.InstalledAdmission(
        request, "a"^32, "/runtime/rtc/rtc.conf", record, (pid, UInt64(1), "/cgroup"),
        nothing, nothing,
    )
    @test Admission._endpoint_identity(context, endpoint) == (endpoint.global_id, endpoint.serial)
    for changed in (
        (; endpoint..., session_id = "b5555555-5555-4555-8555-555555555555"),
        (; endpoint..., instance = Int64(30)),
        (; endpoint..., remote = "/runtime/foreign"),
        (; endpoint..., node_name = "pipewireao.rtc.session.foreign"),
        (; endpoint..., owner_pid = UInt32(pid + 1)),
        (; endpoint..., global_id = UInt32(0)),
        (; endpoint..., global_id = typemax(UInt32)),
        (; endpoint..., serial = UInt64(0)),
    )
        @test_throws ArgumentError Admission._endpoint_identity(context, changed)
    end
    @test_throws "bound endpoint changed" Admission.publish_ready!(
        () -> throw(ArgumentError("bound endpoint changed")), context, endpoint;
        deadline = nothing, clock = nothing,
    )
    withenv(SessionLaunch.ADMISSION_UNIT_ENV => nothing, "INVOCATION_ID" => "a"^32) do
        @test Admission.installed_admission("/arbitrary/direct.conf") === nothing
    end
    withenv(SessionLaunch.ADMISSION_UNIT_ENV => request.unit, "INVOCATION_ID" => "stale") do
        @test_throws "invalid systemd invocation identity" Admission.installed_admission(context.config)
    end
    @test_throws ArgumentError PipeWireAORTC.SessionCLI.main(["publish"])
end

@testset "installed discovery preserves a conflicting incarnation" begin
    Admission = PipeWireAORTC.SessionAdmission
    Discovery = PipeWireAORTC.SessionDiscovery
    name = "fixture"
    id = "a5555555-5555-4555-8555-555555555555"
    pid = UInt32(getpid())
    remote = "/runtime/core"
    node = "pipewireao.rtc.session.fixture"
    ready = Discovery.SessionRecord(name, id, pid, Int64(29), remote, node)
    conflict = Discovery.SessionRecord(name, id, pid, Int64(30), remote, node)
    record = Dict{String,Any}(
        "version" => SessionLaunch.LEDGER_VERSION, "session_uuid" => id,
        "session_pid" => pid, "session_control_instance" => conflict.incarnation,
    )
    mktempdir() do runtime
        withenv("XDG_RUNTIME_DIR" => runtime) do
            path = Admission._verified_discovery!(record, ready)
            @test_throws "different session already owns discovery UUID" Admission._verified_discovery!(
                record, conflict
            )
            @test Discovery._read_record(path).incarnation == ready.incarnation
            @test Admission._verified_discovery!(record, ready) == path
            Admission.retire_record!(record, path)
            @test isfile(path)
            record["session_control_instance"] = ready.incarnation
            Admission.retire_record!(record, path)
            @test !ispath(path)
        end
    end
end

@testset "session unit rendering follows the pinned RTC cohort" begin
    mktempdir() do root
        package_id = Base.PkgId(PipeWireAORTC)
        project = mkdir(joinpath(root, "application"))
        write(joinpath(project, "Project.toml"), "[deps]\nPipeWireAORTC = \"$(package_id.uuid)\"\n")
        for (package, policy) in (
            ("exec", "Type=exec\nExecStartPost=@LAUNCHER@ publish\n"),
            ("notify", "Type=notify\nNotifyAccess=main\n"),
        )
            source = joinpath(root, package)
            write(joinpath(mkpath(joinpath(source, "src")), "PipeWireAORTC.jl"), "")
            assets = mkpath(joinpath(source, "assets", "deployment"))
            write(joinpath(assets, "pipewireao-session@.service.in"), policy)
            write(
                joinpath(project, "Manifest.toml"),
                """
                manifest_format = "2.0"

                [[deps.PipeWireAORTC]]
                path = "../$package"
                uuid = "$(package_id.uuid)"
                version = "0.7.30"
                """,
            )
            @test SessionInstall.resolved_unit_template(project) == policy
        end
    end
    installed = Dict(
        "Type" => "notify", "NotifyAccess" => "main", "KillMode" => "control-group",
        "Restart" => "no",
    )
    @test SessionLaunch.session_lifetime_valid(installed)
    @test !SessionLaunch.session_lifetime_valid(merge(installed, Dict("NotifyAccess" => "all")))
    historical = merge(installed, Dict("Type" => "exec", "NotifyAccess" => "none"))
    @test !SessionLaunch.session_lifetime_valid(historical)
    @test !SessionLaunch.session_lifetime_valid(merge(installed, Dict("KillMode" => "process")))
end

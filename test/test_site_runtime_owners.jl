using Test, PipeWireAORTC
import PipeWireAO

const Launch = PipeWireAORTC.SessionLaunch
const Install = PipeWireAORTC.SessionInstall
const Admission = PipeWireAORTC.SessionAdmission
const SystemdOwners = PipeWireAORTC.SystemdOwners

@testset "Managed owners use the RTC's captured site project" begin
    mktempdir() do root
        sealed = mkdir(joinpath(root, "application"))
        write(joinpath(sealed, "Project.toml"), "")
        site = mkdir(joinpath(root, "site"))
        selected = joinpath(site, "1"^64)
        julia = realpath(Base.julia_cmd().exec[1])
        activation = Dict("project" => selected, "site-runtime" => site)
        @test Launch.site_owner_project(activation) == selected
        @test Launch.site_owner_project(Dict("project" => sealed)) === nothing

        for entry in (["-e", "println(ARGS)", "--"], ["owner.jl"], ["-m", "Owner"], ["-mOwner"])
            payload = ["--project=$sealed", "--load", "\$KEEP_LITERAL"]
            flags = ["--startup-file=no", "--threads", "2,0"]
            argv = ["julia", flags..., "--project=$sealed", entry..., payload...]
            env = Dict("JULIA_LOAD_PATH" => "$root:@", "JULIA_BINDIR" => root)
            Launch.bind_owner_project!(argv, env, sealed, selected, julia, root)
            @test argv == [julia, flags..., "--project=$selected", entry..., payload...]
            @test env["JULIA_LOAD_PATH"] == "@:@stdlib"
            @test env["JULIA_BINDIR"] == dirname(julia)
        end
        for project in ("application", "application/Project.toml", joinpath(sealed, "Project.toml"))
            argv = [julia, "--startup-file=no", "--project=$project", "owner.jl"]
            env = Dict{String,String}()
            Launch.bind_owner_project!(argv, env, sealed, selected, julia, root)
            @test argv[3] == "--project=$selected"
        end
        for argv in (
            ["/bin/echo", "--project=$sealed"],
            [julia, "--project=$root", "owner.jl", "--project=$sealed"],
            [julia, "--project=$sealed", "--project=@.", "owner.jl"],
        )
            original = copy(argv)
            env = Dict("JULIA_LOAD_PATH" => "$root:@", "JULIA_BINDIR" => root)
            Launch.bind_owner_project!(argv, env, sealed, selected, julia, root)
            @test argv == original
            @test env["JULIA_LOAD_PATH"] == "$root:@"
            @test env["JULIA_BINDIR"] == root
        end
        for flags in (String[], ["--startup-file", "no"], ["--startup-file=no", "--startup-file=yes"],
            ["--startup-file=no", "--sysimage=custom.so"],
            ["--startup-file=no", "-L", "preload.jl"])
            argv = [julia, flags..., "--project=$sealed", "owner.jl"]
            @test_throws r"custom loader options" Launch.bind_owner_project!(
                argv, Dict{String,String}(), sealed, selected, julia, root,
            )
        end
    end
end

@testset "Graph qualification is bound to the release and installed inputs" begin
    site = PipeWireAORTC.SiteRuntime
    startup = PipeWireAORTC.GraphStartup
    admission = PipeWireAORTC.SessionAdmission
    common = PipeWireAORTC.Common
    mktempdir() do root
        site_root = mkdir(joinpath(root, "site"))
        package = mkdir(joinpath(root, "instrument"))
        systemd = mkdir(joinpath(package, "systemd"))
        provider = mkdir(joinpath(root, "graph-provider"))
        function candidate(name, version)
            project = mkdir(joinpath(root, name))
            write(joinpath(project, "Project.toml"), """
                [deps]
                PipeWireAORTC = "a3e2c7da-f73f-4284-8482-36ac422b34e6"
                """)
            write(joinpath(project, "Manifest.toml"), """
                manifest_format = "2.0"
                [[deps.PipeWireAORTC]]
                uuid = "a3e2c7da-f73f-4284-8482-36ac422b34e6"
                version = "$version"
                git-tree-sha1 = "0000000000000000000000000000000000000000"
                """)
            return project
        end
        first_candidate = candidate("first", "0.7.38")
        second_candidate = candidate("second", "0.7.39")
        julia = realpath(Base.julia_cmd().exec[1])
        prefix = realpath(String(PipeWireAO.LibPipeWire.PipeWireAO_jll.artifact_dir))
        local_asset = joinpath(package, "session.conf")
        calibration = joinpath(provider, "calibration.fits")
        observation = joinpath(root, "qualified")
        write(local_asset, "sealed session")
        write(calibration, "sealed calibration")
        owner = Dict("role" => "controller", "argv" => [julia, "-e", startup.ENTRY, "--",
            "--qualify-at-install"])
        workload = mkpath(joinpath(provider, startup.DIRECTORY, owner["role"], "ExportedGraphWarmup", "src"))
        warmup = joinpath(workload, "ExportedGraphWarmup.jl")
        write(warmup, """
            module ExportedGraphWarmup
            function qualify(args)
                args == ["--qualify-at-install"] || error("qualification flag missing")
                read($(repr(calibration)), String) == "sealed calibration" || error("wrong calibration")
                open($(repr(observation)), "a") do io
                    println(io, Base.active_project())
                end
            end
            end
            """)
        assets = joinpath(provider, "assets.json")
        common.write_json(assets, Dict("version" => 1, "files" =>
            Dict(path => Launch.graph_file_identity(path) for path in (calibration, warmup))))
        manifest = joinpath(provider, "graph-owners.json")
        common.write_json(manifest, Dict("version" => 1, "package" => provider,
            "assets" => assets, "asset-sha256" => common.sha256_file(assets),
            "owners" => Dict("controller" => Dict("argv" => [julia], "environment" => Dict()))))
        activation = Dict("version" => 1, "package" => package, "julia" => julia,
            "project" => first_candidate, "site-runtime" => site_root, "instrument-project" => false,
            "export-commit" => nothing, "profile" => Dict("owners" => [owner]),
            "qualification-owners" => ["controller"], "paths" => Launch.D.installed_paths(prefix),
            "files" => Dict(local_asset => Launch.graph_file_identity(local_asset)),
            "graph-manifest" => manifest, "graph-manifest-sha256" => common.sha256_file(manifest))
        activation_path = joinpath(systemd, Launch.ACTIVATION_FILE)
        common.write_json(activation_path, activation)
        digest = common.sha256_file(activation_path)
        write(joinpath(systemd, "pipewireao-session@.service"), "Environment=\"$(Launch.ACTIVATION_ENV)=$digest\"\n")
        @test Install.installed_activation_digest(package) == digest
        function selected_activation(project; load_path = "@:@stdlib", bindir = dirname(julia))
            original = Base.active_project()
            try
                Base.set_active_project(joinpath(project, "Project.toml"))
                return withenv(site.PROJECT_ENV => project,
                    "JULIA_LOAD_PATH" => load_path, "JULIA_BINDIR" => bindir) do
                    admission.activation_document(package, digest)
                end
            finally
                Base.set_active_project(original)
            end
        end
        qualify(project) = Install.qualify_graphs!(activation, digest, project; settings = Dict{String,String}())
        try
            first_release = site.select!(site_root, first_candidate; prepare = qualify)
            @test selected_activation(first_release)["project"] == first_release
            @test_throws r"JULIA_LOAD_PATH" selected_activation(
                first_release; load_path = "$first_candidate:@",
            )
            @test_throws r"installed Julia binary directory" selected_activation(
                first_release; bindir = root,
            )
            second_release = site.select!(site_root, second_candidate)
            @test_throws "lacks graph qualification" selected_activation(second_release)
            @test_throws "lacks graph qualification" startup.verify_site_qualification!(activation, "f"^64, first_release)
            @test startup.verify_site_qualification!(merge(activation, Dict("qualification-owners" => String[])),
                digest, second_release) === nothing
            @test site.select!(site_root, first_release) == first_release
            @test selected_activation(first_release)["project"] == first_release
            function promote(project)
                @test site.selected(site_root) == first_release
                qualify(project)
            end
            @test site.select!(site_root, second_release; prepare = promote) == second_release
            @test selected_activation(second_release)["project"] == second_release
            @test readlines(observation) == [joinpath(release, "Project.toml") for release in (first_release, second_release)]
            write(calibration, "changed calibration")
            @test_throws "persistent graph input changed" site.select!(site_root, first_release; prepare = qualify)
            @test site.selected(site_root) == second_release
            write(local_asset, "changed session")
            @test_throws "installed RTC input changed" selected_activation(second_release)
        finally
            for directory in readdir(site_root; join = true)
                isdir(directory) && chmod(directory, 0o700)
            end
        end
    end
end

@testset "Independent Julia graph owner uses the captured site release" begin
    mktempdir() do root
        application = mkdir(joinpath(root, "application"))
        site = mkdir(joinpath(root, "site"))
        selected = mkdir(joinpath(site, "1"^64))
        previous = mkdir(joinpath(site, "2"^64))
        julia = realpath(Base.julia_cmd().exec[1])
        selector = "--project=$selected"
        previous_selector = "--project=$previous"
        entry = PipeWireAORTC.GraphStartup.ENTRY
        spec = Dict{String,Any}(
            "role" => "graph",
            "bootstrap-protocol" => "pipewireao.rtc.owner-bootstrap/1",
            "environment" => Dict{String,String}(),
            "argv" => [julia, "--project=$previous", "-e", entry, "--"],
        )
        requires_project() = Admission.external_graph_uses_site_project(
            spec, application, application, julia,
        )
        @test requires_project()
        spec["argv"] = [julia, "--project=@PACKAGE@", "wrapper.jl"]
        @test requires_project()
        spec["argv"] = [julia, "wrapper.jl", "--project=@PACKAGE@", entry]
        @test !requires_project()
        spec["environment"]["JULIA_PROJECT"] = "@PACKAGE@"
        @test requires_project()
        spec["argv"] = ["/usr/bin/sleep", "--project=@PACKAGE@", "-e", entry]
        @test !requires_project()

        @test Admission.uses_captured_project([
            julia, "--startup-file=no", "--threads", "2,0", selector, "-e", "nothing", "--",
        ], selected)
        prefix = [julia, "--startup-file=no"]
        for argv in (
            [julia, selector],
            [julia, selector, "--", "--startup-file=no"],
            [prefix..., previous_selector, "graph.jl", selector],
            [prefix..., "-e", "nothing", "--", selector],
            [prefix..., selector, "-e", "nothing", previous_selector],
            [prefix..., "-qe", selector],
            [prefix..., "--load", selector],
            [prefix..., "--output-o", selector],
            [prefix..., "-qmOwner", selector],
            [prefix..., "--module=Owner", selector],
            [prefix..., selector, "--proje=$previous"],
            [prefix..., selector, "--project"],
        )
            @test !Admission.uses_captured_project(argv, selected)
        end
        for flags in (["--sysimage=custom.so"], ["-J", "custom.so"], ["-Lpreload.jl"],
            ["--load=preload.jl"], ["--startup-file=yes"])
            @test !Admission.uses_captured_project([
                prefix..., selector, flags..., "graph.jl",
            ], selected)
        end

        old_source = joinpath(previous, "LoaderProbe", "src", "LoaderProbe.jl")
        mkpath(dirname(old_source))
        write(old_source, "module LoaderProbe end")
        bindir = dirname(julia)
        alternate_bindir = mkpath(joinpath(root, "alternate-julia", "bin"))
        symlink(joinpath(dirname(bindir), "lib"), joinpath(dirname(alternate_bindir), "lib"))
        code = """
            source = if Base.find_package("LoaderProbe") === nothing
                ""
            else
                probe = Base.require(Main, :LoaderProbe)
                pathof(probe)
            end
            result = only(ARGS)
            write(result * ".tmp", source * "\\n" * Sys.BINDIR * "\\n")
            Base.Filesystem.rename(result * ".tmp", result)
            sleep(20)
            """
        for (name, load_path, child_bindir, expected) in (
            ("default", "@:@stdlib", nothing, ""),
            ("canonical", "@:@stdlib", bindir, ""),
            ("shadowed", "$previous:@", bindir, old_source),
            ("alternate", "@:@stdlib", alternate_bindir, ""),
        )
            loaded = joinpath(root, name)
            command = `$julia --startup-file=no --compiled-modules=existing $selector -e $code -- $loaded`
            child = addenv(command, "JULIA_LOAD_PATH" => load_path, "JULIA_BINDIR" => child_bindir)
            process = run(pipeline(child; stdout = devnull, stderr = devnull); wait = false)
            try
                @test timedwait(() -> isfile(loaded), 10) == :ok
                @test readlines(loaded) == [expected, something(child_bindir, bindir)]
                pid = getpid(process)
                group = SystemdOwners.proc_cgroup(pid)
                coordinator = SystemdOwners.Coordinator(
                    "pipewireao-session@fixture.service", "a"^32, group, julia,
                )
                service = SystemdOwners.Service(coordinator, "graph")
                service.main_pid = pid
                service.start_ticks = SystemdOwners.start_ticks(pid)
                service.cgroup = group
                SystemdOwners.running!(service)
                if name in ("default", "canonical")
                    @test Admission.verify_external_graph_project!(service, julia, selected) === nothing
                    @test_throws r"requires --project" Admission.verify_external_graph_project!(
                        service, julia, previous,
                    )
                    @test_throws r"installed Julia executable" Admission.verify_external_graph_project!(
                        service, "/usr/bin/sleep", selected,
                    )
                elseif name == "shadowed"
                    @test_throws r"requires JULIA_LOAD_PATH" Admission.verify_external_graph_project!(
                        service, julia, selected,
                    )
                else
                    @test_throws r"requires JULIA_BINDIR" Admission.verify_external_graph_project!(
                        service, julia, selected,
                    )
                end
            finally
                process_running(process) && kill(process, Base.SIGKILL)
                wait(process)
            end
        end
    end
end

@testset "Generated services bind the selected release without altering their payload" begin
    mktempdir() do root
        package = mkdir(joinpath(root, "application"))
        site_runtime = mkdir(joinpath(root, "site 100%"))
        selected = joinpath(site_runtime, "a"^64)
        replacement = joinpath(site_runtime, "b"^64)
        julia = realpath(Base.julia_cmd().exec[1])
        prefix = realpath(String(PipeWireAO.LibPipeWire.PipeWireAO_jll.artifact_dir))
        systemd = mkdir(joinpath(package, "systemd"))
        write(joinpath(package, "Project.toml"), """
            [deps]
            PipeWireAORTC = "a3e2c7da-f73f-4284-8482-36ac422b34e6"
            """)
        write(joinpath(package, "Manifest.toml"), """
            manifest_format = "2.0"
            [[deps.PipeWireAORTC]]
            uuid = "a3e2c7da-f73f-4284-8482-36ac422b34e6"
            version = "0.1.2"
            git-tree-sha1 = "0000000000000000000000000000000000000000"
            """)
        analysis_config = "analysis %\$literal.conf"
        for file in ("deployment.conf", "client.conf", "graph.conf", analysis_config)
            write(joinpath(package, file), "{}")
        end
        external = (; core = "fixture-core.service", source = "fixture-detector.service",
            socket = joinpath(root, "core.sock"))
        controller = Dict("role" => "controller", "bootstrap-node" => "controller-bootstrap",
            "bootstrap-protocol" => "pipewireao.rtc.owner-bootstrap/1", "environment" => Dict{String,String}(),
            "argv" => [julia, "--startup-file=no", "--threads=2,0", "--project=@PACKAGE@",
                "-e", PipeWireAORTC.GraphStartup.ENTRY, "--", "--graph", "@PACKAGE@/graph.conf",
                "--session-run-control", "--bootstrap-instance", "@BOOTSTRAP_INSTANCE_CONTROLLER@",
                "--name", raw"${PIPEWIREAORTC_SITE_PROJECT}"])
        placement = Dict{String,Any}("leader-cpu" => 2, "cpus" => [2, 3], "threads" => Any[])
        spec = Dict{String,Any}(
            "name" => "instrument", "source-owner" => "detector",
            "runtime" => Dict("kind" => "registered", "project" => "."),
            "owners" => [Dict("role" => "detector", "control-protocol" => "external-stream"), controller],
            "placement" => Dict(
                "controller" => placement, "session" => placement,
                "parameters" => merge(placement, Dict("cpus" => [7], "leader-cpu" => 7)),
            ),
            "artifacts" => Dict("client.conf" => nothing, "graph.conf" => nothing),
            "client" => Dict(role => "client.conf" for role in ("controller", "rtc", "analysis")),
            "environment" => Dict{String,String}(),
            "analysis" => [Dict("name" => "pupil", "cpus" => [2], "config" => analysis_config)],
        )
        loaded = Launch.install_persistent_graphs!(package, prefix, spec, external; site_runtime)
        graph = Launch.installed_graphs(package, prefix, spec, external; digest = loaded.digest)["owners"]["controller"]
        port = Dict("parameter" => true, "shape" => [2, 3], "element-type" => "F32_LE")
        session = Dict(
            "sources" => [Dict("node.name" => "parameter", "factory" => "pipewireao.runtime-parameter",
                "ports" => [merge(port, Dict("name" => "output_1", "direction" => "output"))])],
            "graphs" => [Dict("node.name" => "controller", "ports" =>
                [merge(port, Dict("name" => "reference", "direction" => "input"))])],
            "links" => [Dict("output" => "parameter:output_1", "input" => "controller:reference")],
        )
        parameters = Launch.install_direct_parameters!(package, prefix, package, spec, session, external, julia; site_runtime)
        @test occursin("CPUAffinity=7\n", read(parameters.service["fragment"], String))
        @test only(parameters.placement["threads"])["cpus"] == [7]
        @test spec["placement"]["session"] == placement
        analysis = Install.install_direct_analysis!(package, prefix, julia, package, spec, external; site_runtime)
        analysis_fragment = joinpath(systemd, replace(only(analysis.units), "@%i." => "@."))
        for path in (graph["fragment"], parameters.service["fragment"], analysis_fragment)
            unit = read(path, String)
            @test occursin("EnvironmentFile=", unit)
            @test occursin(raw"--project=${PIPEWIREAORTC_SITE_PROJECT}", unit)
            @test occursin("JULIA_BINDIR=$(dirname(julia))", unit)
        end
        @test occursin("site 100%%/current.env", read(graph["fragment"], String))
        @test occursin("site 100%%/current.env", read(parameters.service["fragment"], String))
        @test occursin("EnvironmentFile=%t/pipewireao-session-%i/site-runtime.env", read(analysis_fragment, String))
        @test occursin(raw"$${PIPEWIREAORTC_SITE_PROJECT}", read(graph["fragment"], String))
        @test occursin(raw"analysis %%$$literal.conf", read(analysis_fragment, String))
        @test !occursin("PartOf=", read(graph["fragment"], String))
        @test occursin("PartOf=pipewireao-session@%i.service", read(parameters.service["fragment"], String))
        @test occursin("PartOf=pipewireao-session@%i.service", read(analysis_fragment, String))
        for item in (graph, parameters.service)
            @test item["site-runtime"] == site_runtime
            @test item["environment"]["JULIA_LOAD_PATH"] == "@:@stdlib"
            @test item["environment"]["JULIA_BINDIR"] == dirname(julia)
            @test "--startup-file=no" in item["argv"]
            first_argv = Launch.installed_owner_arguments(item, selected)
            next_argv = Launch.installed_owner_arguments(item, replacement)
            index = findfirst(==(Launch.SITE_PROJECT_ARGUMENT), item["argv"])
            @test first_argv[index] == "--project=$selected"
            @test next_argv[index] == "--project=$replacement"
            @test first_argv[index+1:end] == next_argv[index+1:end] == item["argv"][index+1:end]
            @test_throws Launch.LaunchError Launch.installed_owner_arguments(item, nothing)
            @test_throws Launch.LaunchError Launch.installed_owner_arguments(item, joinpath(root, "c"^64))
        end
    end
end

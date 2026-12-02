using Test, PipeWireAORTC
import PipeWireAO

const Launch = PipeWireAORTC.SessionLaunch
const Install = PipeWireAORTC.SessionInstall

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
            payload = ["--project=$sealed", "\$KEEP_LITERAL"]
            argv = [julia, "--threads", "2,0", "--project=$sealed", entry..., payload...]
            Launch.bind_owner_project!(argv, sealed, selected, julia, root)
            @test argv == [julia, "--threads", "2,0", "--project=$selected", entry..., payload...]
        end
        for project in ("application", "application/Project.toml", joinpath(sealed, "Project.toml"))
            argv = [julia, "--project=$project", "owner.jl"]
            Launch.bind_owner_project!(argv, sealed, selected, julia, root)
            @test argv[2] == "--project=$selected"
        end
        for argv in (
            ["/bin/echo", "--project=$sealed"],
            [julia, "--project=$root", "owner.jl", "--project=$sealed"],
            [julia, "--project=$sealed", "--project=@.", "owner.jl"],
        )
            original = copy(argv)
            Launch.bind_owner_project!(argv, sealed, selected, julia, root)
            @test argv == original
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
            "owners" => [Dict("role" => "detector"), controller],
            "placement" => Dict("controller" => placement, "session" => placement),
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
        analysis = Install.install_direct_analysis!(package, prefix, julia, package, spec, external; site_runtime)
        analysis_fragment = joinpath(systemd, replace(only(analysis.units), "@%i." => "@."))
        for path in (graph["fragment"], parameters.service["fragment"], analysis_fragment)
            unit = read(path, String)
            @test occursin("EnvironmentFile=", unit)
            @test occursin(raw"--project=${PIPEWIREAORTC_SITE_PROJECT}", unit)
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

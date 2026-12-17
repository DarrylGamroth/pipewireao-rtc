# Standalone cold selector. Run runtime_install_registry.jl to register the
# checked-out Git tree in a disposable registry. This selector can also use an
# already registered RTC release. It never starts a core, owner, or service.
# Add --prepare-only for the offline export regression without registry setup.
using Test, TOML, PipeWireAORTC

const P = PipeWireAORTC
const D = P.DeploymentConfiguration
const E = P.ScienceExport

file_hashes(root) = Dict(
    relpath(joinpath(directory, name), root) =>
        P.Common.sha256_file(joinpath(directory, name)) for
    (directory, _, names) in walkdir(root) for name in names
)

function cold_application(project, code, arguments = String[]; installed_cache = false)
    command = E.rtc_command(
        Base.julia_cmd().exec[1], project; installed_cache, entrypoint = code,
    )
    result = P.Common.run_checked(
        [command; arguments];
        env = Dict("JULIA_LOAD_PATH" => "@:@stdlib", "JULIA_PKG_PRECOMPILE_AUTO" => "0"),
        timeout = 180,
    )
    result.returncode == 0 || error(result.stdout * result.stderr)
    return result
end

function registered_trees(path)
    packages = TOML.parsefile(path)["deps"]
    return Dict(
        record["uuid"] => (record["version"], record["git-tree-sha1"]) for
        records in values(packages) for record in records if haskey(record, "git-tree-sha1")
    )
end

function app_command(cli, action, arguments)
    coverage = get(ENV, "PIPEWIREAORTC_INSTALL_COVERAGE", nothing)
    coverage === nothing && return `$cli $action $arguments`
    package = ENV["PIPEWIREAORTC_INSTALL_REGISTERED_SOURCE"]
    report = joinpath(coverage, action * ".info")
    return `$cli --code-coverage=@$package --code-coverage=$report -- $action $arguments`
end

@testset "registered application cold install and software relocation" begin
    VERSION >= v"1.13" || error("this selector requires Julia >= 1.13")
    prefix = get(ENV, "PIPEWIREAO_PREFIX", nothing)
    prefix === nothing && error("set PIPEWIREAO_PREFIX to a compatible native SDK")
    D.installed_paths(prefix)
    mktempdir() do directory
        source = mkpath(joinpath(directory, "export"))
        project = Dict(
            "deps" => Dict("PipeWireAORTC" => string(Base.PkgId(P).uuid)),
            "compat" => Dict("PipeWireAORTC" => "=" * string(Base.pkgversion(P))),
        )
        open(joinpath(source, "Project.toml"), "w") do io
            TOML.print(io, project; sorted = true)
        end
        # This declared native acquisition source is never launched: the gate
        # covers dependency installation and relocation, not owner readiness.
        owner = Dict(
            "role" => "simulator",
            "instrument" => 42017,
            "control-protocol" => "pipewireao.rtc.calibration-lifecycle/1",
            "control-node" => "install-source",
            "environment" => Dict(),
            "argv" => [
                "julia",
                "--control-node",
                "install-source",
                "--control-instance",
                "@SOURCE_OWNER_INSTANCE@",
                "--profile",
                "42017",
                "--remote",
                "@RUNTIME@/@REMOTE@",
            ],
        )
        spec = Dict(
            "version" => 1,
            "name" => "cold-install",
            "session" => "session.conf",
            "core" => "shared-runtime/core.conf.in",
            "environment" => Dict(),
            "cpu-latency-us" => nothing,
            "client" => Dict(
                role => "shared-runtime/client-simulator.conf.in" for
                role in ("core", "rtc", "session", "simulator")
            ),
            "owners" => [owner],
            "source-owner" => "simulator",
            "node-owners" => Dict(),
            "session-runtime" => Dict(
                "argv" => [
                    "@PACKAGE@/rtc/bin/pipewireao-rtc",
                    "-c",
                    "@RUNTIME@/rtc/rtc.conf",
                ],
                "environment" => Dict(),
            ),
            "runtime" => Dict("kind" => "registered", "project" => "."),
        )
        spec["client"]["rtc"] = "shared-runtime/client-rtc.conf.in"
        spec["runtime-configurations"] = [
            Dict(
                "source" => "rtc/session.yaml",
                "path" => "session.conf",
                "format" => "spa-json",
            ),
        ]
        mkpath(joinpath(source, "rtc"))
        for (name, document) in (
            "instrument.yaml" => Dict(
                "schema_version" => 1,
                "id" => "install-sensor",
                "deformable_mirrors" => Dict(),
                "wavefront_sensors" => Dict(
                    "camera" => Dict(
                        "kind" => "scc",
                        "expected_schema" => "install/frame",
                        "detector" => Dict(
                            "name" => "camera",
                            "rows" => 2,
                            "columns" => 2,
                            "pixel_sampling_m" => [1e-6, 1e-6],
                        ),
                    ),
                ),
            ),
            "rtc/configuration.yaml" => Dict(
                "schema_version" => 1,
                "instrument" => "../instrument.yaml",
                "dimensions" => Dict(),
                "mirror_controls" => "rtc/mirror-controls.yaml",
                "publication" => "instrument.json",
                "calibration_identity" => "sha256:" * "0"^64,
            ),
            "rtc/mirror-controls.yaml" =>
                Dict("schema_version" => 1, "deformable_mirrors" => Dict()),
            "rtc/application.yaml" => spec,
            "rtc/session.yaml" =>
                Dict(section => [] for section in ("sources", "graphs", "sinks", "links")),
        )
            P.Common.write_yaml(joinpath(source, name), document)
        end
        E.write_spa_config(joinpath(source, "rtc/core.conf"), Dict("context.modules" => []))
        processes = Dict{String,Any}(
            role => Dict{String,Any}("cpus" => [2], "leader-cpu" => 2) for
            role in ("core", "rtc", "session", "simulator")
        )
        processes["core"]["data-loops"] = Dict(
            "rtc-data-loop" => [2], "telemetry-loop" => [2]
        )
        processes["rtc"]["data-loops"] = Dict("rtc-data-loop" => [2])
        profile = Dict("scheduling" => Dict("processes" => processes))
        write(joinpath(source, "README.md"), "# Export documentation\n")
        authored = source
        authored_before = file_hashes(authored)
        offline = joinpath(directory, "offline export")
        @test P.InstrumentExport.prepare(authored, offline; profile, prefix) == offline
        @test file_hashes(authored) == authored_before
        @test !ispath(joinpath(offline, "Manifest.toml"))
        @test TOML.parsefile(joinpath(offline, "Project.toml")) == project
        for name in
            ("rtc/configuration.yaml", "rtc/mirror-controls.yaml", "rtc/application.yaml")
            @test read(joinpath(offline, name)) == read(joinpath(authored, name))
        end
        @test isfile(joinpath(offline, "rtc/bin/pipewireao-rtc"))
        @test P.InstrumentDefinition.load(joinpath(offline, "instrument.json")).document["id"] ==
            "install-sensor"
        @testset "Rebuild from the selected calibration" begin
            seed = get(ENV, "PIPEWIREAORTC_INSTALL_MANIFEST", nothing)
            inputs = cp(authored, joinpath(directory, "calibration source"))
            build(path) = P.InstrumentExport.prepare(
                inputs, joinpath(directory, path); profile, prefix, manifest = seed
            )
            original = file_hashes(build("first build"))
            @test file_hashes(build("unchanged build")) == original
            if seed !== nothing
                @test original["Manifest.toml"] == P.Common.sha256_file(seed)
            end
            configuration = joinpath(inputs, "rtc/configuration.yaml")
            declared = P.Common.read_yaml(configuration)
            declared["calibration_identity"] = "sha256:" * "1"^64
            P.Common.write_yaml(configuration, declared)
            updated = build("updated calibration")
            published = P.InstrumentDefinition.load(joinpath(updated, "instrument.json"))
            @test published.document["calibration_identity"] == declared["calibration_identity"]
            @test file_hashes(updated)["instrument.json"] != original["instrument.json"]
        end

        # A site-supervised detector has no simulator binary or command endpoint.
        independent = joinpath(directory, "independent instrument")
        cp(authored, independent)
        declaration = deepcopy(spec)
        declaration["source-owner"] = "detector"
        declaration["owners"] = [Dict("role" => "detector", "control-protocol" => "external-stream")]
        declaration["client"]["detector"] = pop!(declaration["client"], "simulator")
        external_profile = deepcopy(profile)
        placements = external_profile["scheduling"]["processes"]
        placements["detector"] = pop!(placements, "simulator")
        P.Common.write_yaml(joinpath(independent, "rtc/application.yaml"), declaration)
        destination = joinpath(directory, "external export")
        @test P.InstrumentExport.prepare(independent, destination; profile = external_profile, prefix) == destination
        external_spec = D.decode(joinpath(destination, "deployment.conf"), prefix)
        @test external_spec["owners"] == declaration["owners"]
        @test !ispath(joinpath(destination, "optical-startup"))

        definitions = joinpath(directory, "instrument definitions")
        cp(independent, definitions)
        rm(joinpath(definitions, "Project.toml"))
        @test_throws "requires a site runtime manifest" P.InstrumentExport.prepare(
            definitions, joinpath(directory, "missing environment"); profile = external_profile, prefix)
        "--prepare-only" in ARGS && return nothing
        # Resolve separately so export never mutates the authored instrument or
        # a sealed application; no copied manifest or source override is used.
        environment = mkpath(joinpath(directory, "dependencies"))
        cp(joinpath(authored, "Project.toml"), joinpath(environment, "Project.toml"))
        cold_application(environment, "using Pkg; Pkg.resolve(); Pkg.instantiate()")
        manifest = TOML.parsefile(joinpath(environment, "Manifest.toml"))
        reference = get(ENV, "PIPEWIREAORTC_INSTALL_MANIFEST", nothing)
        if reference !== nothing
            @test registered_trees(joinpath(environment, "Manifest.toml")) ==
                registered_trees(reference)
        end
        @test !haskey(manifest, "workspace")
        @test !haskey(manifest["deps"], "Test")
        for entries in values(manifest["deps"]), entry in entries
            @test !haskey(entry, "path")
            @test !haskey(entry, "repo-url")
            @test !haskey(entry, "repo-rev")
        end
        # Install the public CLI through Pkg Apps in an isolated depot. Its own
        # environment and the instrument runtime have distinct project paths.
        app_depot = mkdir(joinpath(directory, "operator depot"))
        depots = join([app_depot; DEPOT_PATH], ':')
        add = "using Pkg; Pkg.Apps.add(name=\"PipeWireAORTC\", version=only(ARGS))"
        run(addenv(`$(Base.julia_cmd().exec[1]) --startup-file=no -e $add $(string(Base.pkgversion(P)))`,
            "JULIA_DEPOT_PATH" => depots, "JULIA_LOAD_PATH" => "@:@stdlib",
            "JULIA_PKG_PRECOMPILE_AUTO" => "0"))
        if reference !== nothing
            app_environment = joinpath(app_depot, "environments", "apps", "PipeWireAORTC")
            @test registered_trees(joinpath(app_environment, "Manifest.toml")) ==
                registered_trees(reference)
        end
        cli = joinpath(app_depot, "bin", "pipewireao-rtc-session")
        instrument_profile = joinpath(directory, "instrument profile.yaml")
        host = joinpath(directory, "site host.yaml")
        P.Common.write_yaml(instrument_profile, Dict())
        P.Common.write_yaml(host, external_profile)
        data_before = file_hashes(definitions)
        prepared = joinpath(directory, "prepared detector")
        run(app_command(
            cli, "export", `--instrument $definitions --profile $instrument_profile --host $host
                --environment $environment --destination $prepared --pipewire-prefix $prefix`
        ))
        @test file_hashes(definitions) == data_before
        for name in ("Project.toml", "Manifest.toml")
            @test read(joinpath(prepared, name)) == read(joinpath(environment, name))
        end
        @test D.profile(joinpath(prepared, "deployment.conf"), prefix)["owners"] ==
            declaration["owners"]
        installed_detector = joinpath(directory, "installed detector")
        run(app_command(
            cli, "deploy", `--instrument $definitions --profile $instrument_profile --host $host
                --environment $environment --destination $installed_detector --pipewire-prefix $prefix`
        ))
        installed_export = joinpath(directory, "installed from export")
        run(app_command(
            cli, "install", `--package $prepared --destination $installed_export --pipewire-prefix $prefix`
        ))
        @test D.profile(joinpath(installed_detector, "deployment.conf"), prefix) ==
            D.profile(joinpath(installed_export, "deployment.conf"), prefix)
        @test file_hashes(definitions) == data_before
        @test read(joinpath(installed_detector, "Manifest.toml")) == read(joinpath(prepared, "Manifest.toml"))
        @test isfile(joinpath(installed_detector, "systemd", "pipewireao-session@.service"))
        @test D.application_environment(external_spec, installed_detector) == installed_detector

        source = joinpath(directory, "registered export")
        @test P.InstrumentExport.prepare(
            authored,
            source;
            profile,
            prefix,
            manifest = joinpath(environment, "Manifest.toml"),
        ) == source
        @test file_hashes(authored) == authored_before
        @test TOML.parsefile(joinpath(source, "Project.toml")) == project
        inventory = D.profile(joinpath(source, "deployment.conf"), prefix)["artifacts"]
        @test all(
            !haskey(inventory, name) for name in
            ("Project.toml", "Manifest.toml", "README.md", "rtc/application.yaml")
        )
        @test all(
            haskey(inventory, name) for name in
            ("session.conf", "shared-runtime/core.conf.in", "instrument.json")
        )
        session = joinpath(source, "session.conf")
        open(session, "a") do io
            write(io, "\n# changed after export\n")
        end
        for name in ("Project.toml", "Manifest.toml", "README.md")
            open(joinpath(source, name), "a") do io
                write(io, "\n# additional comment\n")
            end
        end
        destination = joinpath(directory, "installed")
        options = (; package = source, destination, pipewire_prefix = prefix)
        dangling = joinpath(source, "unavailable")
        incomplete = joinpath(directory, "incomplete")
        symlink("missing", dangling)
        @test_throws Base.IOError P.SessionInstall.install((; options..., destination = incomplete))
        @test !ispath(incomplete) && !islink(incomplete)
        rm(dangling)

        before = file_hashes(source)
        manual = joinpath(source, "manual.md")
        symlink("README.md", manual)
        nested = joinpath(source, "nested-install")
        @test_throws "inside" P.SessionInstall.install((; options..., destination = nested))
        @test !ispath(nested)
        occupied = joinpath(directory, "occupied")
        symlink(source, occupied)
        @test_throws "install destination must be new" P.SessionInstall.install((
            ; options..., destination = occupied,
        ))
        @test islink(occupied) && realpath(occupied) == source
        independent_service_env = P.SessionLaunch.EXTERNAL_SERVICE_ENV
        withenv((key => nothing for key in independent_service_env)...) do
            @test_throws "persistent graph owners require independent core and source bindings" (
                P.SessionInstall.install((; options..., persistent_graph_owners = true))
            )
            @test !ispath(destination) && !islink(destination)
            @test P.SessionInstall.install(options) == destination
        end
        @test !islink(joinpath(destination, "manual.md"))
        @test read(joinpath(destination, "manual.md")) == read(joinpath(source, "README.md"))
        @test islink(manual)
        rm(manual)
        @test file_hashes(source) == before
        @test !ispath(joinpath(destination, "julia"))
        @test !ispath(joinpath(destination, "test"))
        @test D.profile(joinpath(destination, "deployment.conf"), prefix)["artifacts"] ==
            inventory
        @test all(isnothing, values(inventory))
        @test read(joinpath(destination, "session.conf")) == read(session)
        started = time_ns()
        launcher = P.Common.run_checked(
            [
                joinpath(destination, "bin/pipewireao-rtc-session"),
                "unknown-install-selector-command",
            ];
            env = Dict("JULIA_LOAD_PATH" => "@:@stdlib", "JULIA_DEBUG" => "loading"),
            timeout = 180,
        )
        @info "First installed operator CLI invocation" seconds = (time_ns() - started) / 1e9
        @test launcher.returncode != 0
        @test occursin("unknown one-shot RTC command", launcher.stderr)
        cache = joinpath(destination, E.RTC_CACHE_DIRECTORY, "compiled",
            "v$(VERSION.major).$(VERSION.minor)", "PipeWireAORTC")
        @test any(line -> occursin("Loading object cache file", line) && occursin(cache, line),
            eachsplit(launcher.stderr, '\n'))
        installed = file_hashes(destination)
        relocated = joinpath(directory, "relocated application")
        mv(destination, relocated)
        # Keep Pkg's Manifest usage records in the user depot. The relocated
        # application cache is only used to load the prepared package images.
        cold_application(relocated, "using Pkg; Pkg.instantiate()")
        code = """
        using PipeWireAORTC
        P = PipeWireAORTC
        # Pkg.dependencies() also records Manifest usage in the first depot.
        @assert popfirst!(DEPOT_PATH) == joinpath(ARGS[1], P.ScienceExport.RTC_CACHE_DIRECTORY)
        using Pkg
        @assert Base.active_project() == joinpath(ARGS[1], "Project.toml")
        @assert Base.pkgversion(P) == VersionNumber(ARGS[2])
        dependency = Pkg.dependencies()[Base.PkgId(P).uuid]
        @assert dependency.is_tracking_registry
        @assert pkgdir(P) == dependency.source
        @assert !startswith(pkgdir(P), ARGS[1] * "/")
        if length(ARGS) == 4
            @assert bytes2hex(Pkg.GitTools.tree_hash(pkgdir(P))) == ARGS[4]
        end
        @assert read(joinpath(pkgdir(P), "src/deployment/session_install.jl"), String) == read(ARGS[3], String)
        @assert P.DeploymentConfiguration.application_environment(
            P.Common.read_json(joinpath(ARGS[1], "deployment.conf")), ARGS[1]) == realpath(ARGS[1])
        """
        arguments = [
            relocated,
            string(Base.pkgversion(P)),
            joinpath(P.package_root(), "src/deployment/session_install.jl"),
        ]
        if reference !== nothing
            tree = only(TOML.parsefile(reference)["deps"]["PipeWireAORTC"])["git-tree-sha1"]
            push!(arguments, tree)
        end
        cold_application(relocated, code, arguments; installed_cache = true)
        @test file_hashes(relocated) == installed
        @test file_hashes(source) == before
        # Sealed launchers must match the pinned installer arguments and one
        # of the exact generated scripts, including the historical form.
        sealed_source = joinpath(directory, "export with sealed launcher")
        cp(source, sealed_source)
        sealed_launcher = joinpath(sealed_source, "bin", "pipewireao-rtc-session")
        mkpath(dirname(sealed_launcher))
        julia_executable = Base.julia_cmd().exec[1]
        for (name, legacy, minimal_prepare, historical_publish, split_cache) in (
            ("preserved launcher", true, false, false, false),
            ("sealed startup launcher", false, false, true, false),
            ("sealed external publisher launcher", false, true, true, false),
            ("sealed preparation launcher", false, true, false, false),
            ("sealed split-cache launcher", false, true, false, true),
        )
            sealed_destination = joinpath(directory, name)
            script = P.SessionInstall.installed_launcher(julia_executable;
                environment = sealed_destination, legacy, minimal_prepare, historical_publish,
                installed_cache = split_cache, historical_client = split_cache)
            write(sealed_launcher, script)
            P.InstrumentExport.seal!(sealed_source)
            @test P.SessionInstall.install((;
                package = sealed_source, destination = sealed_destination,
                pipewire_prefix = prefix, julia_executable
            )) == sealed_destination
            installed_launcher = joinpath(sealed_destination, "bin/pipewireao-rtc-session")
            @test read(installed_launcher, String) == script
            activation = P.Common.read_json(joinpath(
                sealed_destination, "systemd", P.SessionLaunch.ACTIVATION_FILE,
            ))
            hook = activation["launcher"]
            @test hook == joinpath(sealed_destination, "bin/pipewireao-rtc-session-hook")
            @test haskey(activation["files"], installed_launcher)
            @test activation["files"][hook] == P.SessionLaunch.graph_file_identity(hook)
            unit = read(joinpath(sealed_destination, "systemd/pipewireao-session@.service"), String)
            @test startswith(only(filter(startswith("ExecStop="), split(unit, '\n'))),
                "ExecStop=\"$hook\" request-stop --runtime-root")
            @test startswith(only(filter(startswith("ExecStopPost="), split(unit, '\n'))),
                "ExecStopPost=\"$hook\" cleanup --invocation \${INVOCATION_ID}")
        end
        sealed_destination = joinpath(directory, "tampered launcher")
        script = P.SessionInstall.installed_launcher(julia_executable; environment = sealed_destination)
        write(sealed_launcher, replace(script, "-O0" => "-O1"))
        P.InstrumentExport.seal!(sealed_source)
        @test_throws "sealed session launcher differs from the selected Julia executable" begin
            P.SessionInstall.install((;
                package = sealed_source, destination = sealed_destination,
                pipewire_prefix = prefix, julia_executable
            ))
        end
        # The software environment relocates; the generated systemd unit retains
        # installation-specific absolute paths and must be regenerated to use it.
        unit = read(joinpath(relocated, "systemd/pipewireao-session@.service"), String)
        @test occursin(destination, unit)
    end
end

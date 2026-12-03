using Test, TOML, PipeWireAORTC

const Site = PipeWireAORTC.SiteRuntime
const D = PipeWireAORTC.DeploymentConfiguration
const RTC_UUID = "a3e2c7da-f73f-4284-8482-36ac422b34e6"
const GRAPH_UUID = "8914fa96-dfe6-4d3c-aced-40e6da1f6420"
const OPTIONAL_UUID = "21141c5a-9bdb-4563-92ae-f87d6854732e"

function write_toml(path, data)
    open(path, "w") do io
        TOML.print(io, data)
    end
    return path
end

function site_environment(path, rtc_version; graph_direct = true)
    mkdir(path)
    direct = Dict("PipeWireAORTC" => RTC_UUID)
    graph_direct && (direct["FilterGraphAlgorithms"] = GRAPH_UUID)
    write_toml(joinpath(path, "Project.toml"), Dict(
        "deps" => direct, "compat" => Dict("julia" => "1.13"),
        "preferences" => Dict("PipeWireAORTC" => Dict("backend" => "cpu")),
    ))
    write_toml(joinpath(path, "Manifest.toml"), Dict(
        "manifest_format" => "2.0",
        "deps" => Dict(
            "PipeWireAORTC" => [Dict("uuid" => RTC_UUID, "version" => rtc_version,
                "git-tree-sha1" => "a"^40, "deps" => ["FilterGraphAlgorithms", "AMDGPU"])],
            "FilterGraphAlgorithms" => [Dict("uuid" => GRAPH_UUID, "version" => "0.12.5",
                "git-tree-sha1" => "b"^40)],
            "AMDGPU" => [Dict("uuid" => OPTIONAL_UUID, "version" => "2.11.1",
                "git-tree-sha1" => "c"^40)],
        ),
    ))
    return path
end

function with_site(f)
    mktempdir() do directory
        root = joinpath(directory, "site % [a]\\\"' \$value`")
        mkdir(root)
        try
            f(directory, root)
        finally
            for path in readdir(root; join = true)
                isdir(path) && !islink(path) && chmod(path, 0o700)
            end
        end
    end
end

@testset "site runtime isolates the service load path" begin
    install = PipeWireAORTC.SessionInstall
    julia = Base.julia_cmd().exec[1]
    @test install.site_loader_environment(julia)["JULIA_BINDIR"] == dirname(realpath(julia))
    settings = install.cache_environment(Dict("JULIA_BINDIR" => "/old/bin"), "/app", "/sdk", nothing; site_runtime = true)
    @test_throws "site runtime requires JULIA_BINDIR" install.prepare_site_runtime("/unused"; settings)
    for path in ("/older:@", "@RUNTIME@/older:@")
        settings = install.cache_environment(Dict("JULIA_LOAD_PATH" => path), "/app", "/sdk", nothing; site_runtime = true)
        @test_throws "site runtime requires JULIA_LOAD_PATH" install.prepare_site_runtime("/unused"; settings)
    end
end

@testset "site runtime selection" begin
    with_site() do directory, root
        @test_throws D.DeploymentError Site.selected(root)
        source = site_environment(joinpath(directory, "first"), "0.7.38")
        root_alias = joinpath(directory, "alias")
        symlink(root, root_alias)
        first_release = Site.select!(root_alias, source)
        @test dirname(first_release) == realpath(root)
        @test occursin(r"^[a-f0-9]{64}$", basename(first_release))
        @test Site.selected(root_alias) == first_release
        @test (stat(first_release).mode & 0o777) == 0o555
        @test Site.environment_line(root_alias) == "EnvironmentFile=" *
            dirname(root) * "/site %% \\[a]\\\\\"' \$value`/current.env"
        for name in ("Project.toml", "Manifest.toml")
            @test read(joinpath(first_release, name)) == read(joinpath(source, name))
            @test (stat(joinpath(first_release, name)).mode & 0o777) == 0o444
        end

        second = site_environment(joinpath(directory, "second"), "0.7.39")
        function refuse_release(candidate)
            @test Site.validate_project(root, candidate) == candidate
            @test Site.selected(root) == first_release
            error("preparation failed")
        end
        @test_throws r"preparation failed" Site.select!(
            root, second; prepare = refuse_release,
        )
        @test Site.selected(root) == first_release
        newer = Site.select!(root, second)
        @test newer != first_release
        @test Site.selected(root) == newer
        instrument = mkdir(joinpath(directory, "instrument"))
        requirements = write_toml(joinpath(instrument, "Project.toml"), Dict(
            "deps" => Dict("PipeWireAORTC" => RTC_UUID),
            "compat" => Dict("PipeWireAORTC" => "=0.7.38"),
        ))
        @test Site.validate_project(root, first_release, requirements) == first_release
        @test_throws r"compatibility bounds for PipeWireAORTC" Site.validate_project(
            root, newer, requirements,
        )
        inode = stat(first_release).inode
        @test Site.select!(root, first_release) == first_release
        @test stat(first_release).inode == inode
        @test Site.selected(root) == first_release

        for name in ("LocalPreferences.toml", "JuliaLocalPreferences.toml")
            write(joinpath(source, name), "[PipeWireAORTC]\nbackend = \"gpu\"\n")
            @test_throws r"cannot preserve" Site.select!(root, source)
            rm(joinpath(source, name))
        end
        @test Site.selected(root) == first_release

        invalid = site_environment(joinpath(directory, "invalid"), "0.7.40")
        manifest_path = joinpath(invalid, "Manifest.toml")
        manifest = TOML.parsefile(manifest_path)
        manifest["deps"]["PipeWireAORTC"][1]["path"] = "checkout"
        write_toml(manifest_path, manifest)
        entries = readdir(root)
        @test_throws r"resolve through registries" Site.select!(root, invalid)
        @test Site.selected(root) == first_release
        @test readdir(root) == entries

        current = joinpath(root, "current.env")
        record = read(current, String)
        write(current, record * "UNEXPECTED=value\n")
        @test_throws r"invalid site runtime selection" Site.selected(root)
        @test Site.validate_project(root, first_release) == first_release
        external = joinpath(directory, "selection.env")
        write(external, record)
        rm(current)
        symlink(external, current)
        @test_throws r"selection is unavailable" Site.selected(root)

        forged = joinpath(root, "0"^64)
        symlink(first_release, forged)
        @test_throws r"canonical read-only directory" Site.validate_project(root, forged)
        @test_throws r"directly beneath" Site.validate_project(root, source)
        project = joinpath(first_release, "Project.toml")
        chmod(project, 0o644)
        @test_throws r"regular read-only file" Site.validate_project(root, first_release)
        open(project, "a") do io
            write(io, "\n# changed\n")
        end
        chmod(project, 0o444)
        @test_throws r"release digest differs" Site.validate_project(root, first_release)
        @test_throws r"release digest differs" Site.select!(root, source)
    end
end

@testset "site runtime compatibility" begin
    with_site() do directory, root
        source = site_environment(joinpath(directory, "source"), "0.7.38")
        release = Site.select!(root, source)
        instrument = mkdir(joinpath(directory, "instrument"))
        project = joinpath(instrument, "Project.toml")
        metadata = Dict(
            "deps" => Dict(
                "PipeWireAORTC" => RTC_UUID, "FilterGraphAlgorithms" => GRAPH_UUID,
            ),
            "weakdeps" => Dict("AMDGPU" => OPTIONAL_UUID),
            "compat" => Dict(
                "julia" => "1.13", "PipeWireAORTC" => "=0.7.38", "AMDGPU" => "2.11",
            ),
            "preferences" => Dict("PipeWireAORTC" => Dict("backend" => "cpu")),
        )
        write_toml(project, metadata)
        @test Site.validate_project(root, release, project) == release
        transitive = site_environment(joinpath(directory, "transitive"), "0.7.38";
            graph_direct = false)
        transitive_release = Site.select!(root, transitive)
        @test_throws r"direct dependency on FilterGraphAlgorithms" Site.validate_project(
            root, transitive_release, project,
        )

        for (table, name, value, message) in (
            ("deps", "PipeWireAORTC", GRAPH_UUID, r"direct dependency on PipeWireAORTC"),
            ("compat", "julia", "1.12.0 - 1.12", r"Julia .* instrument compatibility bounds"),
            ("compat", "PipeWireAORTC", "=0.7.39", r"compatibility bounds for PipeWireAORTC"),
            ("compat", "AMDGPU", "=2.10.0", r"compatibility bounds for AMDGPU"),
            ("weakdeps", "AMDGPU", GRAPH_UUID, r"resolve direct dependency AMDGPU exactly once"),
            ("preferences", "PipeWireAORTC", Dict("backend" => "gpu"), r"instrument preferences"),
        )
            changed = deepcopy(metadata)
            changed[table][name] = value
            write_toml(project, changed)
            @test_throws message Site.validate_project(root, release, project)
        end
        metadata["weakdeps"]["CUDA"] = "052768ef-5323-5732-b1bb-66c8b64840ba"
        write_toml(project, metadata)
        @test Site.validate_project(root, release, project) == release
        write_toml(joinpath(instrument, "LocalPreferences.toml"),
            Dict("PipeWireAORTC" => Dict("backend" => "gpu")))
        @test_throws r"cannot preserve" Site.validate_project(root, release, project)
        site_project = joinpath(source, "Project.toml")
        invalid = TOML.parsefile(site_project)
        invalid["compat"]["julia"] = "1.12.0 - 1.12"
        write_toml(site_project, invalid)
        @test_throws r"Julia .* site runtime compatibility bounds" Site.select!(root, source)
        @test Site.selected(root) == transitive_release
    end
end

@testset "concurrent site runtime selection" begin
    with_site() do directory, root
        initial = site_environment(joinpath(directory, "initial"), "0.7.37")
        first = site_environment(joinpath(directory, "first"), "0.7.38")
        second = site_environment(joinpath(directory, "second"), "0.7.39")
        current = Site.select!(root, initial)
        preparing = Channel{String}(4)
        publish = Channel{Nothing}(4)
        function prepare(path)
            put!(preparing, path)
            take!(publish)
        end
        sources = (first, first, second, second)
        publishers = map(sources) do source
            Threads.@spawn Site.select!(root, source; prepare)
        end
        candidates = Set{String}()
        try
            for _ in sources
                timedwait(() -> isready(preparing), 10) == :ok ||
                    error("site runtime publisher did not reach preparation")
                push!(candidates, take!(preparing))
            end
            @test length(candidates) == 2
            @test Site.selected(root) == current
        finally
            foreach(_ -> put!(publish, nothing), sources)
        end
        releases = union(candidates, (current,))
        while any(!istaskdone, publishers)
            @test Site.selected(root) in releases
            yield()
        end
        @test Set(fetch.(publishers)) == candidates
        @test Site.selected(root) in candidates
        files = union(releases, (joinpath(root, "current.env"),))
        @test Set(readdir(root; join = true)) == files
    end
end

# Run from Julia 1.13.4 with --startup-file=no. See README.md for the command.
using SHA, TOML

const VALSPLIT_COMMIT = "feeee092dc6eec72876cd595bf52e76954389de4"
const ARMS = ("baseline", "prototype")
const MACHINE_SOURCE = joinpath("src", "media_session", "machine.jl")

checksum(path) = open(io -> bytes2hex(sha256(io)), path)

function prepare(root, checkouts, valsplit_repo)
    valsplit = mkdir(joinpath(root, "ValSplit"))
    run(pipeline(`git -C $valsplit_repo archive $VALSPLIT_COMMIT`, `tar -x -C $valsplit`))

    dependencies = mkdir(joinpath(root, "dependency-mirror"))
    seed = mkdir(joinpath(root, "dependency-seed"))
    source = first(DEPOT_PATH)
    version_dir = joinpath("compiled", "v$(VERSION.major).$(VERSION.minor)")
    packages = mkpath(joinpath(dependencies, version_dir))
    for name in ("packages", "artifacts", "registries", "scratchspaces")
        isdir(joinpath(source, name)) && symlink(joinpath(source, name), joinpath(dependencies, name))
    end
    for name in readdir(joinpath(source, version_dir))
        startswith(name, "PipeWireAORTC") && continue
        name in ("Hsm", "ValSplit") && continue
        isdir(joinpath(source, version_dir, name)) || continue
        symlink(joinpath(source, version_dir, name), joinpath(packages, name))
    end

    original_manifest = read(joinpath(first(checkouts), "Manifest.toml"), String)
    original_project = read(joinpath(first(checkouts), "Project.toml"), String)
    pattern = r"(\[\[deps.ValSplit\]\]\ndeps = [^\n]+\n)git-tree-sha1 = [^\n]+\nregistries = [^\n]+"
    @assert count(pattern, original_manifest) == 1
    manifest = replace(original_manifest, pattern => SubstitutionString("\\1path = " * repr(valsplit)))
    @assert TOML.parse(manifest)["deps"]["ValSplit"][1]["path"] == valsplit
    for (arm, checkout) in zip(ARMS, checkouts)
        @assert read(joinpath(checkout, "Manifest.toml"), String) == original_manifest
        @assert read(joinpath(checkout, "Project.toml"), String) == original_project
        project = mkdir(joinpath(root, arm))
        for name in readdir(checkout)
            startswith(name, ".") && continue
            name in ("Project.toml", "Manifest.toml", "LocalPreferences.toml") && continue
            symlink(joinpath(checkout, name), joinpath(project, name))
        end
        write(joinpath(project, "Project.toml"), original_project)
        write(joinpath(project, "Manifest.toml"), manifest)
    end

    preload = """
        using TOML
        for name in sort!(collect(keys(TOML.parsefile(Base.active_project())["deps"])))
            println(stderr, "Loading ", name)
            Base.require(Main, Symbol(name))
        end
        """
    command = `$(Base.julia_cmd()) --startup-file=no --project=$(joinpath(root, first(ARMS))) -e $preload`
    open(joinpath(root, "seed.log"), "w") do log
        command = addenv(command, "JULIA_DEPOT_PATH" => "$seed:$dependencies:", "JULIA_LOAD_PATH" => "@:@stdlib")
        run(pipeline(command; stdout = log, stderr = log))
    end
end

function measure(root, arm, repetition)
    label = "$arm-$repetition"
    depot = mkdir(joinpath(root, label))
    fallback = joinpath(root, "dependency-seed") * ":" * joinpath(root, "dependency-mirror")
    project = joinpath(root, arm)
    julia = `$(Base.julia_cmd()) --startup-file=no --project=$project`
    julia = addenv(julia, "JULIA_DEPOT_PATH" => "$depot:$fallback:", "JULIA_LOAD_PATH" => "@:@stdlib")

    println("Building ", label)
    run(pipeline(`$julia $(joinpath(@__DIR__, "build_image.jl"))`;
        stdout = joinpath(root, label * ".build.tsv"),
        stderr = joinpath(root, label * ".build.log"),
    ))

    println("Measuring fresh ", label)
    run(pipeline(`$julia --compiled-modules=existing --pkgimages=existing $(joinpath(@__DIR__, "measure_startup.jl"))`;
        stdout = joinpath(root, label * ".startup.tsv"),
        stderr = joinpath(root, label * ".startup.log"),
    ))
end

function record_provenance(root, checkouts, valsplit)
    paths = [joinpath(root, arm, MACHINE_SOURCE) for arm in ARMS]
    machine_hashes = checksum.(paths)
    lock_hashes = [checksum(joinpath(root, arm, "Manifest.toml")) for arm in ARMS]
    @assert all(==(first(lock_hashes)), lock_hashes)
    open(joinpath(root, "provenance.tsv"), "w") do io
        println(io, "valsplit_commit\t", VALSPLIT_COMMIT)
        tree = readchomp(`git -C $valsplit show -s --format=%T $VALSPLIT_COMMIT`)
        println(io, "valsplit_tree\t", tree)
        println(io, "original_manifest_sha256\t", checksum(joinpath(first(checkouts), "Manifest.toml")))
        println(io, "effective_manifest_sha256\t", first(lock_hashes))
        for (index, (arm, checkout)) in enumerate(zip(ARMS, checkouts))
            revision = readchomp(`git -C $checkout rev-parse HEAD`)
            println(io, arm, "_git_head\t", revision)
            println(io, arm, "_machine_sha256\t", machine_hashes[index])
        end
    end
    return paths, machine_hashes
end

function main(args)
    length(args) == 5 || error("Expected new output directory, baseline checkout, prototype checkout, ValSplit repo and pair count")
    VERSION == v"1.13.4" || error("Use Julia 1.13.4 for this experiment")
    root, baseline, prototype, valsplit = abspath.(args[1:4])
    mkdir(root)
    prepare(root, (baseline, prototype), valsplit)
    paths, machine_hashes = record_provenance(root, (baseline, prototype), valsplit)
    for repetition in 1:parse(Int, args[5])
        for arm in (isodd(repetition) ? ARMS : reverse(ARMS))
            @assert checksum.(paths) == machine_hashes "machine source changed during the experiment"
            measure(root, arm, repetition)
        end
    end
    @assert checksum.(paths) == machine_hashes "machine source changed during the experiment"
end

if abspath(PROGRAM_FILE) == @__FILE__
    main(ARGS)
end

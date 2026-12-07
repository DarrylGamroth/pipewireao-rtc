# Use a fresh writable depot with dependency caches available later in DEPOT_PATH.
const RTC = Base.identify_package("PipeWireAORTC")
@assert RTC !== nothing
@assert isempty(Base.find_all_in_cache_path(RTC))
@assert isempty(readdir(first(DEPOT_PATH)))

started = time_ns()
ji, image = Base.compilecache(RTC)
seconds = (time_ns() - started) / 1e9

@assert isfile(ji) && isfile(image)
@assert startswith(ji, first(DEPOT_PATH) * "/")
@assert startswith(image, first(DEPOT_PATH) * "/")
cache_root = joinpath(first(DEPOT_PATH), "compiled", "v$(VERSION.major).$(VERSION.minor)")
@assert readdir(cache_root) == ["PipeWireAORTC"] "dependency caches were rebuilt"
@assert length(Base.find_all_in_cache_path(RTC)) == 1

println("build_seconds\tji_bytes\timage_bytes\tji\timage")
println(join((seconds, filesize(ji), filesize(image), ji, image), '\t'))

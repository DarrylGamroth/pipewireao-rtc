# Opt-in Linux user-manager test. Only the command lines run, against ordinary files.
using Test

const unit = joinpath(
    @__DIR__,
    "..",
    "..",
    "assets",
    "deployment",
    "systemd",
    "pipewireaortc-isolation.service",
)
const definition = replace(read(unit, String), "\\\n" => " ")
const start = only(match(r"^ExecStart=/bin/sh -ec '(.+)'$"m, definition).captures)
const cleanup = only(match(r"^(ExecStopPost=.+)$"m, definition).captures)

function exercise_partition(mask, effective, initial; interrupt = false)
    mktempdir() do root
        slice = mkdir(joinpath(root, "rtc.slice"))
        state = joinpath(slice, "cpuset.cpus.partition")
        observed = joinpath(slice, "observed")
        write(joinpath(root, "cpuset.cpus.isolated"), "")
        write(joinpath(slice, "cpuset.cpus"), mask)
        write(joinpath(slice, "cpuset.cpus.effective"), effective)
        write(state, initial)
        result = interrupt ? 1 : 0
        post = "ExecStartPost=/bin/sh -ec 'cat cpuset.cpus.partition > observed; exit $result'"
        runtime = "rtc-isolation-test-$(getpid())-$(basename(root))"
        command = `systemd-run --user --quiet --collect --wait --pipe
            --property=Type=oneshot --property=RuntimeDirectory=$runtime
            --working-directory=$slice --property=$cleanup --property=$post
            /bin/sh -ec $start`
        ok = success(pipeline(command; stderr = devnull))
        claimed = isfile(observed) ? strip(read(observed, String)) : nothing
        return ok, claimed, strip(read(state, String))
    end
end

@testset "systemd releases only the RTC's own CPU reservation" begin
    @test exercise_partition("6-9", "6-9", "member") == (true, "isolated", "member")
    @test exercise_partition("6-9", "6-9", "member"; interrupt = true) ==
        (false, "isolated", "member")
    @test exercise_partition("6-9", "6-9", "isolated") == (false, nothing, "isolated")
    for (mask, effective) in
        (("", "0-15"), ("0-7", "0-7"), ("1,6-7", "1,6-7"), ("6-9", "6-7"))
        @test exercise_partition(mask, effective, "member") == (false, nothing, "member")
    end
end

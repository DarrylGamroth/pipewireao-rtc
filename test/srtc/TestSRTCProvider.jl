module TestSRTCProvider

using PipeWireAORTC: ParameterSource

function build_srtc_worker(contract, settings, check)
    contract.format.shape == (2,) || error("wrong output contract")
    contract.schema == "test/reference-f32/1" || error("wrong schema")
    check()
    function solve(recipe, check)
        check()
        recipe in ("abort", "partial", "nonfinite", "new", "expire", "unlink") || error("unknown recipe")
        return recipe
    end
    function write!(storage, format, recipe, check)
        storage[1] = -4.5f0
        check()
        recipe == "abort" && return false
        recipe == "partial" && error("interrupted fill")
        if recipe in ("expire", "unlink")
            # Gate the last part of a bounded fill after its last check.
            path = settings["receipt"] * "." * recipe
            touch(path)
            timedwait(() -> isfile(path * ".release"), 5) == :ok || error("fill timed out")
        end
        storage[2] = recipe == "nonfinite" ? NaN32 : 8.25f0
        return true
    end
    return ParameterSource.SRTCWorker(solve, write!;
        shutdown = () -> open(io -> println(io, "released"), settings["receipt"], "a"))
end

end

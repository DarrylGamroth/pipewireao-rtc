# Exercise the generated ExecStop and ExecStopPost with a disposable user unit.
using Test, PipeWireAORTC, UUIDs

const Install = PipeWireAORTC.SessionInstall
const Owners = PipeWireAORTC.SystemdOwners

function wait_for_stop(root)
    invocation = Owners.valid_invocation(ENV["INVOCATION_ID"])
    request = joinpath(root, invocation * ".stop")
    write(joinpath(root, "invocation"), invocation)
    Owners.notify_ready!()
    timedwait(() -> isfile(request), 30) === :ok || error("missing stop request")
    touch(joinpath(root, invocation * ".stopped"))
end

function check_stop(root)
    unit = "rtc-stop-$(uuid4()).service"
    # A missing acknowledgement makes the generated cleanup hook run /bin/false.
    hook = Install.write_launcher(
        joinpath(root, "session"), Install.installed_launcher("/bin/false"; environment = root)
    )
    project = dirname(Base.active_project())
    command = Base.julia_cmd()
    options = [
        "--user", "--quiet", "--unit=$unit", "--property=Type=notify",
        "--property=NotifyAccess=main", "--property=TimeoutStartSec=180s",
        "--property=TimeoutStopSec=15s", "--setenv=JULIA_DEPOT_PATH=$(join(DEPOT_PATH, ':'))",
        "--property=ExecStop=$hook request-stop --runtime-root $root",
        "--property=ExecStopPost=$hook retire-direct --unit %n --runtime-root $root",
    ]
    try
        run(`systemd-run $options $command --startup-file=no --project=$project $(@__FILE__) $root`)
        invocation = read(joinpath(root, "invocation"), String)
        @test Owners.properties(unit)["InvocationID"] == invocation
        @test !isfile(joinpath(root, invocation * ".stop"))
        run(`systemctl --user stop $unit`)
        @test isfile(joinpath(root, invocation * ".stop"))
        @test isfile(joinpath(root, invocation * ".stopped"))
        @test Owners.quiescent_unit(unit)
    finally
        run(pipeline(ignorestatus(`systemctl --user stop $unit`); stderr = devnull))
    end
end

if isempty(ARGS)
    @testset "Cooperative systemd stop waits for this invocation" begin
        mktempdir(check_stop)
    end
else
    wait_for_stop(only(ARGS))
end

const RTC = PipeWireAORTC.MediaSession
const Launch = PipeWireAORTC.SessionLaunch
const Admission = PipeWireAORTC.SessionAdmission
const ENDPOINT_NAMES = Set(("pipewireao.rtc.session.identity-test", "pipewireao.rtc.controller.identity-test"))

function attachment_fixture(socket, directory, pid, prefix; unit = nothing)
    source = Dict("role" => "simulator", "pid" => getpid(), "control-protocol" => "external-stream")
    configuration = Dict(
        "context.properties" => Dict("remote.name" => socket, "support.dbus" => false),
        "context.modules" => [
            Dict("name" => "libpipewire-module-protocol-native"),
            Dict("name" => "libpipewire-module-client-node"),
        ],
        "pipewireao.session" => Dict{String,Any}(
            "instance" => "101",
            "controller.instance" => "102",
            "admission.controller-instance" => "103",
            "node.name" => "pipewireao.rtc.session.identity-test",
            "controller.node.name" => "pipewireao.rtc.controller.identity-test",
            "session.uuid" => "e10d4214-9c5f-4a61-b584-69b65b2193f6",
            "startup.timeout-ms" => 300000,
            "properties" => Dict{String,String}(),
            "core.owner" => Dict("pid" => pid, "nodes" => String[]),
            "owners" => [source],
            "source" => source,
            "node.pids" => Dict("simulator" => getpid()),
            "session" => Dict{String,Any}(
                "sources" => [Dict("node.name" => "simulator", "ownership" => "external",
                    "ports" => [Dict("name" => "output", "direction" => "output")])],
                "links" => [Dict("output" => "simulator:output", "input" => "graph:input")],
            ),
        ),
    )
    path = joinpath(directory, "identity-rtc.conf")
    request = Launch.Request(
        directory, prefix, something(unit, "rtc-identity-test.service"), path, directory
    )
    invocation = repeat("1", 32)
    record = Dict{String,Any}("version" => Launch.LEDGER_VERSION, "direct_attach" => true,
        "owners" => Dict("core" => Dict{String,Any}("pid" => pid)))
    if unit !== nothing
        record["owners"]["core"]["external"] = true
        spec = configuration["pipewireao.session"]["session"]
        spec["graphs"] = [Dict("node.name" => "graph")]
        spec["execution-groups"] = [Dict("name" => "processing", "nodes" => ["graph"])]
        spec["links"] = [Dict(
            "output" => "simulator:output", "input" => "graph:input", "passive" => true
        )]
    end
    PipeWireAORTC.ScienceExport.write_spa_config(path, configuration)
    deployment = Admission.InstalledAdmission(request, invocation, path, record,
        (Int(getpid()), UInt64(1), "/fixture"), nothing, nothing)
    return path, (; config = configuration, deployment)
end

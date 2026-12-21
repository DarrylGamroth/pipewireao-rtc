# Native Quit endpoint for the systemd unit reference test.
using PipeWireAO, PipeWireAORTC
const Client = PipeWireAORTC.ControlClient
const Endpoint = PipeWireAORTC.ControlEndpoint
const Profile = PipeWireAORTC.SessionProfile
const Codec = PipeWireAORTC.SessionCodec
const Envelope = PipeWireAORTC.ControlCodec
const S = PipeWireAORTC.SystemdOwners
const C = PipeWireAORTC.Common
Client.decode_request(::Profile.Profile, header, payload::SPA.Struct) =
    Codec.Runner.decode_request(header, payload)
Client.encode_rejection(::Profile.Profile, header, lifecycle) = Envelope.encode_rejection(
    header, SPA.Struct(Pod(""), Pod("request rejected"), Pod(SPA.Id(UInt32(lifecycle))))
)
Client.encode_failure(::Profile.Profile, header, lifecycle) = Envelope.encode_completion(
    header, SPA.Struct(Pod(""), Pod("request failed"), Pod(SPA.Id(UInt32(lifecycle))))
)

function main(root, remote, unit)
    invocation = ENV["INVOCATION_ID"]
    runtime = joinpath(root, invocation)
    mkpath(runtime)
    uuid = "a5555555-5555-4555-8555-555555555555"
    event(name) = touch(joinpath(root, name))
    loop = ThreadLoop("test-systemd-stop")
    context = core = endpoint = nothing
    try
        with_thread_loop_lock(loop) do _
            context = Context(loop)
            core = CoreConnection(context; properties = Dict("remote.name" => remote))
            endpoint = Endpoint.Endpoint(
                Profile.Profile(),
                Codec.RunnerCommand,
                loop,
                core,
                "pipewireao.rtc.session.stop-test",
                Int64(42),
                Codec.Runner.Running;
                properties_extra = Dict("pipewireao.rtc.session.session-uuid" => uuid),
            )
        end
        start!(loop)
        C.write_json(
            joinpath(runtime, "launch.json"),
            Dict(
                "version" => 2,
                "unit" => unit,
                "invocation" => invocation,
                "runtime" => runtime,
                "session_pid" => getpid(),
                "session_start_ticks" => S.start_ticks(getpid()),
                "session_control_instance" => 42,
                "session_uuid" => uuid,
                "remote" => remote,
                "name" => "stop-test",
            );
            atomic = true,
        )
        haskey(ENV, "NOTIFY_SOCKET") && S.notify_ready!()
        event("ready")
        while true
            Endpoint.poll!(endpoint)
            ticket = Endpoint.take!(endpoint)
            if ticket !== nothing
                header = Envelope.ReplyHeader(
                    ticket.header.controller,
                    endpoint.instance,
                    ticket.header.token,
                    ticket.header.operation,
                    Int32(0),
                )
                if ticket.header.operation == 1
                    Endpoint.retain_controller!(endpoint, ticket)
                    Endpoint.complete!(
                        endpoint,
                        ticket,
                        Envelope.encode_completion(
                            header,
                            SPA.Struct(
                                Pod(SPA.Id(UInt32(1))),
                                Pod(SPA.Id(UInt32(1))),
                                Pod(SPA.Struct(Pod(true))),
                            ),
                        );
                        terminal = true,
                    )
                    Endpoint.wait_terminal_release!(endpoint, ticket)
                    event("terminal-consumed")
                    break
                else
                    error("unexpected test command")
                end
            end
            sleep(0.002)
        end
    finally
        endpoint === nothing || close(endpoint)
        with_thread_loop_lock(loop) do _
            core === nothing || close(core)
            context === nothing || close(context)
        end
        close(loop)
    end
end
main(ARGS...)

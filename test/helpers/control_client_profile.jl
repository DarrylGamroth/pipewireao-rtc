const Client = PipeWireAORTC.ControlClient
const Envelope = PipeWireAORTC.ControlCodec
const SPA = PipeWireAO.SPA

@enum TestState::UInt32 Preparing = 17 Prepared = 18
struct TestProfile <: Client.AbstractProfile end
struct CalibrationProfile <: Client.AbstractProfile end
struct TestReply
    header::Envelope.ReplyHeader
    payload::SPA.Struct
end

struct TestCommand end

Client.profile_name(::TestProfile) = "org.test.owner/1"
Client.profile_name(::CalibrationProfile) = "org.test.calibration/1"
Client.capability_names(::Union{TestProfile,CalibrationProfile}) = (
    "org.test.owner.version",
    "org.test.owner.instance",
    "org.test.owner.owner-pid",
    "org.test.owner.lifecycle",
    "org.test.owner.last-token",
    "org.test.owner.controllers",
)
Client.lifecycle_type(::Union{TestProfile,CalibrationProfile}) = TestState
Client.completion_type(::Union{TestProfile,CalibrationProfile}) = TestReply
Client.rejection_type(::Union{TestProfile,CalibrationProfile}) = TestReply
Client.reply_endpoint(::CalibrationProfile) = :calibration
function Client.decode_completion(profile::Union{TestProfile,CalibrationProfile}, pod)
    header, payload = Envelope.decode_completion(
        pod; endpoint = Client.reply_endpoint(profile)
    )
    return TestReply(header, payload)
end
function Client.decode_rejection(profile::Union{TestProfile,CalibrationProfile}, pod)
    header, payload = Envelope.decode_rejection(
        pod; endpoint = Client.reply_endpoint(profile)
    )
    return TestReply(header, payload)
end
Client.operation_id(::TestProfile, ::TestCommand) = UInt32(71)
Client.encode_request(::TestProfile, header, ::TestCommand) =
    Envelope.encode_request(header, SPA.Struct())

const IDENTITY = Envelope.ControllerIdentity(UInt32(42), typemax(UInt64), Int64(9))

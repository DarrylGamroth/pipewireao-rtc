# Cold owner control envelope, version 1

Selected by RTC-ARCH-024 / RTC-DEV-030. This is the common fixed header for
new cold lifecycle and calibration endpoints; it does not replace the prepared
scientific source codecs. Owner-specific payloads and effect boundaries remain
separate exact schemas. The header alone confers no command authority.

## Session profile

MediaSession advertises `pipewireao.rtc.session/1`. The
[session codec](../src/control/session_codec.jl) handles private Warmup and
Admit requests (15 and 16). It delegates the original commands (1–14),
NDArray parameter updates (17), [slow port publications](#slow-calibration-worker)
(18) and [slow property updates](#scalar-srtc-properties) (19) to the
[shared codec](../src/control/runner_codec.jl).
Use [session discovery](SESSION_DISCOVERY.md) to select the owner and verify
its live identity before issuing [commands](../README.md#native-session-control).

## Slow calibration worker

For a slow real-time controller (SRTC), add an optional `srtc` object to one
`pipewireao.runtime-parameter` source in the session. Supply a Julia package
name as `provider` and a provider-specific `settings` mapping. Install the
provider in the application environment. Both launch paths use the same
[parameter configuration writer](../src/deployment/session_launch.jl).
Keep the existing declared output, format, schema, Link and graph inlet.
A worker owns that inlet exclusively. File preload, file updates and inline
arrays are rejected there.

During preparation the parameter process calls
`build_srtc_worker(contract, settings, check)` once per declared worker.
The contract carries `node_name`, `graph`, `inlet`, `format` and `schema`.
Validate the scientific basis, calibration identity and physical layout
before returning a [ParameterSource.SRTCWorker](../src/control/srtc_worker.jl).
Load and warm expensive dependencies during preparation. The provider owns
its workspace and partial construction cleanup. The service calls
`shutdown()` once per returned worker on exit, including startup failure.

Send `srtc GRAPH INLET RECIPE PREVIOUS` through the session. The payload
contains three Strings and a Long. The recipe is a nonempty identifier
of up to 128 UTF-8 bytes. The previous submission sequence starts at zero
for each inlet in each service instance. MediaSession applies the usual
reservation, admission, correction and deadline checks. It appends the
original controller identity during forwarding. Only the controller that
connected the parameter owner can request computation. The whole forwarded
request fits the 16 KiB limit. One request runs at a time.

1. Solve outside the PipeWire lock before borrowing storage. Check the
   deadline and cancellation between bounded operations.
2. Fill the entire borrowed Float32 array in physical order. Row-major
   dimensions appear reversed in Julia. Never retain the array. Return
   `true` to submit. The service verifies finiteness and rechecks authority,
   sequence, pool and deadline before queueing. Failed fills leave the
   sequence unchanged. The live admission budget covers two native buffers
   per worker and three payloads per conventional source including staging.
   Budget solver workspace and graph plans separately.
3. A successful session reply has outcome `Submitted` and details
   `(graph, inlet, sequence, false)`. The sequence advances by one.
   Confirm adoption separately against the graph's active generation.
   Keep rollback storage with the graph. A resident switch can advance the
   graph generation without advancing the service sequence. Reconcile
   unknown outcomes before another request. Discard stale receipts after
   owner replacement.

The session effect deadline remains bounded by five seconds and the
request budget. A slow computation occupies the parameter service for its
duration. Providers needing longer solves should prepare work before
requesting publication. See the [private-core checks](validation/srtc-worker-20261226.md).

## Scalar SRTC properties

Use a scalar recipe when the graph already exposes a writable Float32 or
Float64 property. Declare the graph, qualified property, exact Julia type,
inclusive range and provider in the session. For a loop gain, the application
should supply the polarity from its verified calibration. For example, the
following binding describes a reconstructor that estimates residual error.

```yaml
srtc-properties:
  - graph: science
    property: correction:gain
    type: Float32
    polarity: -1
    minimum: 0.01
    maximum: 0.5
    srtc:
      provider: GainPolicy
      settings: {}
```

When `polarity` is present, use the integer −1 for residual estimates or +1
for estimates already expressed as cancelling commands. Bounds and worker
results are nonnegative magnitudes. A proposal of 0.1 in this example
becomes −0.1 in the graph. A zero minimum permits zero input gain. The
worker does not apply a sign. MediaSession rejects an active nonzero
coefficient with conflicting polarity, applies the calibration sign once
and verifies the signed readback. Regenerate the binding when calibration
changes. The caller cannot override polarity in a request.

Omitting `polarity` retains the original direct scalar contract, including
signed ranges. Ordinary Props reads and writes always use native values.

The parameter owner calls `GainPolicy.build_srtc_property_worker(contract,
settings, check)` during startup. Return a
[`ParameterSource.SRTCPropertyWorker`](../src/control/srtc_properties.jl).
The contract supplies `graph`, `property`, `type`, `minimum` and `maximum`.
Return one finite scalar of the exact type from `solve(recipe, check)`.
Check for cancellation between bounded steps. Both worker kinds share
the existing serialized owner and its limit of 32 declarations in total.
Scalar workers require no array source, buffer, graph inlet or Link.

Use `srtc-property GRAPH NODE:PROPERTY RECIPE GENERATION` in Running.
Pass the node's current active property generation. This counter covers
all of the node's properties. A pending update or a change during the
solve invalidates the request. The worker returns a typed SPA Float or
Double proposal to MediaSession. Only MediaSession submits Props, after
checking the declared bounds, native PropInfo, recovery policy and current
generation. A successful reply includes the observed active generation
after the graph reports the exact value. As for an operator property write,
reconcile any unknown outcome by reading back properties and generations
before making another request. Port submission sequences are independent.

## Wire representation

Use one standard `SPA_PARAM_Props` / `SPA_TYPE_OBJECT_Props` object with exactly
one flags-zero `SPA_PROP_params` property. Its value is a Struct of exactly four
children, in this order:

1. String naming the record header.
2. Struct containing the fixed header below.
3. String naming the record payload.
4. Struct containing the owner's exact payload.

| Record | Header name | Payload name | Bound including outer POD |
| --- | --- | --- | ---: |
| Request | `pipewireao.rtc.control.request.header` | `pipewireao.rtc.control.request.payload` | 16 KiB |
| Completion | `pipewireao.rtc.control.completion.header` | `pipewireao.rtc.control.completion.payload` | 64 KiB lifecycle; 128 KiB calibration |
| Rejection | `pipewireao.rtc.control.rejection.header` | `pipewireao.rtc.control.rejection.payload` | Same endpoint reply bound |

No JSON string, Bytes containing JSON, recursive map codec or runtime schema
registry is defined. The payload Struct is decoded by its owner-specific
operation schema after bounded envelope validation. Exact arity, scalar sizes,
child types, dimensions, counts and finite scientific values are required.
The common payload grammar permits None, Bool, Id, Int, Long, Float, Double,
String, Bytes, arrays of fixed scalar types, and nested Structs. Payload Struct
depth is at most eight, counting the payload root as one. Other Object, Pointer,
Fd, Choice and Sequence payloads are not in this version. Validate the byte bound
and structural depth before any recursive generic native deserializer runs.
The owner additionally enforces its exact operation-specific grammar and counts.

Named properties and fixed header children reject duplicates, extras and
reordering. Native serializers provide alignment; clients do not cast pointers.

### Request header (eight children)

| Position | Meaning | Exact SPA type / range |
| ---: | --- | --- |
| 1 | Version | Int = 1 |
| 2 | Endpoint instance | Long > 0 |
| 3 | Controller registry global ID | Id, neither 0 nor `SPA_ID_INVALID` |
| 4 | Controller object.serial | Long containing UInt64 bit pattern; decoded UInt64 > 0 |
| 5 | Controller instance | Long > 0 |
| 6 | Request token | Long > 0 |
| 7 | Operation | Id > 0; owner-specific known operation |
| 8 | Relative remaining budget in ns | Long > 0; owner further caps its allowed budget |

### Completion/rejection header (eight children)

Positions 1–7 echo the request's exact version, endpoint instance, controller
identity, token and operation. Position 8 is Int: 0 means successful completion;
negative values are documented owner errors. Rejections require a negative
value and preserve the last terminal completion.

An initial completion sentinel has endpoint/version set, controller global ID,
serial, controller instance, token and operation all zero, and result zero.
An uncorrelated malformed-input rejection may use the same zero identity with
a negative result. Neither sentinel can satisfy a fresh query. Partial zero
identities are invalid. A decoder must not manufacture a correlated rejection
from an unvalidated request header.

## Ownership and correlation

POD decoding returns owned header values and an owned payload POD. Borrowed
callback storage must never escape. One accepted request remains pending through
outside-callback application and successful completion publication. Retain its
full controller identity, token, operation and canonical payload for duplicate
comparison. Tokens advance globally within the endpoint incarnation. A different
controller using the same token is rejected; neither client automatically retries.
Every completion and correlated rejection includes the controller identity.

For the RTC session endpoint, Quit can supersede pending work. While Running,
session Stop can also supersede StartGroup or StopGroup. The superseding caller
uses a token above the advertised accepted frontier. The displaced request keeps
its correlation until its cancellation reply is published. A group change
already submitted to its owner has an unknown outcome until reconciled.

The owner validates the controller's actual registry incarnation. A caller marker
may be an inactive no-port Filter, scoped to the calibration run, with its actual
object.serial and advertised instance. This records lifetime, not a new science
or lifecycle owner. The private core's owning-user access remains the authority
boundary; claimed metadata alone is not authentication against that same user.

Owner metadata advertises protocol `pipewireao.rtc-control/1`, an exact profile,
owner PID and endpoint instance. A client binds exactly one node on the explicit
private remote, verifies process and registry incarnation, then validates retained
capabilities and the initial/current snapshot. Enumeration sequences are not
request tokens. Fresh status requires a newly applied query completion.

The callback validates bounded input, copies/stages and returns. The existing
serialized owner checks expiry/lifetime, decodes the operation-specific payload,
performs effects outside the callback and publishes afterward. One absolute
client deadline spans submission and observation; the relative owner budget
cannot extend it. Calibration additionally retains its next-request inactivity
deadline at request acceptance. Unknown outcome must not release held authority.

## Integer representation and tests

SPA Long is signed; UInt64 serials and calibration identity fields use explicit
bit-preserving `reinterpret(Int64, value)` / inverse in Julia, and native-endian
byte reinterpretation in Rust. Unsigned comparisons happen after decoding. Values
0, 2⁶³−1, 2⁶³, and 2⁶⁴−1 are mandatory codec boundary tests; zero remains invalid
where the schema requires a positive identity. Model time, budget, instance and
token retain their specified signed ranges.

Each owner must advertise its own profile and reject unknown operations.
[Codec tests](../test/test_runner_codec.jl), a native private-core fixture, owner integration,
installed scientific/allocation checks and real-time qualification are separate
levels of evidence.

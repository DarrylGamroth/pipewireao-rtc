# Local RTC management endpoint

Selected implementation contract, 2026-11-03. Implements the agreed RTC-owned
management boundary alongside RTC-ARCH-026 and RTC-DEV-030. Management is
local Linux IPC; all live controls/status remain on their existing typed native
interface. It is not a new session authority or remote gateway.

## Public identifiers and ownership

- `pipewireao-management`: RTC-installed native companion. systemd owns its
  lifetime independently of GUI connections and of any individual live session.
- `pipewireao-management.socket` and `.service`: per-user activation units.
  Default endpoint: `$XDG_RUNTIME_DIR/pipewireao/management.sock`, socket 0600
  inside owned 0700 directories. `PIPEWIREAO_MANAGEMENT_SOCKET` selects an explicit
  absolute local endpoint for clients/tests, never a program or store root.
- `pipewireao.management/1`: local transport envelope and receipt queries.
  `pipewireao.configuration/1` identifies the artifact catalog request domain.
- `PipeWireAORTC.ManagementCLI`: owner-side dispatcher/installation tooling that
  uses ConfigurationStoreCLI.

These names are generic protocol/installation boundaries. Artifact, session,
configuration, job and receipt retain their meanings in architecture.md and
RTC-DEV-031. No scientific concept or native live-control operation is renamed.

## Framing and security

Use AF_UNIX SOCK_STREAM. Wire JSON is UTF-8, has at most 64 nesting levels
and excludes NUL codepoints to preserve the native string boundary. One request and one newline-terminated JSON response
per connection, with a fresh connection for each independent request. No retry
or replay. Both sides verify SO_PEERCRED UID equals their effective UID. Clients
also reject non-socket, foreign-owned, group/world-accessible or symlink endpoints.
The owner retains one exclusive state-root lock across its lifetime; another
instance using that root fails rather than create a second worker authority.

Request envelope (at most 64 KiB including its newline):

```json
{"protocol":"pipewireao.management/1","id":"32 lowercase hexadecimal digits","request":{"protocol":"pipewireao.configuration/1","op":"list","arguments":{"limit":50}}}
```

The owner rejects unknown domains/operations and client-supplied roots. Its
installation selects the configuration-store root and durable management state.
The default configuration root remains ConfigurationStore.default_root(). It
stores artifact catalog data; session-operation journaling is retired. Management
receipts remain in the separate management state root. Live RPC operations such as
Start/Stop/Reset/Status are not admitted through management.

For `register`, client opens the bounded regular FITS input before submitting and
attaches exactly one SCM_RIGHTS descriptor to the first request byte. The path is
removed from its JSON arguments. The owner substitutes its own retained descriptor
path for the existing handler. It never opens a browser/client-supplied path.
Other operations reject descriptors. Reading a bounded descriptor retains inode
lifetime across client unlink/exit; conversion/registration remain owner work.

The read-only `read-artifact` operation takes a catalog ID. On success, the
companion attaches one sealed anonymous descriptor to the first response byte
with SCM_RIGHTS. It contains the original registered FITS snapshot. The JSON
result identifies the catalog entry and its preparation manifest. Consumers
verify the snapshot digest and apply the recorded HDU, axes, units and layout
when preparing parameter values. A rejected fetch returns no descriptor.
The existing `get` operation remains available to clients requesting a
filesystem materialization.

Reply:

```json
{"protocol":"pipewireao.management/1","id":"same request id","ok":true,"result":{}}
```

An explicit owner rejection has `ok:false,error:STRING`. A worker loss, deadline
or malformed reply after dispatch uses `ok:false,error:STRING,unavailable:true`;
clients retain Unknown for potentially mutating work. Before any request bytes
are sent, connection/input failure is Not sent. Replies verify protocol and exact
request identity. A verified peer may reject before reading a request at the
connection limit using `id:"",ok:false,admitted:false,error:STRING`, without
`result` or `unavailable`; this sole unmatched-ID sentinel means Not sent. All
other identity mismatches remain Unknown. Configuration replies are bounded to 16 MiB,
including framing. Receipt-query replies are bounded to 16 MiB + 4 KiB, allowing
a retained configuration response plus its identity/receipt wrapper. This preserves the framing limit. No artifact payload bytes use JSON.

## Admission, execution and retention

At most 16 connection handlers, no application request queue, one admitted
management operation at a time. Saturation gives explicit Busy before admission;
a slow/malformed client has a ten-second input/output timeout. Existing native
session controls remain available through their separate interface. A response
may consume at most its domain limit; a slow reader cannot accumulate multiple
large owner responses.

The companion owns one cached worker for the artifact catalog. By default it
runs the configured tooling environment with `using PipeWireAORTC;
PipeWireAORTC.ManagementCLI.serve()`. Only explicit management work starts that
worker. The owner retires it after 60 idle seconds following a complete reply.
No operation is interrupted by idle expiry. Ordinary viewing creates no Julia
work, and opening a second GUI does not create a second private runtime.

Generated worker commands use `--heap-size-hint=256M` to collect temporary
compiler/validation allocations sooner. The hint guides GC and allows actual
memory use to include code, libraries and live allocations.

The catalog operation deadline defaults to 60 seconds. Trusted installation
and test configuration may shorten deadlines and idle grace. Timeout or worker
loss kills and reaps the companion worker process group before releasing input
descriptors. Shutdown retires that worker group independently of RTC sessions.

The owner retains materialized bytes under the existing ConfigurationStore rules;
there is no new automatic materialization garbage collector. Native adapters
continue making/retaining their owned staged payload for native submission,
including uncertain outcomes. Management completion, client disconnect, worker
idle or service restart is not permission to reclaim a potentially consumed
payload. Stored materializations are not connection-scoped.

## Durable receipts and uncertainty

Before dispatching `register` or `get`, reserve the fresh request
ID in an owner-only durable receipt under its state root. Retain at most 256 such
records; capacity exhaustion rejects new mutations, never deletes recovery data.
Write acceptance before dispatch; write the complete worker reply durably before
publishing success. Receipt writes use atomic replacement with file and directory
synchronization. Duplicate IDs reject without redispatch, even after restart.
Read-only list and receipt lookup do not consume retained receipt
capacity. These durable management receipts are separate from the retired RTC
session-operation history.

A service restart marks interrupted accepted records Unknown. Worker loss or
possible effect followed by a lost reply remains Unknown; the service never
re-executes it. A client disappearing does not cancel an admitted operation.
The owner closes its input descriptor only after execution is finished or its
worker group has been reaped.

Explicit receipt lookup uses a fresh envelope ID and nested request
`{"protocol":"pipewireao.management/1","op":"receipt","arguments":{"id":"original id"}}`.
It returns the original request identity/domain and `state` (`accepted`, `complete`
or `unknown`), plus `response` only when recorded. This read never replays work or
proves live readiness.

Receipt lookup competes for the same admission slot as the original
request. A disconnected caller may have missed a Busy refusal before
admission. A missing receipt alone cannot establish what happened.
Use a fresh query ID for each lookup and never resubmit an uncertain
mutation to recover its result.

SO_PEERCRED limits access to the owning user. The browser bridge retains its narrower attachment/capability checks and does not expose
arbitrary receipt lookup to network clients. Record IDs are local recovery
identifiers, not mutation authorization. Unknown GUI errors include their owner
request ID for deliberate recovery through owner tooling.

## Installation and compatibility

The RTC owner installs/activates units; GUI clients never run systemctl or a
helper command.
When upgrading an existing installation, select its existing artifact catalog
and management state roots in `ManagementCLI.install`. Management state holds
the catalog operation receipts. The companion accepts trusted installation
options for the socket, worker argv, catalog/state roots and deadlines.
Production installation uses the current Julia executable and selected
tooling project.

The catalog's Julia stdio CLI remains available to direct owner tools. Migrated GUI
clients use only the endpoint and ignore the former helper command/root variables;
there is no automatic fallback. Missing/incompatible endpoints make optional
management unavailable while native observation/control remain independent.

Acceptance covers two clients sharing one worker; native endpoint/UID/mode and
malformed/bounded admission; slow/oversized I/O; dropped acknowledgements;
receipt lookup and restart without replay; FD input retention; materialization
persistence; idle retirement; and exact existing owner behavior. Effects and
fault injection use test-owned services only. Installed scientific, real-time,
physical and remote qualification remain separate gates.

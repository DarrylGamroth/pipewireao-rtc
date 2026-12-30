# Local RTC session discovery

The Julia CLI and Rust GUI share a locator format and reject records
with multiple hard links. [SDK 5.0.1 discovery checks](#discovery-verification-on-29-december-2026)
cover both clients on a private core.

MediaSession is the deployment supervisor for the public session endpoint.
The locator tells a client where to request fresh Status. Listing it proves
neither health nor permission to control the session. The native control
contract remains authoritative after selection.

## Ownership and location

The existing deployment supervisor owns publication and removal. There is no
global broker, systemd-name inference, PipeWire-wide remote scan, or GUI-owned
launch/lifecycle. Each user runtime directory contains:

```text
$XDG_RUNTIME_DIR/pipewireao-rtc/sessions/session-<stable-uuid>.pod
```

The runtime directory and both created child directories MUST be owned by the
effective user, be ordinary directories rather than symlinks, and have owner
access only (mode 0700). Record files and the cooperative writer/remover lock
MUST be owner-only (mode 0600). A record MUST be a regular file with exactly
one hard link. An additional name outside the registry also makes the entry
`Malformed`. The discovery module MUST reject inaccessible, foreign-owned,
linked, or incorrectly permissioned paths. The API never creates
or repairs `XDG_RUNTIME_DIR` itself.

The registry is local to one OS user. It does not grant access to another user,
authenticate hostile processes running under the same UID, or provide remote or
browser discovery. Same-UID processes can already access the selected user
runtime; the private directory prevents accidental cross-user exposure and
symlink/path confusion.

## Native record

Each file contains one exact bounded SPA POD `Struct`, not JSON and not a live
control request. Its fields and order are:

| Field | SPA type | Rule |
| --- | --- | --- |
| Schema version | Int | Exactly 1 |
| Operator label | String | Nonempty UTF-8, no NUL, at most 256 bytes; duplicates allowed |
| Stable session ID | String | Exactly 36 lowercase ASCII bytes in canonical UUID form, matching the filename |
| Supervisor owner PID | Id | Positive UInt32 bit value |
| Supervisor incarnation | Long | Positive Int64, new for each supervisor endpoint incarnation |
| Private PipeWire observation remote | String | Absolute socket path, at most 2,048 bytes |
| Supervisor endpoint node name | String | Nonempty ASCII `[A-Za-z0-9_.-]`, at most 128 bytes |

A canonical nil UUID can be represented in a locator. The live endpoint
requires a nonzero UUID. Julia rejects Boolean PID and incarnation values
before opening a connection.

The complete POD is at most 4 KiB. The filename is derived only from the stable
session UUID, so labels do not need to be unique. The fixed record identifies a
deployment supervisor. It cannot identify a standalone Rust runner as an
operator session or authorize bypassing the supervisor for HIL source control.

## Publication and replacement

The supervisor writes a new record to a uniquely created temporary file in the
same directory, applies mode 0600, flushes and closes it, then atomically
renames it over the UUID path. Publication and removal use a nonblocking
cooperative registry lock; concurrent publication/removal fails promptly for
the caller to handle. The owner publishes only its own PID. A replacement
process may reuse a stable session ID but MUST publish a new incarnation.

Removal reads the current record under the lock and removes it only when the
stable session ID, owner PID, and incarnation all match the caller's expected
record. A stale shutdown from an older incarnation therefore cannot remove a
newer supervisor's publication. An invalid or inaccessible record is left in
place for explicit diagnosis; the discovery reader never repairs or deletes it.

## Listing and explicit selection

Listing is bounded to 128 `.pod` candidates. Every well-formed record is
returned as `Unverified`, with no cached lifecycle or health claim. A crash may
leave a stale record; it remains an unverified locator and cannot authorize
control. Malformed, linked, oversized, foreign-owned, or mismatched records are
reported as malformed entries rather than silently treated as live sessions.
Each displayed diagnostic is limited to 512 bytes, and the listing fails as a
whole if it exceeds the entry bound instead of returning a partial catalogue.

Selecting one entry calls an injected verifier with that exact record. The
verifier connects only to the recorded absolute remote and named supervisor
endpoint, then obtains fresh native endpoint identity and status. Its result
must match the stable session ID, owner PID, supervisor incarnation, the exact
remote used for that connection, endpoint name, and deployment-supervisor
authority. The verifier validates the recorded remote with the native client's
owned private-socket check before connecting. The fresh result also carries the
observed PipeWire global ID and `object.serial`, which are returned to the
caller as the selected endpoint identity, plus the positive token of the newly
processed status query. A mismatch is `Replaced`; timeout,
disappearance, or inaccessible endpoint is `Inaccessible`. Neither case
rebinds, retries a mutation, removes the locator, or falls back to saved status.

Ordinary shutdown removes the session record. A crash can leave a stale
entry, which remains `Unverified` until selection. Listing and selection
are read-only. Later operator controls require explicit opt-in through
the verified session.

`SessionClient.select_session` supplies the native verifier. It connects
once to the exact recorded endpoint, sends one read-only Status, checks the
fresh UUID/PID/incarnation and native global/serial identity, and retains that
same client after selection for later explicit controls. A different fresh UUID
is `Replaced`; a failed connection, including a rejected PID/incarnation match,
is `Inaccessible`. Neither path parses failure messages or rebinds to another
owner. The [selection review](https://github.com/DarrylGamroth/pipewireao-rtc/blob/5a1e471fc9c67cfaa2de153ffc480af1fdb7a7ea/docs/NATIVE_SESSION_SELECTION_REVIEW.md)
records the earlier file-permission and failure classification checks.

## Rust reader and retained native selection

The [Julia reader](../src/control/session_discovery.jl) checks the record
before and after reading. It refuses to replace or remove a multiply linked
record. The [Rust GUI reader](https://github.com/DarrylGamroth/pipewireao-gui/blob/730f77aafc01b0f22f2c50923baaa23adc63c9cd/crates/native/src/native_rtc/session/discovery.rs)
validates the existing runtime,
application and sessions directories without creating them. It checks exact
0700/0600 permissions including special bits, opens record files with
`O_NOFOLLOW | O_NONBLOCK`, checks ownership/regular-file bounds and rejects hard
links. Directory and record identity are checked across listing/read; listing
is bounded before collecting more than 128 candidates. Diagnostics stay within
512 UTF-8 bytes. The flat decoder validates all extents, types, scalar widths,
strings and the closed seven-field grammar before allocating field strings.

Rust's [`select_direct_session`](https://github.com/DarrylGamroth/pipewireao-gui/blob/730f77aafc01b0f22f2c50923baaa23adc63c9cd/crates/native/src/native_rtc/session/client.rs)
also requires fresh Status and retains the connection that proved identity.
Both clients read the lifecycle from the native session. A malformed entry
carries no selectable record.

## Discovery verification on 29 December 2026

[RTC #105](https://github.com/DarrylGamroth/pipewireao-rtc/issues/105) reproduced
on `77e72ad8`. An otherwise valid mode-0600 record with a second name outside
the registry yielded an `Unverified` record in Julia. Rust already classified
it as `Malformed`. The [Julia regression](../test/test_session_discovery.jl)
now covers this case alongside the [Rust listing test](https://github.com/DarrylGamroth/pipewireao-gui/blob/730f77aafc01b0f22f2c50923baaa23adc63c9cd/crates/native/src/native_rtc/session/tests/discovery.rs).

A private-core probe used the GUI's [session fixture](https://github.com/DarrylGamroth/pipewireao-gui/blob/730f77aafc01b0f22f2c50923baaa23adc63c9cd/tools/module-review/fixture/rtc.jl).
Both readers listed the same Julia-published locator after each change.

| File at the UUID path | Julia and Rust listing |
| --- | --- |
| Original record | Unverified |
| Second hard link outside the registry | Malformed, no record |
| Second link removed | Unverified |
| Symlink to the same record | Malformed, no record |
| Original path restored | Unverified |

All 26 probe assertions passed. After restoration, explicit selection
produced fresh Status tokens 1 in Rust and 2 in Julia. The graph-free fixture
tested discovery and selection only. It issued no scientific command.

The clean `rtc-105` worktree on `codex/discovery-105` started at `77e72ad8`.
The GUI at `730f77aa` ran unchanged in a clean `gui-105` worktree. The
profiling checkout stayed separate.
Julia 1.13.5 with PipeWireAO.jl 0.10.1 and Rust 1.101.0 used the same
PipeWireAO_jll 5.0.1+0 SDK. The RTC project excludes Julia 1.10 LTS.

Repeat the maintained listing tests from their respective repository roots
with the [GUI SDK environment](https://github.com/DarrylGamroth/pipewireao-gui/blob/730f77aafc01b0f22f2c50923baaa23adc63c9cd/docs/NATIVE_RTC_CLIENT.md#session-compatibility-checks).

```sh
# pipewireao-rtc
TMPDIR=/var/tmp julia --startup-file=no --project=. test/test_session_discovery.jl
# pipewireao-gui
cargo test --locked --offline -p pipewireao-gui-native --lib native_rtc::session::
```

The full RTC suite passed 18,027 assertions in this run, including all
69 discovery assertions. All 45 Rust session tests passed. The two
Rust tests that require external fixtures passed separately with the
[GUI interoperability script](https://github.com/DarrylGamroth/pipewireao-gui/blob/730f77aafc01b0f22f2c50923baaa23adc63c9cd/scripts/check-native-session.sh)
Status and live selection steps pointed at the local RTC checkout. The
shared session fixture bytes matched, and Julia passed all 339 checks
including the Rust Status request.

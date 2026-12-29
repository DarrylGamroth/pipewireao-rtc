# Managed Link creation and withdrawal on 29 December 2026

[Viewer attachment #107](https://github.com/DarrylGamroth/pipewireao-rtc/issues/107),
[bulk parameter transfer #108](https://github.com/DarrylGamroth/pipewireao-rtc/issues/108)
and [overlap #110](https://github.com/DarrylGamroth/pipewireao-rtc/issues/110)
share one permission boundary. MediaSession already has the sole management
connection. A peer with read access to the Link factory could create arbitrary
Links. Execute on visible Nodes and Ports would also permit destruction.
The tests leave those grants unchanged.

## What failed

* The RTC-owned SDK 5.0.1 daemon exited on signal 11 during queue startup.
  The native queue connects internally without a listening socket. The access
  module looked up the missing key in its socket map. The standalone
  `pipewireao-queue-remote-socket-access` regression recorded daemon status
  139 before the guard. Falling through to the existing default policy passed
  three repetitions and the native Meson suite (132 passed, zero skipped).
* With the daemon running, the internal queue client had access label
  `default` on the owned core and `rtc-denied` with site access. MediaSession
  initially rejected both. It now recognizes the core PID, UID, absence of
  a socket and expected label together. The internal connection never joins
  the ordinary client grant set.
* On both cores, a native GUI reader discovered playback. Port enumeration and
  Node subscription failed with EACCES. A direct Link request failed with
  ENOENT for both the viewer and the parameter receiver. Creating the same
  Links from the manager worked. An active Link alone was insufficient for
  GUI delivery. A missing semantic schema caused frame rejection and omitting
  Header prevented negotiation. The final reader checks a schema-bearing
  payload and uses the existing Header offer when Meta cannot be enumerated.

## Results

The [private-core test](../../test/integration/managed_links.jl) exercises
separate PipeWire connections and a separate Julia parameter owner process.
It scripts the cold preparation and admission transitions. A test Filter
provides graph Props and a deterministic Stream pair carries commands through
a required MediaSession Link. The test uses a real native queue, controller
marker, native session request, forwarded owner request, publication and reply.
It does not run an instrument, an optical reconstruction or full installed
startup. These are functional checks on housekeeping CPUs.

| Configuration | Checks with the native GUI reader |
| --- | --- |
| RTC-owned, SDK 5.0.1 with only the rebuilt access module | 644 passed, including 7 unrestricted checks |
| Independent core, unmodified SDK 5.0.1 with the RTC site module | 637 passed |

The independent test runs as the actual MainPID of a private user service.
Both runs start fresh daemons for a control and four live cases. The native
reader verifies the sequence and all 32,768 sample bytes on each managed run.
The synthetic viewer separately holds buffers on a three-buffer Stream while
eight frames pass through a capacity-one copy/drop-oldest queue.

* The owner received streamed operation 17 on the admitted session controller.
  Before data release the sender checked the advertised owner ID and serial,
  the receiver client, the exact Link endpoints and the negotiated format.
  The owner withdrew its input before ordinary publication. The consumer
  received one complete frame per accepted request. Replies said Submitted
  with active adoption false.
* The test kept a transfer pending during a stalled viewer and replacement.
  It compared the simultaneous Link IDs and serials, delivered a command
  while stalled, replayed a late **observation event** for the retired viewer
  against the successor ID and verified a fresh sequence after replacement.
  A queue may retain a previous sample across attachment.
* Losing the producer before release returned a refusal, preserved the viewer
  and published nothing. A new producer succeeded. A stale Port serial was
  refused. All three accepted parameter frames and all command identities and
  bytes matched the no-viewer run. The command stream is a deterministic
  transport control, with no claim about scientific response to a parameter.
* Removing the required Link faulted the session. Separate runs expired the
  pending command and terminated its owner. Each recorded an unknown outcome
  with no new publication. Shutdown cancelled a pending transfer with a viewer
  live and a second viewer proxy submitted before its factory reply. Checks
  covered peer withdrawal, the manager Core barrier and absence of orphaned
  viewer Links. This exercises cancellation and transport cleanup, without
  qualifying a full installed service shutdown.

## Reuse and limits

PipeWireAO.jl 0.10.1 already supplies `LinkEndpoint`, `create_link` and
`merge_info`. Reuse them for serial checks, non-lingering creation and info
deltas. Keep permissions, queue eligibility, the original controller, deadlines,
one-frame consumption, publication barriers and fault decisions with the
owners. No new binding API or server-side routing module was needed.

The binding rechecks the selected globals before submission. The native
factory resolves numeric IDs in a later daemon turn. MediaSession checks
viewer endpoints again on negotiation and retires on endpoint removal.
The parameter owner checks both ends before and after copying. These checks
cannot make daemon-side lookup atomic. A stronger guarantee would require
native support for comparing endpoint serials at creation.

The direct requests in `ext/analysis.jl` and `ext/latest_output.jl` have the
same factory assumption. The former needs its scientific metadata contract,
and the latter publishes into a queue rather than consuming playback.
Neither is authorized by the GUI request. Keep those workflows on a separate
observation core with the required factory and metadata permissions. No managed
scientific capture or scalar publication support is claimed here.

## Reproduction and scope

Clean worktrees under `~/workspaces/codex/worktrees/` started at the revisions
below. The results include the local changes on each branch. Existing profiling
edits in other checkouts were excluded.

| Worktree | Branch | Base |
| --- | --- | --- |
| rtc-managed-links | codex/managed-links | d26b01515e0da06747a38d98550cbbdbebac8d94 |
| sdk-queue-access | codex/queue-internal-access | d22dd53cd4545bc52578e0176feffaafcea3e400 |
| gui-managed-viewer | codex/managed-viewer | cfd50e1e762b3302c10209b07d443daa975e5d76 |

Julia 1.13.5 used PipeWireAO.jl 0.10.1 and PipeWireAO_jll 5.0.1+0. RTC
requires Julia 1.13, excluding LTS 1.10. See the
[launch instructions](../../test/integration/README.md#managed-links).
Run the native regression and full suite in the SDK build directory with
`meson test -C BUILD pipewireao-queue-remote-socket-access --repeat 3`
and `meson test -C BUILD --print-errorlogs`. The private build used
`-Dauto_features=disabled -Dflatpak=disabled -Dspa-plugins=enabled
-Daudiotestsrc=enabled -Dvideoconvert=enabled -Ddocs=disabled
-Dexamples=disabled -Dtests=enabled -Dsession-managers=[]`.
The build reported the existing unused Flatpak helper with Flatpak disabled.

## Additional checks

* The RTC package suite passed with `Pkg.test(; allow_reresolve=false)`.
  Its missing-object test intentionally removes a Git object and reports a
  failed `cat-file` lookup. After the final viewer callback changes the
  MediaSession, control dispatch and NDArray selectors passed again, along
  with 108 MediaSession private-core checks. The separate parameter owner
  and NDArray private-core tests passed 60 and 18 checks respectively.
* The GUI passed workspace tests, formatting, Clippy and the shared WASM
  check. Clippy reported five existing warnings in vendored
  smithay-client-toolkit. The live native reader ran separately from the
  workspace suite. A private-core run of the grouped first-Link test also
  passed. The pause, replacement and loss transitions have a Rust unit test.
* An independent review prompted rechecking both selected endpoint pairs
  on activation, retiring on global removal, and distinguishing a paused
  Link from a lost Link. The figures above include those changes. The test
  uses the dispatcher boundary to delay processing the factory reply, without
  injecting network latency or measuring timing.

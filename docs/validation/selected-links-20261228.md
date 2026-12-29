# Selected Link endpoints on SDK 5

[RTC #111](https://github.com/DarrylGamroth/pipewireao-rtc/issues/111)
covers [RTC-DEV-003](../operations.md#rtc-dev-003--exact-topology-realization-and-cleanup).
The comparison starts from clean main at
`7dc60693da60c7f77a4fe4b730e8551296422dc0`. The implementation is on
`codex/rtc-111-link-helper` in `~/workspaces/codex/worktrees/rtc-111`.
The binding came from a Git archive of
[PipeWireAO.jl #12](https://github.com/DarrylGamroth/PipeWireAO.jl/commit/9120346317174d2cf40f01ed3b943c82ed45cd7d).
This excluded the profiling edits in the sibling checkout.

## What changed

[Common](../../src/common.jl) passes the selected Node and Port globals to
`LinkEndpoint` and submits through `create_link`. Five callers stopped
assembling four endpoint properties and `object.linger=false`. A single
compatibility branch checked the selections and called the raw factory
for registered PipeWireAO 0.10.0 (tree
`7791fb847d7f0ab0bf85133f4561bf03ecd30fce`). The binding commit also
identified itself as 0.10.0. RTC subsequently [required 0.10.1](media-session-events-20261229.md#shared-owner-side-merge)
and removed the compatibility branch.

- Analysis retains its source cohort, bound discard owner and readiness
  checks. Calibration retains the selected command Ports, callbacks and
  reference restoration. Both continue monitoring the original serials.
- Latest output retires a lost route and explicitly rediscovers both ends
  on its timer. The publisher waits for negotiation before resuming.
- MediaSession compares both endpoints and their parents with the captured
  cohort on its MainLoop before submission. It owns path, passive mode,
  prerequisite ordering, raw endpoint and Format checks, cancellation,
  rollback and acknowledged withdrawal.
- Parameter transfer retains the receiver Node and Port across the unlocked
  interval. It checks the stream ID and errors before submission and the
  receiver identities before reading and after copying. Controller identity,
  producer ownership, exclusive input, token path and deadline still belong
  to the parameter owner.

## Replacement experiments

The same tests ran against the baseline production sources and the candidate.
Both experiments force the scheduling window. Removal, registry delivery,
numeric ID reuse, changes of both serials and Link events are live private-core
operations. They do not estimate how often a deployed session encounters this
schedule.

1. In [MediaSession](../../test/media_session_objects.jl), delay the second
   request explicitly while the first Link negotiates. Close the guide
   source, observe withdrawal, then republish it. Both versions rejected
   the delayed row. The registry saw only the first Link and
   `verify_held_links!` rejected the cohort before Ready. This exercises
   the submission and Ready gates directly. It simulates the prerequisite
   delay. The independent [disconnect fixture](../../test/media_session_private_core.jl)
   retains a raw factory as a control for pending and active proxy cleanup.
2. In [parameter transfer](../../test/parameter_ndarray_private_core.jl),
   a test-only wait method suspends the owner after discovery releases the
   lock. Destroy the live private receiver, wait for both globals to vanish
   and create a compatible sink with the same IDs. The original code
   registered Link 23 before rejecting the transfer. The registry listener
   caught that transient registration even though cleanup succeeded. The
   candidate rejected the transfer without registering a Link. Both kept
   the retained bytes, idle phase, sequence and publication unchanged.
   After withdrawal a valid 32,768-byte transfer succeeded. The expired
   request also withdrew.
3. In [latest output](../../test/latest_output_private_core.jl), destroy
   only the optional Link. Check that the new Link has a different serial,
   that all four raw IDs match the selected globals, and that all four
   endpoint serials are unchanged and live. The receiver got sample 501.

A registry update already visible to the client must prevent stale submission.
The client cannot prevent the server replacing an endpoint after the last
check or while the update is in flight. Exact registration against a serial
would require a server-side condition at creation. RTC must reject an
unverified cohort or transfer and withdraw owned resources. This change
adds no factory permissions or server guarantee. Managed attachment and
overlapping temporary Link cleanup remain separate work in #107, #108 and #110.

## Reproduction and results

Use Julia 1.13.5 on Linux with PipeWireAO_jll 5.0.0+0. The RTC Project
excludes Julia 1.10 LTS. Tests used private software cores on housekeeping
CPUs. No hardware, cadence or latency claim follows.

For the registered package, instantiate the workspace and run
`Pkg.test(; allow_reresolve=false)` as in [AGENTS.md](../../AGENTS.md#local-checks).
Use temporary copies of the [graph](../../test/graph/Project.toml) and
[science](../../test/science/Project.toml) projects with the RTC source
path made absolute. For the helper comparison, unpack the binding commit
above into a clean directory. Create a temporary core Project with the
RTC Project dependencies and PipeWireAORTC itself. In all three temporary
Projects use local `[sources]` paths for PipeWireAORTC and PipeWireAO.
Instantiate each Project. For the baseline, unpack the RTC base commit,
overlay only the four changed test files and point the RTC source at that
tree. Run each selector in a new process from the corresponding RTC root.

```sh
export TMPDIR=/tmp
export PIPEWIREAO_PREFIX="$(julia --startup-file=no --project="$core" -e \
    'using PipeWireAO_jll; print(PipeWireAO_jll.artifact_dir)')"
check_rtc_selector() {
    julia --startup-file=no --project="$1" --threads="$2" "test/$3.jl"
}
check_rtc_selector "$core" 3,1 parameter_ndarray_private_core
check_rtc_selector "$core" 3,1 media_session_objects
check_rtc_selector "$core" 3,1 media_session_private_core
check_rtc_selector "$graph" 3,0 analysis_links
check_rtc_selector "$graph" 3,0 analysis_capture_explicit_private_core
check_rtc_selector "$graph" 3,0 latest_output_private_core
check_rtc_selector "$science" 3,1 calibration_transport
check_rtc_selector "$science" 4,1 calibration_named_transport
```

With the binding commit held constant, the eight selectors reported the
following assertion counts.

| Selector | Baseline | With shared helper |
| --- | ---: | ---: |
| Parameter NDArray | 17 passed, 1 failed | 18 passed |
| MediaSession objects | 162 passed | 162 passed |
| MediaSession private core | 108 passed | 108 passed |
| Analysis Links | 54 passed | 54 passed |
| Explicit analysis capture | 21 passed | 21 passed |
| Latest output | 74 passed | 74 passed |
| Calibration transport | 33 passed | 33 passed |
| Named calibration transport | 120 passed | 120 passed |
| Total | 589 passed, 1 failed | 590 passed |

On registered 0.10.0 the core package suite passed (16,749 assertions).
The package run started before the final test refinements. The eight
focused selectors also passed on the registered binding (590 assertions).
The overlap between these sets includes MediaSession objects.

The [scalar calibration fixture](../../test/calibration_transport.jl)
initially timed out at its first publication on registered 0.10.0 with
both RTC revisions. That fixture uses raw Links for its positive path.
A diagnostic recorded zero completed triggers, publications and receipts.
Another observed the source still Paused with both sinks Streaming after
activation. The fixture now waits for all three streams with the existing
bounded wait before triggering, as the named fixture does. All 33 checks
passed on both RTC revisions with both bindings. The named fixture uses
the production Link constructor and passed without changes.

The additional legacy selector `analysis_capture_private_core.jl` reached
`PIPEWIREAO_ANALYSIS_READY name=capture-unused links=7` on both revisions.
Both then failed with `output cannot preserve required source metadata`
in FilterGraphPipeWire 0.6.2. Adding identity, exposure and reference
timestamps to the baseline source alone reproduced the same failure.
The cause remains unresolved. The current
[science selector](../../test/science/runtests.jl) exercises explicit
consumers and missing-discard-factory cleanup. It passed on both revisions.

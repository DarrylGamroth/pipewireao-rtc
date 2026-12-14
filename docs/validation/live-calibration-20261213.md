# Calibration controls on a running simulator

The clean worktree `rtc-live-calibration-20261213` started at
`2dec3f231479f4c805f8cd5516e7b57480854c59` on
`codex/rtc-live-calibration-20261213`. The existing checkout retained
its local configuration changes.

## Operation

Use one verified direct connection throughout the transaction. Set the
Boolean `calibration:reserved` on `@session` to true while Running.
Other controllers can read, stop or quit. The reservation follows the
controller's admitted native identity. Losing that controller before
release faults the session in Running or Ready. Stop holds the current
offsets and simulator conditions. A new Start must not resume with an
unconfirmed calibration state.

For a lockstep source advertising `pipewireao.source-conditions.version=1`,
select lab frames with the Boolean `calibration:lab` on `@source`.
Correction must be open. The acknowledged active cursor is the last
completed exposure before selection. Discard transition samples and
match each new measurement to its applied command. Restore the reference,
select production with false, verify the applied reference and release
the reservation with false. A reservation provides exclusion between
session clients. Separate scientific parameter writes remain sequential.

## Evidence

On Julia 1.13.5 and PipeWireAO_jll 4.0.13+0, the bootstrap owner
published six Props records. A private filter reproduced two identical
sets when it called both `update_params!` before connection and
`connect!` with the same parameters. Supplying the initial set once
returned one record of each kind. Strict owner admission remains in place.

The focused tests in `test/` passed with the development package in a
temporary registry. `media_session_ingress.jl` covers competing writers,
release and loss of the controller. The Ready-state regression test
originally produced no authority failure after Stop. It now requires
the same failure as disconnection during acquisition. In a second test,
an observer took the token of a concurrent release. The gate initially
returned `EINVAL`. It now returns `ESTALE` before dispatch, preserves the
reservation and accepts a fresh release token from the owner.

`media_session_controls.jl` checks native replies and correction policy.
`control_endpoint.jl`,
`control_endpoint_faults.jl` and `source_control_private_core.jl` use
private cores for initial publication, fault injection and source receipts.
These are software checks. Hardware and timing were outside their scope.

# Native session compatibility cases

RTC owns these examples of [the control envelope](../../../docs/CONTROL_ENVELOPE.md).
[RTC #109](https://github.com/DarrylGamroth/pipewireao-rtc/issues/109) and
[GUI #13](https://github.com/DarrylGamroth/pipewireao-gui/issues/13) use one
case set for Julia and Rust. All identities, data and commands are synthetic.
No path is opened and no request is submitted.

## Format and expectations

The first line of [index.tsv](index.tsv) gives the fixture format, session
profile, byte order and RTC production codec revision. Fixture versioning
is independent of wire version 1. Every following tab-separated line gives a
stable case ID, record kind, operation, expected action, byte length and
SHA-256. Read exactly that many bytes from [records.bin](records.bin) in
order, with no separators or trailing data. Reject unsupported versions,
missing cases, altered bytes or a changed index digest.

| Operation | Request | Reader expectation |
| --- | --- | --- |
| 1–12 | GUI and Julia | Preserve exact header, command and arguments |
| 13 | Plain properties in both, guarded Close in Julia | Preserve the guard and its ordered generations. Never downgrade it to a plain write |
| 14 | File parameter in both | Submission provides no evidence of adoption |
| 15–16 | RTC administration | Observe Configuring warmup and warmed Ready admission |
| 17 | Julia inline or selected stream | Observe submission only. Reuse the [inline golden pair](../native-parameter-ndarray/README.md) |
| 18 | Julia SRTC array | Require a positive submitted sequence without adoption |
| 19 | Julia SRTC property | Require one positive matching requested and active generation in Running |

For requests, `send` requires exact reproduction. `unavailable` means the GUI
command codec cannot send the case. Julia must still decode and re-encode
it. `invalid` requires refusal. The 16 KiB request and 64 KiB lifecycle
reply boundaries are inclusive. Cases one aligned slot larger must fail.

For replies, run each case idle and with Status pending for endpoint 24,
controller 42, serial 18446744073709551615, instance 13 and token 11.
Only `match` and `reject` may satisfy that pending request. A rejection is
independent of the accepted completion sequence. `sentinel` establishes
initial state. `observe`, `active` and `error` must leave the reader healthy
and must never satisfy Status. Check a subsequent own reply independently
of the accepted-token maximum. The same-token foreign Status checks identity
alone, since a different record with that token would conflict. For
`conflict`, first apply `own-status` and then require the changed terminal
to fail. Invalid responses must fail even when idle. No case authorizes a
retry after an unknown outcome.

## Reproduction and updates

From an instantiated RTC workspace, run the production encoders, ingress,
decoders and client observer with Julia 1.13 on little-endian Linux.

```sh
julia --startup-file=no --project=. test/native_session_fixtures.jl
```

The core suite runs the same check. To verify actual Rust output, use a
GUI checkout with its SDK environment configured. Set `gui` to that path.

```sh
work=$(mktemp -d)
(cd "$gui" && RTC_STATUS_POD="$work/status.pod" cargo test --locked \
    -p pipewireao-gui-native --lib emit_rust_session_status -- --ignored)
julia --startup-file=no --project=. test/native_session_fixtures.jl \
    --verify-rust "$work/status.pod"
rm "$work/status.pod"
rmdir "$work"
```

To change a case, review its semantics in the
[generator](../../native_session_fixtures.jl) separately from its bytes.
Keep IDs stable, update the recorded codec revision if the producer changes,
and explicitly revise the fixture format for incompatible changes. Regenerate
the inline pair first if needed. Run the selector with `--write-golden`,
inspect the index and binary changes, then rerun without that flag. Update
the pinned RTC revision, files and index digest together in the GUI.

## Verified pair

On 29 December 2026 the RTC codec at `6997ad8a` and the
[GUI reader at 72391de](https://github.com/DarrylGamroth/pipewireao-gui/commit/72391deec6bc0425a8760cda6ba31a6d801c7022)
passed all 50 cases with Julia 1.13.5, Rust 1.101.0 and SDK 5.0.1+0.
RTC work began from clean `main` in `rtc-fixtures109` on
`codex/rtc-fixtures109`. The original Rust observer failed on
`foreign-17`. The revised reader accepts valid receipts for 17–19 without
making them available as GUI commands. Julia verified the 272-byte Rust
Status request. The comparison covers codecs and observation only.
[GUI #11](https://github.com/DarrylGamroth/pipewireao-gui/issues/11) tracks
guarded Close and [GUI #12](https://github.com/DarrylGamroth/pipewireao-gui/issues/12)
tracks live multi-controller qualification.

The Julia check passed 335 assertions, or 339 including the Rust request.
Changing its controller serial failed verification. Rust rejected changed
bytes and a changed verdict. The full RTC suite passed 17,282 assertions.
The separate graph capture and science calibration checks passed 21 and
33 assertions respectively on the registered SDK.

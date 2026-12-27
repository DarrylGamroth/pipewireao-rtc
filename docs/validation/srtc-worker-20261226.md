# Slow calibration worker checks, 26 December 2026

The optional [SRTC provider](../CONTROL_ENVELOPE.md#slow-calibration-worker)
runs inside the existing parameter process. The scientific provider retains
its own model. The service owns the request ticket, stream, mapping and
submission sequence. The graph owns adoption and rollback. No additional
service or graph callback runs a solver.

## Checks

All 6,365 assertions passed across the focused selectors below, counting
the 31 worker checks once. The session, control and ingress group passed
5,642 assertions including those 31. The remaining codec, client, file,
NDArray and deployment checks passed 667. The two private-core selectors
passed 56, including 30 for the worker.

| Boundary | Evidence |
| --- | --- |
| Cold configuration and control | [Declaration and codec tests](../../test/test_srtc_worker.jl) check the service contract, sequence, mixed staging budgets, invalid provider and incompatible preload. |
| Session | [Session machine](../../test/test_media_session.jl) and [control adapters](../../test/media_session_controls.jl) exercise native admission, the original controller, source selection, forwarding, refusal and a correlated submission receipt. |
| Private core | [Parameter owner](../../test/parameter_owner_private_core.jl) launches a separate Julia process. A two-element reference vector tests the same worker interface used by a matrix provider. It checks controller lifetime, cancellation, partial writes, nonfinite output, expiry, pool withdrawal, successful recovery and shutdown. |

Two recovery tests failed during development. Expiry at the last queue
check left a previous revocation visible to the next request. The service
now clears it for a new attempt and rechecks the ticket before queueing.
Unlinking during a write could leave the next publication unusable.
The service maps each loan independently, tracks pool withdrawal and
never returns a withdrawn native handle. The same tests now require a
successful new publication after the timeout and after relinking.

## Environment and scope

Used the existing `b-001/pipewireao-rtc` worktree on `codex/b-005-sdk` at
`075f2827` with existing uncommitted SDK 5 migration edits. Julia 1.13.5,
PipeWireAO 0.10.0 and PipeWireAO_jll 5.0.0+0 ran on housekeeping CPUs
12–15 with one BLAS thread. The project excludes Julia LTS 1.10.14.
No GPU, sanitizer, desktop core or installed service participated.

Run from the package root with the matching SDK 5 development environment
in `environment`, a private runtime directory and a short temporary path.

```sh
export TMPDIR=/tmp OPENBLAS_NUM_THREADS=1 CUDA_VISIBLE_DEVICES="" HIP_VISIBLE_DEVICES=""
for test in test_srtc_worker media_session_controls media_session_ingress test_media_session \
            test_runner_commands test_runner_codec test_session_client test_parameter_ndarray \
            test_parameter_fits control_type_dispatch test_persistent_graph_deployment \
            parameter_owner_private_core parameter_ndarray_private_core; do
    taskset -c 12-15 julia --startup-file=no --threads=4,0 --gcthreads=1 -g0 \
        --project="$environment" "test/$test.jl" || exit 1
done
```

The separate B-007 experiment in adaptive-optics-simulations records
its worker, graph and solver results in `benchmarks/morfeo/srtc/worker_sdk5.md`.
It uses the generated launch command and private native owner. Its client
acts as the bootstrap controller. The session checks here exercise the
control path separately. Installed systemd activation, continuous profile
selection, physical devices and realtime deadlines remain unqualified.

## Scalar properties, 27 December 2026

The [scalar request](../CONTROL_ENVELOPE.md#scalar-srtc-properties) uses
the same owner and the existing MediaSession property writer. Local
CPU checks passed 6,770 assertions across 15 selectors with Julia 1.13.5,
PipeWireAO 0.10.0 and SDK 5.0.0+0. The project excludes Julia 1.10 LTS.
Use an environment with this package and the focused test dependencies.

```sh
export TMPDIR=/tmp OPENBLAS_NUM_THREADS=1 JULIA_LOAD_PATH=@:@stdlib
export CUDA_VISIBLE_DEVICES="" HIP_VISIBLE_DEVICES="" ROCR_VISIBLE_DEVICES=""
unset PIPEWIREAO_PREFIX
for test in test_srtc_worker media_session_controls test_media_session media_session_ingress \
            test_runner_codec test_runner_commands test_parameter_ndarray test_session_client \
            control_type_dispatch test_session_configuration test_parameter_fits \
            test_persistent_graph_deployment parameter_ndarray_private_core \
            parameter_owner_private_core media_session_private_core; do
    taskset -c 8-15 julia --startup-file=no --threads=4,0 --gcthreads=1 -O1 \
        --project="$environment" "test/$test.jl" || exit 1
done
```

The tests check scalar-only launch configuration, mixed array and scalar
ownership, type and range checks, controller identity and generation
changes before and during computation. The timeout fixture waits for the
expired token's terminal reply and checks that it contains no proposal
before requesting a fresh result. A successful session reply requires a
matching value and an advancing active generation. Array submission keeps
its separate sequence and receipt.

The [scheduled WFS replay](https://github.com/DarrylGamroth/adaptive-optics-simulations/issues/130)
exercises the complete private session with a separate controller process.
This is a software test with simulated optics. Installed services, live
estimation, hardware response and physical deadlines remain unqualified.

### Calibrated magnitude bindings

The follow-up for #90 passed 6,036 assertions using the same CPU settings
and nine selectors from the list above. Run `test_srtc_worker`,
`media_session_controls`, `parameter_owner_private_core`, `test_media_session`,
`media_session_private_core`, `test_persistent_graph_deployment`,
`test_session_configuration`, `test_runner_codec` and `test_runner_commands`.
They cover both polarities, zero and invalid proposals, active sign conflicts,
signed scalar compatibility and generation checks. The
[optical validation](https://github.com/DarrylGamroth/adaptive-optics-simulations/issues/132)
checks calibration selection and held-out closed-loop trajectories.

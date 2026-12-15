# Reserve CPU cores for the RTC

Use a dedicated RTC service account on a Linux host with a unified cgroup v2
hierarchy. Check that the cpuset controller supports `isolated` partitions
and exposes `/sys/fs/cgroup/cpuset.cpus.isolated` on the host. The system
unit checks that this file is readable and verifies partition state after
activation. Keep the default affinity-only setup for a shared login. This policy
reserves the chosen cores for **all services of the dedicated user manager**
for its lifetime. Sessions, an independently launched simulator and analysis
services under that manager must fit the reservation too. Use a separate
account for competing work. Enabling linger can keep the reservation active
after the last session stops.

## Choose the worker placement

For a dedicated CUDA RTC, use an isolated physical core by default. Pin
the polling CUDA worker to one SMT sibling and the PipeWire data loop to
the other. Keep the site CPU numbers explicit in the host profile. If SMT
is unavailable, reserve two complete cores.

Keep separate cores as a site option for Julia CUDA at 2 kHz. In four
matched SPIDERS replay rounds on a Ryzen 7 6800H and RTX 3080, that layout
gave Julia lower command p99 at 2 kHz. SMT siblings gave lower p99 for
Rust at both rates and Julia at 100 Hz. Both layouts reserved the same
two cores throughout the comparison. The replay harness pinned the threads
and measured software command receipt. Verify actual worker placement
and deadline delivery on each installed target before adopting an override.

## Configure the system manager

The site administrator installs the following root-owned files. Do this with
the dedicated user manager stopped, before launching the application.

1. Copy [pipewireaortc.slice](../assets/deployment/systemd/pipewireaortc.slice)
   and [pipewireaortc-isolation.service](../assets/deployment/systemd/pipewireaortc-isolation.service)
   to `/etc/systemd/system/`.
2. Inspect `lscpu -e=CPU,CORE,SOCKET,NODE` and the per-CPU topology files.
   Choose complete online cores, leave CPUs 0 and 1 for the host and check
   existing workloads for conflicting affinity. Put the site mask in
   `/etc/systemd/system/pipewireaortc.slice.d/cpus.conf`. For example, these
   numbers are appropriate only where CPUs 6 and 7 are SMT siblings and
   the entire workload fits this core.

   ```ini
   [Slice]
   AllowedCPUs=6-7
   ```

3. Copy [rtc-manager.conf](../assets/deployment/systemd/rtc-manager.conf)
   to `/etc/systemd/system/user@UID.service.d/rtc.conf`, replacing `UID`
   with the numeric UID of the dedicated RTC account. Keep this drop-in
   specific to that instance. Run `systemctl daemon-reload` and start the
   dedicated manager with `systemctl start user@UID.service`.
4. Check `systemctl status pipewireaortc-isolation.service` and read
   `/sys/fs/cgroup/pipewireaortc.slice/cpuset.cpus.partition` and
   `cpuset.cpus.effective` in the same directory. Expect `isolated` and the
   site mask. Confirm that `systemctl show -p ControlGroup user@UID.service`
   places the manager under this slice.

The slice restricts eligible CPUs. The small system service promotes it to an
exclusive partition with load balancing disabled, checks readback and returns
it to `member` when the last dependent unit stops. A private marker lets
systemd undo a partial claim on failed startup without releasing a
pre-existing reservation. The RTC and graph owners
continue to run unprivileged with their normal systemd user units. No sudo,
CPU polling or cgroup mutation runs in the frame loop. The partition does
not disable interrupts or reserve memory bandwidth. See the
[systemd CPU controls](https://www.freedesktop.org/software/systemd/man/257/systemd.resource-control.html)
and [Linux partition rules](https://docs.kernel.org/6.12/admin-guide/cgroup-v2.html#cpuset).

For rollback, shut down the RTC normally, stop its dedicated user manager
and confirm that the reservation has gone from
`/sys/fs/cgroup/cpuset.cpus.isolated`. Remove the site files, reload systemd
and redeploy the ordinary profile before restarting. Stopping the isolation
service while the manager is active also stops its dependents.

## Require isolation during admission

Add `isolated-cpus` to each required process that must prove isolation in
the host profile. It names the full reserved partition. The process's
`cpus` can be narrower. For example, for a graph with an owner-configured
polling worker on CPU 6 and a native loop on 7, the host fragment could be

```yaml
scheduling:
  processes:
    graph:
      isolated-cpus: [6, 7]
      cpus: [6, 7]
      leader-cpu: 7
      cuda-worker-cpu: 6
      rt-priority: 20
      data-loops:
        rtc-data-loop: [7]
```

Select the declared role and native loop name for the application. Set
`cuda-worker-cpu` on the native FGN host (the `rtc` placement) or on the
Julia graph owner that prepares a dedicated Agent runner. The generated
owner service sets `FILTERGRAPH_CUDA_WORKER_CPU` before startup. The owner
checks its own affinity and the RTC independently checks for one ordinary
thread pinned to this CPU. Reserve that CPU for the worker within the
owner. Do not select it for another loop or helper. Omit the field on
synchronous and progressive graphs without a polling worker. This setting
can also be used without an isolated partition. To split a worker and loop across
two cores with sibling pairs 6–7 and 8–9, reserve 6–9 in systemd, set
`isolated-cpus: [6, 7, 8, 9]`, assign the worker to 8, include it in
`cpus` and update `cuda-worker-cpu`. Re-export and reinstall the profile.

Before publishing Ready, placement verification follows the process's
unified cgroup to its partition, compares the effective mask with the
requested reservation, checks the kernel isolation mask and verifies
online SMT siblings. The launch record includes the observed cgroup,
partition and CPUs under `placement_snapshot` for the opted-in process.
An absent, invalid or incomplete reservation fails admission. This is a
startup check and does not continuously monitor hotplug or administrator
changes. Re-admit the session after any change to CPU topology or policy.

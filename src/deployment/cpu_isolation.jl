# A user manager may have no delegated cpuset controller. Walk up to the actual
# partition and check the process envelope at every enabled level.
function isolated_partition(
    group, envelope, requested; cgroups = "/sys/fs/cgroup", cpus = "/sys/devices/system/cpu"
)
    reserved = cpu_set(requested)
    envelope ⊆ reserved || fail("CPU partition excludes part of the process envelope")
    isabspath(group) && normpath(group) == group ||
        fail("invalid unified cgroup path for CPU isolation")
    current = group
    while current != "/"
        directory = joinpath(cgroups, chop(current; head = 1, tail = 0))
        isdir(directory) || fail("missing CPU cgroup $current")
        partition = joinpath(directory, "cpuset.cpus.partition")
        if isfile(partition)
            mode = strip(read(partition, String))
            path = joinpath(directory, "cpuset.cpus.effective")
            effective = cpus_from_list(read(path, String))
            envelope ⊆ effective ||
                fail("cgroup $current excludes part of the process envelope")
            if mode == "isolated"
                Set(effective) == reserved ||
                    fail("partition CPUs $effective differ from requested $requested")
                verify_isolated_cores(reserved, cgroups, cpus)
                return current
            end
            mode == "member" || fail("unexpected CPU partition state $mode at $current")
        end
        current = dirname(current)
    end
    fail("no isolated partition for cgroup $group")
end

function verify_isolated_cores(reserved, cgroups, cpus)
    mask = strip(read(joinpath(cgroups, "cpuset.cpus.isolated"), String))
    !isempty(mask) && reserved ⊆ cpus_from_list(mask) ||
        fail("kernel isolated CPU mask does not cover the reservation")
    for cpu in reserved
        path = joinpath(cpus, "cpu$cpu", "topology", "thread_siblings_list")
        siblings = cpus_from_list(read(path, String))
        cpu in siblings && siblings ⊆ reserved ||
            fail("CPU $cpu has SMT siblings outside the reservation")
    end
    return nothing
end

function isolation_snapshot(pid, envelope, contract)
    haskey(contract, "isolated-cpus") || return nothing
    entries = filter(line -> startswith(line, "0::/"), readlines("/proc/$pid/cgroup"))
    length(entries) == 1 || fail("expected one unified cgroup for process $pid")
    group = chop(only(entries); head = 3, tail = 0)
    requested = contract["isolated-cpus"]
    partition = isolated_partition(group, envelope, requested)
    return Dict("cgroup" => group, "partition" => partition, "cpus" => sort(requested))
end

// The rules of the scaler that need no state: how many VMs CI demand asks for, and which
// runners the sweep of dead runners removes. scaler-check/ runs the cases of
// scaler-check/cases.json against this file.

public static class ScalerRules
{
    /// <summary>VMs for <paramref name="demand"/> queued or running CI jobs: one VM for each <paramref name="jobsPerVm"/> jobs, at most <paramref name="ciMaxVms"/>.</summary>
    public static int CiTier(int demand, int jobsPerVm, int ciMaxVms)
    {
        if (demand <= 0) return 0;
        var perVm = Math.Max(1, jobsPerVm);
        return Math.Max(0, Math.Min(ciMaxVms, (demand + perVm - 1) / perVm));
    }

    /// <summary>The CI_MAX_VMS setting: MAX_VMS when it is empty, and never more than MAX_VMS or less than 0.</summary>
    public static int CiMaxVms(string? setting, int maxVms) =>
        string.IsNullOrWhiteSpace(setting) ? maxVms : Math.Clamp(int.Parse(setting.Trim()), 0, maxVms);

    /// <summary>
    /// The runners of the fleet the sweep removes, at most <paramref name="max"/>. A runner is removed only when it
    /// carries a label of the fleet, is offline, is not busy, and its VM is not alive; then either the name says
    /// which VM it ran on and that VM is gone, or it has been offline for <paramref name="offlineLimit"/> or more.
    /// A runner of a live VM is removed only when the VM has a newer registration: between two jobs the runner of a
    /// VM is offline for a moment while the VM asks for the next one.
    /// </summary>
    public static IReadOnlyList<SweepRemoval> DeadRunners(IEnumerable<RunnerRecord> runners, IReadOnlyCollection<string> fleetLabels,
                                                          IReadOnlyCollection<string> liveVmPrefixes,
                                                          IReadOnlyDictionary<long, DateTimeOffset> offlineSince,
                                                          DateTimeOffset now, TimeSpan offlineLimit, int max)
    {
        var removals = new List<SweepRemoval>();
        if (max < 1) return removals;
        var all = runners.ToList();
        foreach (var r in all)
        {
            if (removals.Count >= max) break;
            if (r.Status != "offline" || r.Busy) continue;
            if (!r.Labels.Any(fleetLabels.Contains)) continue;
            if (liveVmPrefixes.FirstOrDefault(p => r.Name.StartsWith(p, StringComparison.Ordinal)) is { } prefix)
            {
                // The VM is alive. Only a registration it has already replaced with a newer one is dead.
                var time = RegistrationTime(r.Name);
                if (time >= 0 && all.Any(o => o.Id != r.Id && o.Name.StartsWith(prefix, StringComparison.Ordinal) && RegistrationTime(o.Name) > time))
                    removals.Add(new(r.Id, r.Name, "replaced by a newer registration of its VM"));
                continue;
            }
            if (IsVmRunnerName(r.Name))
            {
                removals.Add(new(r.Id, r.Name, "its VM no longer exists"));
            }
            else if (offlineSince.TryGetValue(r.Id, out var since) && now - since >= offlineLimit)
            {
                removals.Add(new(r.Id, r.Name, $"offline for {(int)(now - since).TotalMinutes} minutes"));
            }
        }
        return removals;
    }

    /// <summary>
    /// How many workflow leases agent sessions may hold. While CI jobs are queued, CI keeps
    /// max(RESERVED_CI_VMS, its tier) VMs, its tier being one VM for each CI_JOBS_PER_VM queued jobs
    /// up to CI_MAX_VMS, and agent sessions get the rest of MAX_VMS, but never less than
    /// <paramref name="minAgentVms"/>. A CI burst never blocks agent runs for good: once the oldest
    /// queued agent run has waited <paramref name="agentWaitLimit"/>, agents may use every VM again.
    /// With no CI queued, agents may use every VM. Leases already held are never taken away: this
    /// caps new claims only.
    /// </summary>
    public static int AgentCap(int maxVms, int reservedCiVms, int ciDemand, int jobsPerVm, int ciMaxVms,
                               int minAgentVms, TimeSpan oldestAgentWait, TimeSpan agentWaitLimit)
    {
        if (ciDemand <= 0 || oldestAgentWait >= agentWaitLimit) return maxVms;
        var ciShare = Math.Min(maxVms, Math.Max(reservedCiVms, CiTier(ciDemand, jobsPerVm, ciMaxVms)));
        var floor = Math.Clamp(minAgentVms, 0, maxVms);
        return Math.Max(floor, maxVms - ciShare);
    }

    /// <summary>The AGENT_MIN_VMS setting: a fifth of MAX_VMS (at least 1) when empty, and never more than MAX_VMS or less than 0.</summary>
    public static int AgentMinVms(string? setting, int maxVms) =>
        string.IsNullOrWhiteSpace(setting) ? Math.Min(maxVms, Math.Max(1, maxVms / 5)) : Math.Clamp(int.Parse(setting.Trim()), 0, maxVms);

    /// <summary>
    /// The run to lease next: the oldest queued run (the lowest run id; GitHub numbers runs in
    /// order) that has no lease, so a newer run never passes an older one. Null when there is none.
    /// </summary>
    public static long? OldestUnleasedRun(IEnumerable<long> queuedRunIds, IReadOnlyCollection<long> leasedRunIds)
    {
        long? oldest = null;
        foreach (var id in queuedRunIds)
            if (!leasedRunIds.Contains(id) && (oldest is null || id < oldest)) oldest = id;
        return oldest;
    }

    /// <summary>
    /// The run statuses the poll for missed jobs lists. A run whose first job has run stays
    /// "queued" or turns "in_progress" while a later job waits for its runner, so both are listed.
    /// </summary>
    public static readonly string[] PolledRunStatuses = ["queued", "in_progress"];

    /// <summary>
    /// What a VM that holds a lease gets when it asks for work. A run GitHub reports completed is
    /// released at once, even when the ledger still lists a queued job of it (a lost webhook): no
    /// runner is minted for a job that will never come. Otherwise a queued job of the run is served,
    /// a running one is waited for, and the lease is kept for <paramref name="grace"/> after the last
    /// job it served, for the next job of the run, then released.
    /// </summary>
    public static LeaseStep LeaseAction(bool jobQueued, bool jobRunning, TimeSpan sinceLastServed, TimeSpan grace, string? runStatus)
    {
        if (runStatus == "completed") return LeaseStep.Release;
        if (jobQueued) return LeaseStep.Serve;
        if (jobRunning) return LeaseStep.Hold;
        return sinceLastServed < grace ? LeaseStep.Hold : LeaseStep.Release;
    }

    /// <summary>
    /// The registrations of one VM that are not running a job. A VM asks for a new runner only once
    /// its previous runner process has exited or been killed, so these are dead, and they are removed
    /// before a new one is minted: one VM, one registration, so one lease never holds two.
    /// </summary>
    public static IReadOnlyList<RunnerRecord> SupersededRegistrations(IEnumerable<RunnerRecord> runners, string vmPrefix) =>
        runners.Where(r => r.Name.StartsWith(vmPrefix, StringComparison.Ordinal) && !r.Busy).ToList();

    /// <summary>
    /// Why a running VM is dead and is deleted, or null when it is not. A VM whose runner is busy or
    /// online is never dead. A VM is dead when it has sent no heartbeat for <paramref name="bootGrace"/>
    /// since the scaler first saw it, when its heartbeat went stale, or when it has been starting a
    /// runner for longer than <paramref name="startLimit"/> (the job loop gives up after
    /// RUNNER_START_TIMEOUT, so a VM still starting long after that is stuck).
    /// </summary>
    public static string? DeadVm(bool runnerOnline, bool runnerBusy, TimeSpan seenFor, TimeSpan? sinceHeartbeat, string? state,
                                 TimeSpan stateFor, TimeSpan heartbeatStale, TimeSpan bootGrace, TimeSpan startLimit)
    {
        if (runnerBusy || runnerOnline) return null;
        if (sinceHeartbeat is null) return seenFor > bootGrace ? "no heartbeat since it booted" : null;
        if (sinceHeartbeat > heartbeatStale) return "heartbeat stale, no runner";
        if (state == "runner-starting" && stateFor > startLimit) return "no live runner past the start timeout";
        return null;
    }

    /// <summary>The time in a runner name the scaler gives ("i12-1700000000"), or -1.</summary>
    public static long RegistrationTime(string name)
    {
        var dash = name.IndexOf('-');
        return dash > 0 && long.TryParse(name.AsSpan(dash + 1), out var t) ? t : -1;
    }

    /// <summary>A runner name the scaler gives: "i" or "a", the VM instance id, a dash.</summary>
    public static bool IsVmRunnerName(string name)
    {
        if (name.Length < 3 || (name[0] != 'i' && name[0] != 'a')) return false;
        var dash = name.IndexOf('-');
        return dash > 1 && name.AsSpan(1, dash - 1).ToArray().All(char.IsAsciiDigit);
    }
}

/// <summary>A runner of the organization, as the GitHub runners list gives it.</summary>
public sealed record RunnerRecord(long Id, string Name, string Status, bool Busy, IReadOnlyCollection<string> Labels);

/// <summary>A runner the sweep removes, and why.</summary>
public sealed record SweepRemoval(long Id, string Name, string Reason);

/// <summary>What a VM that holds a lease gets when it asks for work.</summary>
public enum LeaseStep { Serve, Hold, Release }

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
    /// A runner whose name starts with the prefix of a live VM is never removed: between two jobs the runner of a
    /// VM is offline for a moment while the VM asks for the next one.
    /// </summary>
    public static IReadOnlyList<SweepRemoval> DeadRunners(IEnumerable<RunnerRecord> runners, IReadOnlyCollection<string> fleetLabels,
                                                          IReadOnlyCollection<string> liveVmPrefixes,
                                                          IReadOnlyDictionary<long, DateTimeOffset> offlineSince,
                                                          DateTimeOffset now, TimeSpan offlineLimit, int max)
    {
        var removals = new List<SweepRemoval>();
        if (max < 1) return removals;
        foreach (var r in runners)
        {
            if (removals.Count >= max) break;
            if (r.Status != "offline" || r.Busy) continue;
            if (!r.Labels.Any(fleetLabels.Contains)) continue;
            if (liveVmPrefixes.Any(p => r.Name.StartsWith(p, StringComparison.Ordinal))) continue;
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

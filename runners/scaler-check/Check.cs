// Runs the cases of cases.json against ScalerRules.cs of the scaler. Prints one line for each failure and
// exits 1 when any case fails. Usage: dotnet run -- <path of cases.json>
using System.Text.Json.Nodes;

var cases = JsonNode.Parse(File.ReadAllText(args[0]))!;
var failures = 0;
var passed = 0;
void Check(bool ok, string what)
{
    if (ok) { passed++; return; }
    failures++;
    Console.WriteLine($"FAIL {what}");
}

var fleetLabels = cases["sweepLabels"]!.AsArray().Select(l => l!.GetValue<string>()).ToArray();
var now = DateTimeOffset.Parse("2026-01-01T12:00:00Z");
foreach (var c in cases["sweep"]!.AsArray())
{
    var runners = new List<RunnerRecord>();
    var since = new Dictionary<long, DateTimeOffset>();
    foreach (var r in c!["runners"]!.AsArray())
    {
        var id = r!["id"]!.GetValue<long>();
        runners.Add(new RunnerRecord(id, r["name"]!.GetValue<string>(), r["status"]!.GetValue<string>(), r["busy"]!.GetValue<bool>(),
                                     r["labels"]!.AsArray().Select(l => l!.GetValue<string>()).ToList()));
        if (r["offlineMinutes"] is { } m) since[id] = now.AddMinutes(-m.GetValue<int>());
    }
    var live = c["live"]!.AsArray().Select(l => l!.GetValue<string>()).ToList();
    var got = ScalerRules.DeadRunners(runners, fleetLabels, live, since, now, TimeSpan.FromMinutes(c["limit"]!.GetValue<int>()), c["max"]!.GetValue<int>())
                     .Select(x => x.Id).ToList();
    var want = c["expect"]!.AsArray().Select(x => x!.GetValue<long>()).ToList();
    Check(got.SequenceEqual(want), $"sweep: {c["why"]}: got [{string.Join(",", got)}], want [{string.Join(",", want)}]");
}
foreach (var c in cases["ciTier"]!.AsArray())
{
    var got = ScalerRules.CiTier(c!["demand"]!.GetValue<int>(), c["perVm"]!.GetValue<int>(), c["ciMax"]!.GetValue<int>());
    Check(got == c["expect"]!.GetValue<int>(), $"ciTier: {c["why"]}: got {got}");
}
foreach (var c in cases["ciMaxVms"]!.AsArray())
{
    var got = ScalerRules.CiMaxVms(c!["setting"]?.GetValue<string>(), c["max"]!.GetValue<int>());
    Check(got == c["expect"]!.GetValue<int>(), $"ciMaxVms: {c["why"]}: got {got}");
}
foreach (var c in cases["agentCap"]!.AsArray())
{
    var got = ScalerRules.AgentCap(c!["max"]!.GetValue<int>(), c["reserved"]!.GetValue<int>(), c["ci"]!.GetValue<int>(), c["perVm"]!.GetValue<int>(), c["ciMax"]!.GetValue<int>(),
                               c["minAgent"]!.GetValue<int>(), TimeSpan.FromMinutes(c["wait"]!.GetValue<int>()), TimeSpan.FromMinutes(c["waitLimit"]!.GetValue<int>()));
    Check(got == c["expect"]!.GetValue<int>(), $"agentCap: {c["why"]}: got {got}");
}
foreach (var c in cases["leaseAction"]!.AsArray())
{
    var got = ScalerRules.LeaseAction(c!["queued"]!.GetValue<bool>(), c["running"]!.GetValue<bool>(), TimeSpan.FromMinutes(c["since"]!.GetValue<int>()),
                                    TimeSpan.FromMinutes(c["grace"]!.GetValue<int>()), c["run"]?.GetValue<string>()).ToString();
    Check(got == c["expect"]!.GetValue<string>(), $"leaseAction: {c["why"]}: got {got}");
}
foreach (var c in cases["superseded"]!.AsArray())
{
    var regs = c!["runners"]!.AsArray().Select(r => new RunnerRecord(r!["id"]!.GetValue<long>(), r["name"]!.GetValue<string>(), r["status"]!.GetValue<string>(),
                                                                       r["busy"]!.GetValue<bool>(), r["labels"]!.AsArray().Select(l => l!.GetValue<string>()).ToList()));
    var got = ScalerRules.SupersededRegistrations(regs, c["prefix"]!.GetValue<string>()).Select(r => r.Id).ToList();
    var want = c["expect"]!.AsArray().Select(x => x!.GetValue<long>()).ToList();
    Check(got.SequenceEqual(want), $"superseded: {c["why"]}: got [{string.Join(",", got)}]");
}
foreach (var c in cases["deadVm"]!.AsArray())
{
    TimeSpan? M(string k) => c![k] is null ? null : TimeSpan.FromMinutes(c[k]!.GetValue<int>());
    var got = ScalerRules.DeadVm(c!["online"]!.GetValue<bool>(), c["busy"]!.GetValue<bool>(), M("seen")!.Value,
                         M("contact"), M("jit"), c["runnerSeen"]!.GetValue<bool>(),
                         TimeSpan.FromMinutes(10), TimeSpan.FromMinutes(5));
    var want = c["expect"]?.GetValue<string>();
    Check(got == want, $"deadVm: {c["why"]}: got {got ?? "null"}");
}
foreach (var c in cases["capacityTarget"]!.AsArray())
{
    var got = ScalerRules.CapacityTarget(c!["capacity"]!.GetValue<int>(), c["desired"]!.GetValue<int>(), c["max"]!.GetValue<int>());
    Check(got == c["expect"]?.GetValue<int>(), $"capacityTarget: {c["why"]}: got {got?.ToString() ?? "null"}");
}
foreach (var c in cases["armBackoff"]!.AsArray())
{
    var got = ScalerRules.ArmBackoff(c!["retryAfter"]?.GetValue<string>());
    Check(got == TimeSpan.FromSeconds(c["expect"]!.GetValue<int>()), $"armBackoff: {c["why"]}: got {got}");
}
foreach (var c in cases["stuckCreating"]!.AsArray())
{
    var got = ScalerRules.StuckCreating(c!["state"]!.GetValue<string>(), TimeSpan.FromMinutes(c["for"]!.GetValue<int>()), TimeSpan.FromMinutes(10));
    Check(got == c["expect"]!.GetValue<bool>(), $"stuckCreating: {c["why"]}: got {got}");
}
// The job loop's state file, written as set_state writes it, read back as heartbeat.sh reads it.
{
    var initPath = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(args[0]))!, "..", "cloud-init.yaml");
    var init = File.ReadAllText(initPath);
    var w = System.Text.RegularExpressions.Regex.Match(init, @"printf '(state=[^']*)' ""\$1"" ""\$GEN"" > ""\$STATE_FILE""");
    Check(w.Success, "cloud-init: set_state writes the state file with printf");
    var fmt = w.Groups[1].Value;
    var first = fmt.IndexOf("%s", StringComparison.Ordinal);
    fmt = fmt[..first] + "runner-running" + fmt[(first + 2)..];
    var second = fmt.IndexOf("%s", StringComparison.Ordinal);
    var file = (fmt[..second] + "42" + fmt[(second + 2)..]).Replace("\\n", "\n");
    string? Read(string key)
    {
        Check(init.Contains($"{key}=$(sed -n 's/^{key}=//p' \"$STATE_FILE\""), $"cloud-init: heartbeat.sh reads {key} with ^{key}=");
        return file.Split('\n').FirstOrDefault(l => l.StartsWith(key + "="))?[(key.Length + 1)..];
    }
    Check(Read("state") == "runner-running", $"cloud-init: the heartbeat reads the state alone, got {Read("state")}");
    Check(Read("gen") == "42", $"cloud-init: the heartbeat reads the generation, got {Read("gen") ?? "nothing"}");
}
foreach (var c in cases["rollNow"]!.AsArray())
{
    var got = ScalerRules.RollNow(c!["on"]!.GetValue<bool>(), c["latest"]!.GetValue<bool>(), c["leased"]!.GetValue<bool>(),
                          c["notReady"]!.GetValue<int>(), c["newSilent"]!.GetValue<int>(),
                          TimeSpan.FromMinutes(c["since"]!.GetValue<int>()), TimeSpan.FromMinutes(3));
    Check(got == c["expect"]!.GetValue<bool>(), $"rollNow: {c["why"]}: got {got}");
}
foreach (var c in cases["vmOfRunner"]!.AsArray())
{
    var got = ScalerRules.VmOfRunner(c!["name"]?.GetValue<string>());
    Check(got == c["expect"]?.GetValue<string>(), $"vmOfRunner: {c["why"]}: got {got ?? "null"}");
}
foreach (var c in cases["agentMinVms"]!.AsArray())
{
    var got = ScalerRules.AgentMinVms(c!["setting"]?.GetValue<string>(), c["max"]!.GetValue<int>());
    Check(got == c["expect"]!.GetValue<int>(), $"agentMinVms: {c["why"]}: got {got}");
}
foreach (var c in cases["oldestRun"]!.AsArray())
{
    var got = ScalerRules.OldestUnleasedRun(c!["queued"]!.AsArray().Select(x => x!.GetValue<long>()), c["leased"]!.AsArray().Select(x => x!.GetValue<long>()).ToList());
    var want = c["expect"]?.GetValue<long>();
    Check(got == want, $"oldestRun: {c["why"]}: got {got?.ToString() ?? "null"}");
}
Check(ScalerRules.PolledRunStatuses.Contains("queued") && ScalerRules.PolledRunStatuses.Contains("in_progress"), "the poll lists queued and in-progress runs");
Console.WriteLine($"scaler rules: {passed} passed, {failures} failed");
return failures == 0 ? 0 : 1;

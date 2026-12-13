# Runner platform

Ephemeral GitHub Actions runners for the `agents-arc` label on Azure VM Scale Sets,
scaled by a small .NET app instead of workflows. Cost beats latency by design.

## Topology

```
GitHub org webhook (workflow_job) ──► agentrunner-scaler-01 (App Service, .NET)
                                            │  policy + ledger
                                            ▼
                              agentrunner-vmss-01 (VMSS, Uniform, D4ads_v5,
                              ephemeral OS disk, public IP per VM, capacity 0 at rest)
                                            │  cloud-init: one job at a time, reused
                                            ▼
                              VM asks /vm/jit ► runs a job ► resets state ► asks again
                              ► idle 5 min ► /vm/done ► deleted
```

Everything lives in `agentrunner-pro-rg-01`, which also hosts AgentMemory
(`agentmemory-pro-01`) and the shared B1 plan (`agentmemory-plan-01`) the scaler
app rides on for free.

## Scaling policy (hard rules)

| Demand (queued + running `agents-arc` jobs) | VMs |
|---|---|
| 0 | 0 |
| 1–4 | at most 1 |
| 5–8 | at most 2 |
| … one more per `CI_JOBS_PER_VM` (default 4, live 2) | at most `CI_MAX_VMS` (default `MAX_VMS`) |

- `MAX_VMS` (app setting, default 6) is the hard ceiling, clamped at every capacity
  write and re-verified after each one; a watchdog forces capacity back down if it
  ever reads more.
- Queued CI/Deploy jobs get one VM per `CI_JOBS_PER_VM` (app setting, default 4), at
  most `CI_MAX_VMS` VMs for CI (app setting, default `MAX_VMS`, never more than it; it
  used to be a fixed 6). Lowering `CI_JOBS_PER_VM` shortens CI queues at the cost of more VMs.
- Dead runners are removed. Each reconcile pass (every 5 minutes) removes, from the org, a
  runner with the CI or agent label that is offline and not busy, when its VM no longer
  exists or when it has been offline for `RUNNER_SWEEP_OFFLINE_MINUTES` (default 15). It
  never removes a busy runner or one whose VM is alive, removes nothing when the runners
  or the VMs cannot be read, and removes at most `RUNNER_SWEEP_MAX` per pass (default 10;
  0 turns it off). Each removal is logged with the runner's name, id and reason.
  `GH_PAT`'s "Self-hosted runners: rw" grant allows the removal.
- One VM, one runner. Before a VM gets a new runner, its registrations that are not running
  a job are removed, so a workflow run's lease never holds two registrations.
- A lease ends with its run. A VM whose run GitHub reports completed (read from the run,
  cached a minute) is released at once, and the run's stale queued entries are dropped;
  otherwise the lease is kept 10 minutes after the last job it served.
- Dead VMs are replaced. A running VM whose runner is neither busy nor online is deleted
  (and its lease released) when it sent no heartbeat 10 minutes after the scaler first saw
  it, when its heartbeat is stale, or when it has been starting a runner for over 5 minutes.
- While CI jobs are queued, agent sessions take new leases only up to `MAX_VMS` minus the CI
  share, `max(RESERVED_CI_VMS, ceil(queued / CI_JOBS_PER_VM))` up to `CI_MAX_VMS`. Leases
  already held are never taken away.
  Agents always keep at least `AGENT_MIN_VMS` (default a fifth of `MAX_VMS`, at least 1),
  and once the oldest queued agent run has waited `AGENT_WAIT_MINUTES` (default 15) they may
  use every VM again, so a CI burst never starves agent runs.
- Oldest first: a free VM leases the oldest queued run, so a newer run never passes an older one.
- One capacity write per change: the scaler sets the VMSS capacity only when it is below the
  target (the capacity already counts instances being created). Job events fold into one
  evaluation every 15 s, Azure reads are kept 15 s, and after a 429 no write goes out until
  Retry-After has passed. Writing on every event got the subscription throttled.
- A VM is dead only after 10 minutes with no contact (a heartbeat, a request for work, or its
  runner seen online or named by a job event), or when a runner it was given 5 minutes ago never
  came up. A busy or online runner always keeps its VM. An instance still Creating or Updating
  after 10 minutes is deleted and replaced.
- Roll to the latest model: a VM on an older model that asks for work and holds no lease is
  retired (409), one at a time, only when no instance is being created, updated or deleted, every
  VM on the latest model has checked in, and the last roll was 3 or more minutes ago. A VM asking
  for work has no job, so no job is lost. `ROLL_TO_LATEST=false` turns it off. The model itself
  (cloud-init and boot diagnostics) is set by the dispatch-only `vmss-model.yml`
  (confirm `update-vmss-model`).
- Every reconcile pass lists the queued and in-progress runs of the watched repos (3 pages of
  100 each) and adds any queued fleet job the ledger is missing, so a missed webhook never
  orphans a run.
- Jobs beyond capacity wait in the GitHub queue on purpose.
- The scaler never deletes a VM whose runner GitHub reports busy, and deletes nothing
  while the runner list cannot be read. Scale-down deletes chosen VMs the scaler last
  heard idle, instead of lowering capacity and letting Azure pick one (which could be
  the VM running a job). Only the VM itself (`/vm/done`) or a `Failed` instance skips
  the check.
- One VM runs **one job at a time** on its own local Docker Engine; two agentic
  workflows never share a VM. A VM serves **consecutive** jobs rather than one, and
  resets Docker state between them, then retires after 5 minutes idle (2 minutes if
  it never got work), 20 jobs, or 85% disk.
- Why reuse: gh-aw locks split a run into many stages of a few seconds each, while a
  VM needs about three minutes to boot. Measured on 2026-08-28, one VM per stage put
  roughly 78% of billed time into booting (14 VMs, ~12 min of real work across ~45 min
  of VM life) and added that wait to every stage. Each JIT registration is still
  single-use and ephemeral; only the host is reused.
- Demand comes from the org webhook (`workflow_job` + `workflow_run` events,
  label-filtered, private repos only), persisted as a job ledger in the app's
  `/home`. Missed webhooks self-heal: entries expire (queued 24h, in_progress 8h)
  and three fruitless VM boots with no job activity clear stale queued entries.
- Workflow affinity: an agent run carries `agents-aw` +
  `affinity-<repo_id>-<run_id>-<run_attempt>`, so the scaler pins the whole run
  to one VM. It claims a lease on `/vm/jit` and releases it on `/vm/done` or the
  `workflow_run` completed event; a 5-minute sweep frees orphaned leases.

## Cost

- VM compute: $0 at rest; ~$0.23/h per running VM (D4ads_v5, ephemeral OS disk =
  no disk cost). On D2ads_v5 the fleet cost about $300/mo; 4 vCPU and 16 GiB roughly double
  that, for builds and tests that no longer saturate two cores.
- Scaler app: $0 extra (shares the existing AgentMemory B1 plan, ~$13/mo total).
- Public IPs: billed only while a VM exists, ≈ $6/mo worst case.
- **Worst case ≈ $187/mo, under the $200 target. Normal expected: $10–25/mo.**
- Budget `runner-platform-200` on the resource group emails the platform owner
  at 80% actual, 100% actual, 100% forecast.

## The scaler app (`runners/scaler-app`)

.NET 10 minimal API, no external packages. Deployed as `agentrunner-scaler-01`.
The rules that need no state (the CI tier, the sweep of dead runners) are in
`ScalerRules.cs`; `runners/scaler-check` runs the cases of its `cases.json` against it
(`dotnet run --project runners/scaler-check -- runners/scaler-check/cases.json`), and
`build-scaler.yml` runs that check before it publishes.

| Endpoint | Auth | Purpose |
|---|---|---|
| `POST /github` | webhook HMAC | workflow_job + workflow_run events update the ledger, trigger evaluate |
| `POST /vm/jit` | VM bearer token | live instance asks for work: 200 = JIT follows, 202 = hold (its run has nothing queued yet), 204 = idle, 409 = it lost the lease |
| `POST /vm/heartbeat` | VM bearer token | independent liveness + phase (`requesting-jit`, `runner-running`, `resetting`, `idle`, ...) |
| `POST /vm/done` | VM bearer token | instance reports finished (optionally `unhealthy`); app releases its lease and deletes it |
| `GET /status` | VM bearer token | demand, capacity, instances, leases, per-VM heartbeat state, ledger |
| `GET /healthz` | none | liveness |

App settings:

| Setting | Meaning |
|---|---|
| `GH_PAT` | fine-grained PAT: org "Self-hosted runners: rw" + Actions read (expires 2027-08-29) |
| `GH_ORG`, `AZ_SUBSCRIPTION`, `AZ_RG`, `AZ_VMSS` | org and Azure targets |
| `WEBHOOK_SECRET`, `VM_TOKEN` | webhook HMAC and VM bearer token |
| `RUNNER_LABEL` | CI/Deploy base label (default `agents-arc`) |
| `AGENT_RUNNER_LABEL` | agent base label (default `agents-aw`) |
| `RESERVED_CI_VMS` | VMs held back for CI while CI is queued (default 0; live 2) |
| `MAX_VMS` | hard fleet ceiling (default 6; live 10) |
| `CI_JOBS_PER_VM` | queued CI/Deploy jobs per VM (default 4; live 2) |
| `CI_MAX_VMS` | most VMs CI demand alone asks for (default `MAX_VMS`, never more than it) |
| `AGENT_MIN_VMS` | fewest leases agents keep while CI is queued (default a fifth of `MAX_VMS`, at least 1) |
| `AGENT_WAIT_MINUTES` | after this wait of the oldest agent run, agents may use every VM (default 15) |
| `RUNNER_SWEEP_OFFLINE_MINUTES` | minutes offline before the sweep removes a fleet runner whose VM it cannot match (default 15) |
| `RUNNER_SWEEP_MAX` | most runners one sweep removes (default 10; 0 turns the sweep off) |
| `WATCH_REPOS` | Repos polled each sweep as a safety net for a missed queued webhook. Empty discovers every private repo of the org with a push in the last 14 days, newest first, cached 30 minutes; a comma-separated list overrides it. |
| `RUNNER_GROUP_ID` | GitHub runner group for minted runners |
| `GH_REPO` | Optional. A bare repository name switches the scaler to repo-level runners on `GH_ORG/GH_REPO` (no org admin or runner group needed; set `RUNNER_GROUP_ID=1`). Empty keeps org-level |

Azure access uses the app's system-assigned managed identity (Virtual Machine
Contributor on the RG).

### Worker lifecycle and robustness

A VM runs one job at a time and reuses itself until the queue stays empty. Every step
that could block is bounded and an independent process reports liveness, so a wedged
Docker daemon can never leave a VM holding a lease forever (an overnight incident).

- **Affinity leases.** A run whose jobs carry `agents-aw` +
  `affinity-<repo>-<run>-<attempt>` is pinned to one VM: the scaler claims a lease on
  `/vm/jit`, mints the runner with that label, and releases the lease on `/vm/done` or the
  `workflow_run` completed event. A **fencing token** (`X-Lease-Generation`) is returned
  and must be echoed; a stale generation gets 409, so a VM that lost its lease to another
  cannot serve the run.
- **CI reserve.** While any CI job is queued, agent leases are capped at
  `MAX_VMS - RESERVED_CI_VMS` and the held VMs serve CI only, so CI never queues behind a
  long agent run. With no CI queued the cap is `MAX_VMS` (nothing sits idle).
- **`job.sh` timeouts.** Every external command goes through `run_with_timeout`; `run.sh`
  is bounded in two phases (waiting for a job to be assigned vs running it); `reset_state`
  restarts a wedged Docker once and otherwise retires the VM as `unhealthy`.
- **Heartbeat.** `runner-heartbeat.service` (independent of the job loop) POSTs
  `/vm/heartbeat` every 30s with the phase from `/run/runner.state`. A VM with no runner
  and a stale heartbeat, or stuck in `resetting` past its deadline, is deleted — a VM we
  no longer trust as owner we no longer trust as worker.
- **Ledger self-healing.** Each sweep reconciles every ledger entry against GitHub (drop
  `completed`/`gone`, fix `queued`↔`in_progress`) and polls the watched repos for queued jobs
  whose webhook was lost, so a scaler restart cannot strand a run.

Deploy an update:

```bash
cd runners/scaler-app
dotnet publish -c Release -o out && cd out && python -c "import shutil; shutil.make_archive('../scaler','zip','.')"
az webapp deploy -g agentrunner-pro-rg-01 -n agentrunner-scaler-01 --src-path ../scaler.zip --type zip
```

## Pre-baked image (performance)

Before the pre-baked image, every VM boot ran a full provisioning cycle `apt-get
install docker-ce gh azure-cli`, downloading the actions runner binary, trivy, and
creating the runner user. That cost **~3 minutes per cold boot**. On 2026-08-28,
measured across 14 VMs, roughly 78% of billed time was spent booting.

The pre-baked image solves this: all system packages, the actions runner, and every
global CLI tool from `opencode-ci.md` (ripgrep, RTK, agentmemory, codegraph,
OpenSpec, .NET SDK, pnpm) are baked into an Azure Compute Gallery image by Packer.
A VM booted from this image skips straight to runtime setup swap, token, service
start cutting create-to-ready from **~2.5 min to ~80s** (measured, 2 runs: baseline
136/164s vs pre-baked 83/81s).

The image also carries what every job used to download or work around:

- **Docker images**, pulled at bake time and pinned in `versions.env`: the gh-aw sandbox
  images (`GH_AW_IMAGES`, for the gh-aw version in `GH_AW_VERSION`), SQL Server for
  Testcontainers (`MSSQL_IMAGE`) and the Playwright container
  (`mcr.microsoft.com/playwright:v$PLAYWRIGHT_VERSION-noble`). `reset_state` in
  `cloud-init.yaml` prunes containers, volumes and networks between jobs but never images,
  so they stay warm for every job a VM serves. A consumer only gets the warm copy when it
  references the exact same tag; `mssql/server:2022-latest` is not one of them.
- **Chromium's system libraries**, installed with `playwright install-deps chromium` as root.
  Jobs run as `runner` with no passwordless sudo, so `--with-deps` cannot run at job time;
  with the libraries baked, `playwright install chromium` alone is enough to launch it.

CI (`Runner image pins`) compiles the workers with `GH_AW_VERSION` and fails when the images
they pull differ from `GH_AW_IMAGES`, so a gh-aw bump cannot leave the image stale.

### Build the image

```bash
cd runners

# 1. Create the gallery + image definition (one-time)
az deployment group create -g agentrunner-pro-rg-01 -f gallery.bicep

# 2. Authenticate Packer (service principal with Contributor on the RG)
export PKR_VAR_subscription_id="..."
export PKR_VAR_tenant_id="..."
export PKR_VAR_client_id="..."
export PKR_VAR_client_secret="..."
export PKR_VAR_image_version="1.0.0"   # bump for each rebuild

# 3. Build and publish to the gallery
packer init build-image.pkr.hcl
packer build build-image.pkr.hcl
```

`.github/workflows/build-runner-image.yml` (this repository) builds on `workflow_dispatch` with
an `image_version` input. It has no schedule. It authenticates with the repository secrets
`SUBSCRIPTION_ID`, `TENANT_ID`, `CLIENT_ID` and `SECRET_ID` (see `secrets.md`). When it runs, it ends with a
**post-publish boot test**: a throwaway VM from the new version must reach `/opt/runner/.ready`
and `/etc/runner-scaler.env` with a working `docker info`, every pre-pulled image present and
the root disk under 60%. A failed build or boot test opens an issue labeled `runner-platform`
(the label is created on first use).

`provision-image.sh` asserts the same things at bake time, plus that a Chromium downloaded by
`runner` without `--with-deps` has no missing libraries and that the 30 GB bake disk
(`os_disk_size_gb`) is under 80% full. It prints `df -h /` and `docker system df`, which is where
to read the image's real size.

### Use the pre-baked image

```bash
# Deploy with the pre-baked image (fast boot)
az deployment group create -g agentrunner-pro-rg-01 -f main.bicep \
  -p adminPublicKey="$(cat ~/.ssh/id_rsa.pub)" \
  -p agentMemorySecret="$(openssl rand -hex 32)" \
  -p customData="$(base64 -w0 cloud-init.yaml)" \
  -p galleryImageVersion="1.0.0" \
  ...

# Marketplace-Ubuntu fallback: omit galleryImageVersion. WARNING: the repo now ships
# only the slim cloud-init, which assumes a baked image a marketplace boot needs
# the legacy full cloud-init from git history (the commit before the pre-baked
# pipeline), or the fleet comes up with no docker and no runner.
```

Deploying `main.bicep` is for a **greenfield or rebuilt** VMSS. Never `az deployment group create`
against the live VMSS: it has drifted from the template, and a full deployment clobbers that
drift (capacity, thresholds). Flip the **live fleet** with one `az vmss update`, image and
customData together the slim cloud-init assumes the baked image the way the old cloud-init
assumed stock Ubuntu, so they are a pair:

```bash
az vmss update -g agentrunner-pro-rg-01 -n agentrunner-vmss-01 --set overprovision=false -o none
sed "s/__VM_TOKEN__/$VM_TOKEN/" runners/cloud-init.yaml > /tmp/live-cloud-init.yaml
IMG="/subscriptions/$AZ_SUBSCRIPTION_ID/resourceGroups/agentrunner-pro-rg-01/providers/Microsoft.Compute/galleries/agentrunner_gallery_01/images/agents-arc-runner/versions/1.0.0"
az vmss update -g agentrunner-pro-rg-01 -n agentrunner-vmss-01 \
  --set virtualMachineProfile.storageProfile.imageReference="{\"id\":\"$IMG\"}" \
           virtualMachineProfile.osProfile.customData="$(base64 -w0 /tmp/live-cloud-init.yaml)" \
  --no-wait -o none
```

`overprovision=false` first (fast boots activate the losing-instance JIT bug the slow boot hid),
capacity is left untouched, and `upgradePolicy: Manual` means running instances keep the old
image: new instances converge within one burst. The `flip_fleet` input on the CI workflow runs
exactly this. **Rollback is the same command restoring BOTH the old image reference and the old
customData** restoring only one boots a fleet whose cloud-init and image disagree.

### When to rebuild

- Tool version bumps in `opencode-ci.md` (OPENCODE_VERSION, RTK_VERSION, etc.)
- Security patches (Ubuntu packages, docker-ce, trivy)
- Changes to `provision-image.sh` itself
- A `GH_AW_VERSION`, `MSSQL_IMAGE` or `PLAYWRIGHT_VERSION` bump in `versions.env`
- Periodically, as routine hygiene

Validate a new version on the Dogfood fleet before flipping `galleryImageVersion` on the others.

### What stays in cloud-init

Only the runtime steps that cannot be baked into a generalized image:
- **Swap creation** needs the ephemeral disk mounted at boot
- **VM token** rotated independently via secrets.md
- **runner-job.service** carries tunable constants (MAX_JOBS, IDLE_LIMIT)

## VM lifecycle (`runners/cloud-init.yaml`)

cloud-init installs docker-ce + compose, gh, az, trivy, jq and the actions runner,
then `runner-job.service` runs `job.sh`, which loops: request a JIT config from the
scaler, run `run.sh --jitconfig` for exactly one job, reset Docker state (awf uses
fixed container names, so a leftover would collide by name), ask again. It reports
`/vm/done` and is deleted when the queue stays empty past the idle limit, at
`MAX_JOBS`, or when the disk crosses `DISK_LIMIT`. A VM that boots into no work at
all retires after 2 minutes, so stale demand cannot keep instances billing.

**`customData` is write-only.** `az vmss show` returns an empty string for it, so a
grep against that output proves nothing about what was deployed. Verify on an
instance instead:

```bash
az vmss run-command invoke -g agentrunner-pro-rg-01 -n agentrunner-vmss-01 --instance-id <id> --command-id RunShellScript --scripts 'grep -c MAX_JOBS /opt/runner/job.sh' --query "value[0].message" -o tsv
```

Model updates also block while instances churn: pass `--no-wait`. And a single stuck
instance can hold the whole set in `Failed` and reject model edits; delete that
instance first (`az vmss delete-instances --instance-ids <id>`).

The repo copy has `__VM_TOKEN__` as a placeholder; the real value is only in the
VMSS model's custom data and the app settings. To rotate it: set a new value in
both places (`az webapp config appsettings set` + `az vmss update --set
virtualMachineProfile.osProfile.customData=...`).

## Operating

```bash
# state of everything (needs the VM token)
curl -s -H "Authorization: Bearer $VM_TOKEN" https://agentrunner-scaler-01.azurewebsites.net/status | jq

# app logs
az webapp log tail -g agentrunner-pro-rg-01 -n agentrunner-scaler-01

# fleet
az vmss show -g agentrunner-pro-rg-01 -n agentrunner-vmss-01 --query sku.capacity
az vmss list-instances -g agentrunner-pro-rg-01 -n agentrunner-vmss-01 -o table

# emergency stop
az vmss scale -g agentrunner-pro-rg-01 -n agentrunner-vmss-01 --new-capacity 0
az webapp stop -g agentrunner-pro-rg-01 -n agentrunner-scaler-01
```

## Break glass: manual runners

If the scaler app is down (or not yet authorized) and work must flow, register
persistent runners on manually-scaled instances. They serve jobs back to back, one
at a time, until removed so tear them down as soon as the app is back.

```bash
az vmss scale -g agentrunner-pro-rg-01 -n agentrunner-vmss-01 --new-capacity 2
TOK=$(gh api -X POST orgs/PlainConceptsPlatform/actions/runners/registration-token --jq .token)
for id in $(az vmss list-instances -g agentrunner-pro-rg-01 -n agentrunner-vmss-01 --query "[].instanceId" -o tsv); do
  az vmss run-command invoke -g agentrunner-pro-rg-01 -n agentrunner-vmss-01 --instance-id "$id" \
    --command-id RunShellScript \
    --scripts "for i in \$(seq 1 120); do [ -f /opt/runner/.ready ] && break; sleep 5; done; cd /opt/actions-runner && sudo -u runner ./config.sh --unattended --url https://github.com/PlainConceptsPlatform --token $TOK --name interim-$id --labels agents-arc --runnergroup agentic --work _work --replace && ./svc.sh install runner && ./svc.sh start"
done
```

Tear-down: for each instance `./svc.sh stop && ./svc.sh uninstall && sudo -u runner
./config.sh remove --token $(gh api -X POST orgs/PlainConceptsPlatform/actions/runners/remove-token --jq .token)`,
then `az vmss scale --new-capacity 0` and delete any leftover offline registrations
with `gh api -X DELETE orgs/PlainConceptsPlatform/actions/runners/<id>`.

## Why not X

- **ARC / runner scale sets**: Kubernetes only; AKS is blocked by the management
  group's "Not allowed resource types" policy (load balancers, NAT gateways denied;
  every AKS outbound mode needs one).
- **KEDA on Container Apps Jobs**: the native queue-driven option, but Container
  Apps forbids privileged containers, and gh-aw's awf firewall needs a real Docker
  daemon. Dead end for this workload.
- **Azure native VMSS autoscale**: scales on metrics or schedules only. At capacity
  0 there is no metric to cross, and GitHub's queue is invisible to Azure Monitor.
- **B-series (burstable) VMs**: no ephemeral OS disk support, and fresh instances
  have no CPU credits, so CI jobs run at the ~40% baseline: slower jobs bill more
  minutes than the discount saves.
- **Workflow-based scaler** (the previous design): polled instead of reacting,
  lived per-repo while managing a global resource, raced against itself from two
  repos, and needed org secrets in repos. Replaced by the app on 2026-08-28.

## IAM

The RG has these role assignments (Portal: resource group → Access control (IAM) →
Add role assignment):

| Principal | Role | Why |
|---|---|---|
| `agentrunner-scaler-01` (managed identity) | Virtual Machine Contributor | scale the VMSS, delete instances |
| `Platform Agents Pro` (app registration) | Contributor | infra automation from this machine |

When adding the managed identity, pick "Managed identity" in the member picker and
select App Service → agentrunner-scaler-01; a plain name search will not find it.
Verify with:

```bash
az role assignment list --resource-group agentrunner-pro-rg-01 -o table
```

Failure symptom when the grant is missing: `/status` works but every capacity
change logs `AuthorizationFailed` and the fleet stays at 0 while demand grows.

## GitHub side

- Org webhook: `https://agentrunner-scaler-01.azurewebsites.net/github`
  **without a trailing slash**, content type `application/json`, secret = the
  app's `WEBHOOK_SECRET`, events **Workflow jobs** + **Workflow runs**.
  Org → Settings → Webhooks.
  - The trailing slash is load-bearing, not cosmetic: Easy Auth excludes
    `/github` by exact path, so `.../github/` is intercepted by the auth layer
    and every delivery comes back 401 while the app looks healthy. Symptom:
    `/healthz` 200, but the ledger never grows and the fleet idles. Verify with
    `gh api /orgs/<org>/hooks/<id>/deliveries --jq '.[].status_code'`.
- Runner group `agentic` (id 6), `allows_public_repositories=false`; JIT runners
  are minted into it. Agent workflows use `agents-aw` + the per-run affinity
  label; CI/Deploy keep `agents-arc`, so a CI job can never land on a run's VM.
- Secrets inventory: see [secrets.md](secrets.md).

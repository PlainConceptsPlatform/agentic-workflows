# Changelog

Releases of `@plainconceptsplatform/workflows`. Earlier versions are described in their GitHub Releases and commit messages.

## 1.40.0

### Added

- **The people an issue's work is for are co-authors of its commits.** Agent commits named only opencode, so a story a person asked for in Pliny-Bot's chat reached `main` with no person on it, and a story a bot opened (a refine split, an audit) named nobody at all. `load-issue-context` now resolves them and exports `PC_COMMIT_COAUTHORS`, which agent-harness 3.14.0's `pc-commit-coauthor` plugin adds as `Co-Authored-By` trailers on every agent commit:
  - the issue's author, unless it is a bot;
  - the person who added `implement` or `refine` (`work-labels` on the action), whom `authorize-bot-work` already requires to be a human;
  - the human assignees, and any `Co-authored-by: @login` line in the issue body;
  - for a child a refine split opened, the same people on its parent (`Parent feature branch: feat/N`).
  - At most five, each as `Name <id+login@users.noreply.github.com>` so the commit links to the account however private the email. They also appear as `coAuthors` in the context file. A lookup that fails warns and leaves only opencode's trailer.
  - Pliny-Bot #1959 showed the trailers survive the gh-aw push and the squash merge into `main`, with the squash default message set to the commit messages. A repository whose default is the pull request description drops them.

Consumers take it with `workflows update` and a recompile, and agent-harness 3.14.0 for the trailers to be written.

## 1.39.1

### Fixed

- **An old CI run whose runner died is re-run in full.** 1.35.0 re-runs only the failed jobs, which works while the artifacts the earlier jobs uploaded still exist. On an old run they have been cleaned up, so the re-run failed on a real step and went to the gate as a real failure: Hermes #148 and #149, five and six days old, failed with "Missing: Cobertura.xml (artifact api-coverage-merged)". A full re-run of each passed. The train now re-runs the whole run when it was created more than six hours ago (`ci-rerun-full-after-hours` on the `merge-train` action), and only the failed jobs when it is fresher.

Consumers take it with `workflows update` and a recompile.

## 1.39.0

### Added

- **The digest says how much of the work needed nobody.** A new "Autonomy, last 14 days" section counts the stories closed as completed in the window and how many went from opened to closed with no person after their first hour. The first hour is the author writing and labelling the issue, the one step meant to need them. After it, a person counts when they comment, label, assign, close or merge, and so does the machine asking for one (a `review` label added by anyone). The section also breaks down which of those happened. The gate's auto-merge rate only ever measured the last step.
  - Reports, digests and issues a bot opened are left out, and at most 100 stories are read per sweep, one timeline call each.
  - Measured on Odyssey at release: 27% of 22 closed stories needed nobody. In 13 the machine asked for a person, in 9 a person labelled, closed or merged, and in 2 a person commented.

Consumers take it with `workflows update`.

## 1.38.0

### Fixed

Leftovers that waited for a person with nothing for them to do.

- **A fallback issue closes once its story does.** When an implement run's push no longer applied to its base, gh-aw filed the pull request body as an issue (`agentic-workflows`, "[bot] …") so the work was not lost. The story was then implemented again and closed, and the fallback stayed open: Odyssey #646 and #653 outlived their merged pull requests by days. Housekeeping now closes, as not planned, an open issue that a bot filed with that label and title once the story its body closes (`Closes #N`, escaped or not) is closed. An issue a person opened is never touched.
- **An unattended report closes after `HOUSEKEEPING_REPORT_CLOSE_DAYS`** (new, default `14`; `0` leaves it open). It is a record of what merged without a person and stays readable once closed. Odyssey #654 carried `needs-human` with nothing left to decide.
- **gh-aw's "[aw] No-Op Runs" issue is off.** A run that decides there is nothing to do says so in its own run; Numa #887 collected those for nobody. `shared/platform-defaults.md` sets `noop.report-as-issue: false`. `agent-release.md`, whose own `noop:` block replaces the shared one, restates it. The route matrix fails any worker with its own `noop:` block that leaves it out.
- **A refused Azure login is reported once instead of failing App Errors three times a day.** Numa's app registration was gone and Bots' repository was renamed without a federated credential; every run failed at the login, in a red run nobody opened, and no production error reached an agent. The login now continues on error. A refusal opens one issue (labelled `review`, so it shows in the digest) that names `AADSTS700016` and `AADSTS700213` and the subject the federated credential needs, and the run skips the query. The first run Azure accepts closes the issue.
- **The digest can tell someone.** It is rewritten in place, and a rewrite notifies nobody. `HOUSEKEEPING_DIGEST_NOTIFY` (new, empty by default) takes GitHub logins; when the digest gains items that need a person, one comment mentions them with just the new items.

Consumers take it with `workflows update` and a recompile. A consumer that installed App Errors takes the new login handling with the template.

## 1.37.0

### Fixed

- **An implement run that stopped on its sandbox's network is retried, not parked for a person.** When the agent stops with `report_incomplete`, its reason is taken as a verdict on the story: the issue gets `review`, loses `implement` and waits. Hermes #145 wrote and verified its tests, then stopped because "corepack is blocked from the network (EAI_AGAIN registry.npmjs.org)", a DNS failure inside the sandbox that cleared within the hour, and it has waited for a person since 2026-11-23.
  - The reason is now matched, case-blind, against `ENVIRONMENT_STOP_PATTERN` (new in `agent-implement.md`'s `env:`; `EAI_AGAIN`, `ENOTFOUND`, `ECONNREFUSED`, `ECONNRESET`, `ETIMEDOUT`, `getaddrinfo`, "could not resolve host" and similar).
  - A match keeps `implement`, adds `stalled` next to `review`, and says the stop was the environment's. Housekeeping then retries it like any machine failure, and after the budget in the weekly slow lane (1.36.0).
  - Any other reason is still a verdict and parks as before. Empty the pattern to treat every stop as one.

Only two such stops were found in the four consumers (Bots #1748, Hermes #145, 22–23 November), so the sandbox's own network setup is unchanged.

Consumers take it with `workflows update` and a recompile.

## 1.36.0

### Fixed

- **A missing engine secret is a configuration failure, not twenty provider outages.** gh-aw checks the engine secret in its `activation` job, before the agent job exists. When it failed, the agent job was skipped with no failed step, so `decide-agent-retry` saw a zero-minute run, called it a provider outage and retried it. Hermes #15–#20 were triaged that way twenty times over twenty hours (2026-11-06), every comment said "That is what a provider outage looks like", and housekeeping then spent its three retries on the same failure.
  - `decide-agent-retry` reads the failed steps of every job in the run, not only the agent job's.
  - `classify-failure.sh` names gh-aw's "Validate … secret" step `configuration`, with a fix that names `FORGE_API_KEY`.
  - The configuration comment says "The run stopped in its preflight step", where it said "The agent job stopped", since the step may now be in another job.
- **A park with nothing wrong in the work is no longer permanent.** Two kinds of park used to wait for a person forever:
  - **Configuration.** When a setup step refused the repository before the model started, the issue waited for a person to notice the fix had landed and start it again. The retry rule now marks these parks (`<!-- agent-configuration -->`), and housekeeping tries them again every `HOUSEKEEPING_CONFIG_RETRY_HOURS` (new, default `24`). A try costs a minute and no model run, so the work restarts by itself once the setup is fixed. The issue's work is read from the worker that parked it, and its label is restored, since implement drops `implement` when it parks.
  - **Spent retries.** An issue that stalled `HOUSEKEEPING_MAX_RETRIES` times, typically through an outage longer than the retry window, gets one more try every `HOUSEKEEPING_SLOW_RETRY_DAYS` (new, default `7`). These tries are outside the budget: they are marked `<!-- housekeeping-slow-retry -->`, not as a retry.
  - Both are capped by `HOUSEKEEPING_SLOW_RETRIES_PER_SWEEP` (new, default `3`), and `0` turns either off.
  - A configuration park followed by a later worker comment, such as refine's questions, is that worker's decision, not a park, and is never retried.
  - The digest has a "Repository setup to fix" section, and both kinds say when they will be tried again.

Consumers take it with `workflows update` and a recompile. Issues already parked on a spent budget are tried again on the first sweep after the update, at most three per sweep. Hermes #15–#20 are among them.

## 1.35.0

### Fixed

- **A CI run whose runner died is re-run instead of handed to the merge gate.** When GitHub loses a self-hosted runner, or shuts it down mid-job, the job fails with no failed step and no logs. The train sent that to the gate as red CI; the gate found no logs, reproduced every check green, and still had to say `blocked`, because CI was red. Hermes #148 and #149 sat parked three days that way, after four gate runs between them, with no defect in either.
  - The train now reads the failed jobs of a red run first. A job whose annotation says the runner was lost or shut down (the same phrases `classify-failure.sh` reads for agent jobs), or, when the token may not read annotations, a job that failed with no step marked failed, makes the move `rerun`: `gh run rerun --failed`, with no agent run. A timeout is not a dead runner and still goes to the gate.
  - The budget is the run's attempt number, so nothing has to be recorded: `MERGE_TRAIN_CI_RERUNS` in `agentics-merge-belt.yml` (new, default `2`, `0` turns it off). Once it is spent, the failure goes to the gate as before.
  - A `blocked` verdict given on such a run expires once the re-run finishes after it, whatever `MERGE_TRAIN_MAX_RETRIES` says, so a pull request parked this way before the update is re-run and gated again on the next tick. Only `blocked`, the machine's own verdict: a re-run never reopens `human-review` or `owner-review`, and never releases a stack root.
- **The merge gate can comment on a pull request that closes no issue.** Its record is then the pull request itself, and three of its App tokens had `pull-requests: read`, which GitHub refuses for a comment or a label on a pull request (403 "Resource not accessible by integration").
  - `reserve` failed on its first notice (Bots #1879), so the repair never ran. The notice is now `continue-on-error` as well: a notice that cannot be posted no longer stops a repair.
  - `incomplete` could not write its attempt record, so the train counted the run as a gate that left nothing and stranded the pull request, and could not park it either.
  - `review_required` could not explain a protected-path hold.

  All three now ask for `pull-requests: write`; the App already holds it, since the train lands and updates pull requests.

Consumers take it with `workflows update` and a recompile. `update` adds `MERGE_TRAIN_CI_RERUNS` to the belt's `env:` and keeps every value already there.

## 1.34.1

### Fixed

- **Refine's estimates no longer read as two to three times too long.** Points were printed as days ("**Estimate:** 8 points (~8 human days)", and `sp-N` labels described as "about N human days"), but the bands behind them are diff sizes, and a 300-line slice with tests is about one day for someone who knows the code. Checked against about 230 estimated issues in Odyssey and Bots, the points track the merged diffs well (median changed lines: 1 point 40-60, 3 points 200-320, 5 points 520-1100, 8 points 1700-2400); only the day conversion was wrong. Odyssey #639 read as 8 days for about 3.
  - The estimate line is `**Estimate:** N points`, the prompt says points are relative size and never a duration, and the bands drop "(~1 day)".
  - The `sp-N` label description is "Story points: N (relative size, not days)". The labelling step creates labels with `--force`, so existing labels lose the old description the next time refine applies them.
  - The bands no longer claim to come from each repository's own pull requests; the `env:` comment records what they were checked against and says to restate them when a repository's diffs differ.
- **A schema migration no longer sets 5 points by itself.** It counts by size like any file; only a migration that rewrites stored data (a backfill, a re-encryption, a type change that converts rows) raises the estimate one step. Odyssey #641, a two-file column change plus a re-encryption backfill, scored 5 on the migration alone.
- **A question about the system contacting an outside host is a decision, not a proposal.** Bots #1855 asked whether to fetch customer logos from customers' websites (a CRM domain leaving the tenant), marked it **Proposed:**, and the belt would have assumed it after 24 hours while the story body itself called it an open product decision. Fetching, crawling or calling a third party, or sending stored data to one, now ends in **Your decision needed:**, as does any question the issue or the refined body calls an open or pending decision.

Consumers take it with `workflows update` and a recompile. A repository that kept the shipped `ESTIMATE_BANDS` gets the new bands; one that wrote its own keeps them.

## 1.34.0

### Added

- **The installer writes the layout-bound files for the repository's project layout** ([#572](https://github.com/PlainConceptsPlatform/agentic-workflows/issues/572)). The platform family assumes `apps/api` and `apps/web`. A repository with another layout, such as Capacity's `api/` and `app/`, got a `.jscpd.json` that scanned nothing (so the duplication gate and the hygiene facet passed without measuring), a `knip.json`, a `.size-limit.json` and Semgrep hygiene rules aimed at folders it does not have, and no supported way out except taking each file over.
  - `add` and `update` take `--api-dir <path>` and `--web-dir <path>` (`.` for the repository root). The interactive TUI asks for both when a selected template needs them, proposing the resolved values.
  - Each root comes from the option, else from `API_WORKING_DIRECTORY` / `WEB_DIRECTORY` in the top-level `env:` of the installed workflows (the values the CI templates and the gate scripts already use), else from the one candidate folder found, else from the default. A root given as an option is written back to those `env:` values, so `update` renders the same files without being told.
  - Rendered: `.jscpd.json`, `knip.json`, `.size-limit.json`, `.semgrep/platform-hygiene.yml` (one `paths.include` entry per root) and the usage comments of `check-architecture.mjs`, `check-bundle-size.mjs` and `check-dead-code.mjs` in `quality-gates`; the whole of `app-ci-dotnet-next`, `app-ci-node-monorepo` and `quality-mutation` when installed; and refine's `MOCKUP_PATHS`, through the env merge, so a glob the consumer chose is kept and the shipped `apps/web/**` follows the layout.
  - Workflows that disagree on a root, or two candidate folders, stop `add`/`update` with a message naming the files and the option to pass, instead of writing `apps/...`. This happens only when a layout-bound file is about to be written. A root that does not exist is a warning. The JSON result reports `layout` (the roots, their `sources`, where they were `persisted`, and the `warnings`).
  - A file whose ownership header was removed stays the consumer's. With the default layout every file is byte-identical to before.

Consumers on another layout take it with `workflows update`. When their CI workflows already declare `API_WORKING_DIRECTORY` and `WEB_DIRECTORY`, the update needs no options.

## 1.33.0

### Fixed

- **The merge gate acts only on the commit it assessed, on a pull request that is still open.** The agent works for minutes, and the pull request can move under it: its author pushes, or merges it by hand. `conclude` then labelled and commented on whatever was there. Bots #1798 and #1801 were labelled `blocked` after their authors had pushed the fix, Bots #1832 and Odyssey #591 got verdicts after a person merged them, and Numa #837 got "Attempt 0 of 6" two minutes after its merge. Worse, the landing step read the head at merge time, so a commit pushed during the run could land without the gate ever reading it.
  - `identify-gate-subject` outputs `head-sha`, the commit the run assesses, and the gate's `subject` job carries it as `head_sha`.
  - A new `still_current` job, after the agent, compares the pull request's state and head with it. When the pull request is closed or merged, or its head moved, `conclude` and `incomplete` do not run, and a new `superseded` job releases the issue's `bot-working` label and writes the reason to the run summary: no verdict, no attempt, no label. When the check cannot be made, the gate concludes as before.
  - The landing step merges the assessed commit (`--match-head-commit`), so a push after `still_current` looked makes the merge fail instead of landing unread code.
- **A pull request the merge gate gave up on gets a fresh try when the gate is updated.** The train's budgets (attempts, a silent gate, `remediated` twice without a push) counted from the head commit, and the head of a pull request the gate cannot repair never moves, so those skips were permanent. Numa #870 and #880 were skipped for good after `remediated` verdicts that pushed nothing, and 1.32.1, which fixed that, was never tried on them. The budgets now count from the latest of the head commit, a verdict the train is retrying, and the last commit on the default branch that touched `.github/workflows/agent-merge-gate.lock.yml` (`budget_since`, `GATE_LOCK_PATH`). Only a gate update resets them, so the retries are bounded by how often the loop changes.
- **A stranded pull request says so.** When the train stops offering a pull request because its gate left nothing or said `remediated` twice without pushing, it comments once on the pull request (`<!-- merge-train-stranded -->`) and adds `review`. Housekeeping's digest lists it under "Pull requests parked by the gate" as stranded, rather than as a `remediated` verdict that reads like a repair in progress. A spent attempt budget is not announced again: the gate's `incomplete` job already parks it.
- **A gate run that dropped its verdict is not a silent gate.** The train ignores runs whose `superseded` job succeeded, so an author's push during a gate run (with a commit made before the run started) does not strand the new head.

### Changed

- The route matrix covers `stranded` on the two silent skips and not on a spent budget, `budget_since` with and without a gate update, the gate's `still_current`/`superseded` wiring and assessed-commit landing, the train's exclusion of superseded runs, and the digest's stranded entry.

Consumers that run the merge gate take it with `workflows update` and a recompile (`still_current` and `superseded` live in the compiled lock).

## 1.32.1

### Fixed

- **The merge gate's and apply-review's repairs reach the pull request again.** Since the move to gh-aw 1.2.2 (workflows 1.26.8) no repair the agent pushed was ever applied. gh-aw 1.2 puts the push tool's patch and bundle (`/tmp/gh-aw/aw-*.patch`, `aw-*.bundle`) into the agent artifact only when its own `safe_outputs` job applies them (an unstaged push) or threat detection reads them; gh-aw 0.87.5 always did. Both workers stage their safe outputs so that `conclude` writes with the App token, and both turn threat detection off, so the bundle never left the agent job. `download-agent-output` found none, `push-agent-branch` skipped the push without a word, and the gate went on to post **Verdict: remediated** and release the issue on a branch that had not moved, so CI stayed red and the belt offered the same pull request again. Measured on the consumers: every `remediated` conclude since the move had an empty bundle and pushed nothing.
  - `agent-merge-gate` and `agent-apply-review` gain a `post-steps:` upload of `/tmp/gh-aw/aw-*.bundle` and `aw-*.patch` as the `<prefix>agent-bundle` artifact (nothing is uploaded when the agent pushed nothing).
  - `download-agent-output` also downloads `<artifact-name>-bundle` (a pattern, so a run without one is unaffected) and takes the newest bundle from it or from the agent artifact, where older compilers put it.
- **A requested push that cannot be applied fails the run instead of passing as done.** `push-agent-branch` reads the request in a new script, `read-push-request.sh`, which fails the step with "this run carries no git bundle, so the repair could not be applied" when the agent asked for a push and no bundle arrived, and when the request names no branch and the caller expects none. `conclude` stops there, so no `remediated` comment is posted and the issue is not released; the gate's `incomplete` job records the failed attempt as for any conclude that dies. The first push item is the one applied when the agent's output carries more than one.
- **The agents are told to push once.** gh-aw keeps one `push_to_pull_request_branch` (max 1) and drops later calls as "Too many items"; the merge-gate and apply-review prompts now say to make every commit first and call it once, at the end. The parked-PR note names the `agent-bundle` artifact as where an unapplied repair is kept.

### Changed

- The route matrix asserts that every worker that stages a push uploads its bundle from a post-step, that `download-agent-output` fetches it, and that `push-agent-branch` fails rather than skips a push with no bundle. `.github/tests/push-agent-branch.test.mjs` covers the request reader (CI step "Push request read by conclude").

Consumers that run the merge gate or apply-review take it with `workflows update` and a recompile (the post-step lives in the compiled lock).

## 1.32.0

### Changed

- **The audit closes the loop on its own stories** (phase 3 of [#582](https://github.com/PlainConceptsPlatform/agentic-workflows/issues/582)). Every data-led run compares the stories earlier audits filed (by the `audit-item` marker, with the unit re-derived from the newest worklist, never a raw item id) with what CI measures now. A story whose fix is merged before the worklist was built and that is within its bar, or no longer listed, is closed as completed with a comment giving the number when filed, the number now and the target; one closed as done and within its bar is confirmed once; one closed as done but still over its bar is reopened with the numbers, once, and its unit is not filed again as a new story (closed again after that, it is the team's answer). Nothing is decided on facet data, on an invalid `quality.config.json`, or on a worklist whose measured commit predates the change.
- **Open audit stories hold their slots.** The audit files `AUDIT_MAX_STORIES` less the open audit stories, so it files fewer new stories while old ones are unfinished; with every slot held the agent does not start, and the summary says why (not "clean"). `conclude` passes the reduced cap to `file-audit-issues`.
- **The report gains "Since last audit"**: fixed, still open and regressed counts, then one line per story with its numbers. It is appended by `file-audit-issues` from the selection (new input `selection-file`), not written by the model, and carries no issue number. The data-led prompt tells the agent not to write it.
- **`audit-close` closes a report with the numbers**: each measured story's value when filed and after the fix, from the follow-up comments.
- **Report-only checks graduate.** A check in `report` mode (`deadCode`, `architecture`, `patterns`, `bundle`) for 14 days, counted from `<check>.since` or from the day the audit first saw it (recorded in the selection and carried forward), gets one pull request, `Quality gates: enforce <check> as a ratchet` on `audit/graduate-<check>`, that writes the baseline from the worklist's `rules` counts (the bundle's `totalJsBytes`, limit +10%) and switches the mode. No model. It is opened as a draft with the merge train's hold label (read from the router's `MERGE_TRAIN_HOLD_LABEL`) and `quality-graduation`, so it is never merged automatically; one a person closed or merged is not opened again for 90 days. When the baseline would freeze junk (default: unused and unlisted dependencies in dead code, `AD0001` in patterns), one clean-up story is filed first and the pull request waits for it; dependency junk a dead-code ratchet fails on blocks the pull request until it is gone.
- **The item marker records its check**: `<!-- audit-item: <id> value= target= check= -->`, so a story's unit can be called gone when CI stops listing it. Markers without it still match; their check is looked up in the last selection.

### Added

- **`agent-audit` `follow_up` job** and the **`audit-follow-up` action**: carry out the selection's follow-up and graduation actions with the App token (issues, contents and pull-requests write), after the agent, whether it ran, was skipped by the clean exit, or failed. A re-run says nothing twice, a story is reopened at most once, and nothing is ever merged.
- **`select` outputs** `story_slots` and `follow_up`, and reads the pull requests that close an open story (`pull-requests: read`).
- **`quality.config.json` `audit.graduateAfterDays`** (0 to 365, default 14; 0 turns graduation off) and **`audit.junk`** (per graduating check, the rule ids a baseline must not freeze).
- Tests: `node:test` cases for close-on-target, reopen-on-no-change, slot holding, graduation after 14 days, junk first, and a carried first-seen date; vitest cases for the action against an in-memory repository (closed-pull-request respect, hold label, idempotent re-runs) and for `audit-close`'s numbers; route-matrix assertions for the wiring.

## 1.31.0

### Changed

- **The weekly audit starts from the repository's health data instead of exploring it** (phase 2 of [#582](https://github.com/PlainConceptsPlatform/agentic-workflows/issues/582)). `agent-audit` gains a `select` job that runs `scripts/audit-select.mjs` with no model before the agent. It reads the newest `engineering-excellence-worklist` of the default branch and picks what the week's audit works on: what is enforced today (item mode `ratchet`) and over its threshold or baseline, failing a gate, or worse than in the last audit, plus every critical or high vulnerability with a fix. Items are grouped into units (a file with its methods, a module with its files, a rule with its findings, a package with its advisories), ranked by a fixed score (`10 x severity + 10 x distance + 5 if regressed`) and capped at `AUDIT_MAX_STORIES`. The agent no longer runs a repository-wide audit when a selection exists: it reads only the files the selection names and writes one story per unit with the exact files, methods and lines, the measured value and its target, and what the fix looks like. The report keeps its shape, with each finding's number and target.
- **A clean repository costs no model tokens.** When nothing is selected and the risk map is empty, the agent job does not start, nothing is filed, and the run summary says the repository is clean. `conclude` and `empty_run` are skipped with the agent; the `skip-if-match` backpressure is unchanged.
- **Report-mode checks file no story.** They are listed in the report's new "Not yet enforced" section with their count and the change since the last audit. The pull request that moves one to `ratchet` is phase 3.
- **The judgement pass is bounded.** For what no tool measures (an N+1 query, a missing authorization check, a test that asserts nothing, documentation that contradicts the code), the agent reads only a risk map: up to five files that are complex, not fully covered and changed in the last 30 days. It runs every week and fills only the story slots the data left free; `AUDIT_FOCUS` still says what to look for.
- **Stories are deduplicated by item, not by title.** Each data-led story ends with a hidden `<!-- audit-item: <id> value=<measured> target=<bar> -->` marker. The selection skips a unit an open issue carries, and one closed as not planned in the last 180 days; `file-audit-issues` keeps the marker when it trims a body and does not file a second story for an id that is already open.
- **Fallbacks.** A repository that publishes facets and no worklist (its own CI, not the `app-ci` template) gets a reduced selection from the `engineering-excellence-` `complexity`, `coverage`, `mutation`, `security`, `hygiene`, `architecture` and `bundle` facets; one that publishes some facets is audited on those. Only a repository with no worklist and no facet, or without the `quality-gates` scripts, keeps the exploratory audit, whose prompt is unchanged. A selection that cannot be computed falls back to it too, never to a skipped audit. All stories still go to `refine`.
- **`engineering-excellence.mjs worklist`** reads its per-check cap from `audit.limit` when `--limit` is not given.

### Added

- **`quality.config.json` `audit`**: `checks` (a check → `false` switches its stories off), `ignore.rules` and `ignore.paths` (rule ids and path globs the audit never files, for known false positives), `limit` (worklist items per check), `riskFiles` and `riskDays` (the judgement pass's risk map). Validated like every other section: an unknown key or a wrong type fails with the list of problems.
- **`scripts/audit-select.mjs`** and `scripts/lib/audit-select.mjs` in `quality-gates`, with a `node:test` suite on synthetic fixtures (full and partial worklists, facets only, no data, an invalid config, deduplication, the ignore list, report-mode exclusion, ranking and the cap). `--offline --worklist <file>` runs it without the network.
- **Mutation in the audit**: the worklist is built where Stryker's reports are not, so the selection reads the `engineering-excellence-mutation` facet: scopes and modules under their floor, never files or mutants.

### Fixed

- **`cleanup-artifacts` no longer deletes the data the audit and Project Health read.** It removed every artifact older than `ARTIFACT_RETENTION_DAYS` (3 by default), including the facets and the worklist, which are uploaded with 90 days of retention: a repository with no push to its default branch in that window had none left on audit day. The newest artifact of each `engineering-excellence-*` name and the newest `audit-selection` are now kept; older copies still go.

### Upgrade

- `workflows update` brings the worker, the actions and the `quality-gates` scripts; recompile the locks. The `select` job needs `actions: read` and `issues: read` on the run's own token, which it declares. A repository on `app-ci-dotnet-next` needs the 1.30.0 template for its first worklist; until a run on the default branch has published one, the audit uses the facets.
- The `pc-repo-audit` skill in `agent-harness` is only used by the exploratory fallback now.

## 1.30.0

### Added

- **The audit worklist** (phase 1 of [#582](https://github.com/PlainConceptsPlatform/agentic-workflows/issues/582); a new artifact only, no behaviour changes). `engineering-excellence.mjs worklist` writes `ee/worklist.json`: per check, the worst items with where they are, so the weekly audit can start from the app's own health data instead of exploring the repository. The facets say how much is wrong, several hold counts only, and the files and lines sit in raw reports kept one to seven days; the worklist folds both. It covers complexity (the facet's CRAP hotspots), coverage (scopes and modules under their floor and the least covered files, from Cobertura or lcov), mutation (when Stryker's reports or the facet are at hand), security (Trivy's critical and high vulnerabilities with the fixed version, and failed misconfigurations), Semgrep (findings per rule and file), dead code (Knip's unused files, exports and dependencies), duplication (jscpd's largest clone pairs), architecture (failing architecture tests from the TRX, Steiger's diagnostics), code patterns (analyzer findings from the SARIF, with the rules over their baseline marked) and bundle (the total over its budget). Each item has a stable id (the hash of check, rule, path and symbol, so it survives line shifts), its path and line, the measured value, the threshold or baseline and its mode (`report` or `ratchet`, read from `quality.config.json` as the gates read it). Items are capped per check (20; `--limit`), with the total beside them; the per-rule table of dead code, architecture and patterns is not capped. Every input is optional: a missing report leaves its check `null`, an unreadable one is named in `unreadable`, and neither fails. No source code and no secret enters it: Semgrep's matched lines, jscpd's clone text and Trivy's secret matches are dropped.
- **`scripts/engineering-excellence-worklist.schema.json`**, the worklist's contract, with the facets' envelope and `facet: "worklist"`. A file of its own because the facet schema is vendored verbatim from project-health and the worklist is not a facet Project-Health collects. `scripts/lib/worklist.mjs` holds the rules, with its `node:test` suite.
- **`app-ci-dotnet-next`: `Build audit worklist`** in the engineering-excellence job, after the facets, and `Upload audit worklist`, from main as `engineering-excellence-worklist` with 90 days of retention like the facets. The step cannot fail the job: it is skipped until the repository has the 1.30.0 `quality-gates` scripts, and a worklist that cannot be built is a warning. The job now also needs `deps-and-iac-report` and downloads `trivy-json`, for the vulnerabilities; that need does not skip the job when the report-only scan fails. Take it with `workflows update` (the scripts) and `workflows add --template app-ci-dotnet-next --force` (the workflow). `app-ci-node-monorepo` has no engineering-excellence job and is unchanged; the mutation workflow is unchanged too, so the worklist's `mutation` check is null until a later phase gives it the reports.

### Changed

- The route matrix asserts the worklist's wiring, and the consumer skill and `docs/family-templates.md` ("The audit worklist") describe the artifact.

## 1.29.4

### Fixed

- **Refine can post its comment on a dispatched run.** Refine's `add-comment` safe output had no target, so it took gh-aw's default, `triggering`, which reads the issue from the event. A refine the router dispatches (every retry, and every run since each agent became its own run in 1.25.0) is a `workflow_dispatch` with no issue in its payload, so `add_comment` was refused even with `item_number` given. The agent then wrote its questions into the issue body instead, and the validator refused the run: 50-82k output tokens thrown away each time, then a retry from zero. `add-comment` now has `target: "*"`, as the triage, review and merge-gate workers already do; the validator still requires every comment to name the issue.
- **The refine validator says why it refuses an output.** `validate-refine-output` printed only `invalid`. It now also gives the reason, on one line, naming the rule and the item and never the agent's text: no items, only run signals, an item of a type refine does not publish, an item aimed at another issue, an update with no body, a lone child, a draft without its questions comment, questions written into the body instead of a comment, an `update_issue` with `operation: append`, or a self-contradiction (questions with `report_incomplete`, "Refinement complete" over a pending body). The action exposes it as the `reason` output and in its warning annotation; the refine worker's `incomplete` job puts it in the issue comment on both the retry and the parked path, and the truncation note no longer sends a person to the run artifacts.
- **`update_issue` targets are checked.** The prompt tells the agent to name the issue as `issue_number` on `update_issue`, and the validator read only `item_number`, so an update aimed at another issue passed the stays-on-its-own-issue rule. It now reads either.
- **An appended body is refused.** The refine worker applies every `update_issue` body as the whole issue body, so an `operation: append` would have replaced the story with the fragment. The validator refuses it with that reason, and the prompt asks for whole bodies with no `operation`, and for `report_incomplete` rather than questions moved into the body when `add_comment` is refused.

## 1.29.3

### Added

- **`app-ci-node-monorepo` lints Markdown.** A `Markdown` job, wired as in `app-ci-dotnet-next`: it installs only the root package (`ROOT_PACKAGE`, default `app`) and runs `MARKDOWN_LINT_COMMAND` (default `pnpm lint:md`; empty skips its steps). `Full CI` and the merge-train handoff need it, so a red Markdown lint stops a merge. A repository whose root has no `lint:md` script sets `MARKDOWN_LINT_COMMAND` to its own command or to empty when it takes the template (`add --template app-ci-node-monorepo --force`). The route matrix asserts `Full CI` needs `markdown` in both CI templates, and this repository's CI now actionlints the node template too.

## 1.29.2

### Fixed

- **Implement says why the agent stopped.** A run that ended in `report_incomplete` (the contract tells the agent to stop when, for example, the planner cannot be spawned) read as "produced nothing": the issue got `NO_OUTPUT_COMMENT`, was flagged `stalled`, and was retried up to three times into the same stop, and the agent's reason never reached it. `conclude` now reads the agent's output on the empty-run path: when it holds `report_incomplete`, the reason is quoted on the issue under `REPORTED_INCOMPLETE_COMMENT`, the issue gets `review` and loses `implement`, and neither `stalled`, the empty-run retry nor the produced-nothing comment applies. The route matrix asserts the path and runs the reason reader against fixtures. Take it with `workflows update`.

## 1.29.1

### Fixed

- **The runner image build authenticates.** `build-runner-image.yml` read `AZ_SUBSCRIPTION_ID`, `AZ_TENANT_ID`, `AZ_RUNNER_IMAGE_CLIENT_ID` and `AZ_RUNNER_IMAGE_CLIENT_SECRET`, which this repository never had, so every dispatch authenticated as an empty service principal. It now reads the secrets that exist: `SUBSCRIPTION_ID`, `TENANT_ID`, `CLIENT_ID` and `SECRET_ID` (the client secret). It also passed them to Packer as `PACKER_VAR_*`, which Packer ignores (it reads `PKR_VAR_*`), so the template's placeholder defaults were used; the boot test's `az login` takes them from the step's `env:` instead of inlining them in the script, and the throwaway VM gets a generated SSH key, since the hosted runner has no `~/.ssh/id_rsa.pub`. `runners/secrets.md` and `runners/README.md` name the real secrets. Nothing in the published package changes.

## 1.29.0

### Added

- **Code-patterns facet and check.** A new `engineering-excellence-patterns` facet, built by `engineering-excellence.mjs patterns` in the engineering-excellence job and uploaded from main like the others. Its `dotnet` part reads the compiler's SARIF error logs: the api job's build now passes `"-p:ErrorLog=dotnet-analyzers.sarif%2Cversion%3D2.1"`, so every project writes `dotnet-analyzers.sarif` beside its project file, and uploads them, pass or fail, as the `dotnet-analyzers` artifact. It counts errors, warnings and notes per rule and per analyzer (Meziantou, Roslynator, the .NET CA analyzers, IDE code style, the compiler), findings suppressed in source apart, and holds the gate. Its `semgrep` part records the findings of the repository's own `.semgrep/` rules from the blocking scan's JSON, every rule listed. Either part may be null. The analyzers are each app's own package references at the severities its `.editorconfig` sets; the template only collects their output and never changes the build's verdict.
- **`check-patterns.mjs`**, the report-then-ratchet gate for the .NET analyzers' errors plus warnings per rule against `quality.config.json` `patterns.{mode, since, baseline}`: `report` (the default) never fails; `ratchet` fails a rule over its baseline and lists up to ten findings of it; no SARIF fails only in ratchet mode. `--write-baseline` refuses to raise a ratchet's baseline and `--update-baseline` only lowers, as for the other checks. It runs as `Code patterns (.NET analyzers)` in the engineering-excellence job.

### Changed

- **`scripts/lib/gate-cli.mjs`** holds what the report-then-ratchet scripts shared by copy: argument parsing, the heading and mode line, the not-measured verdict, the count-baseline writes (including the refusal to raise a ratchet) and the closing verdict. `check-dead-code.mjs`, `check-bundle-size.mjs`, `check-architecture.mjs` and `check-patterns.mjs` use it; their output is unchanged. The plain per-key ratchet (`evaluateCounts`) moved into `dead-code-gate.mjs` beside `gateState`, used by the architecture and patterns rules.
- **The facet schema** gains `patterns`, matching project-health's canonical schema; the consumer skill's Quality gates section and `docs/family-templates.md` describe the check.

## 1.28.1

### Fixed

- **The lockfile check runs the gh-aw version it pins.** `agentics-checks` installed gh-aw into gh's shared extension folder. On a self-hosted runner another repository's job may have left a different gh-aw version there, and `gh extension install --pin` kept it: the check then failed with "gh aw reports v0.87.5, this workflow pins v1.2.2" on a correct pull request. The job now installs gh-aw into a folder of its own per run (`XDG_DATA_HOME`) and removes it at the end. `update` does not refresh this template: take it with `add --template agentics-checks --force`, keeping `GH_AW_VERSION`.

## 1.28.0

### Added

- **Architecture facet and check.** A new `engineering-excellence-architecture` facet, built by `engineering-excellence.mjs architecture` in the engineering-excellence job and uploaded from main like the others. Its `web` part reads Steiger's JSON (`steiger ./src --reporter json`, Steiger 0.10+): `tool`, `version`, `errors`, `warnings`, `byRule` and the `gate`. Its `dotnet` part reads the architecture test project's TRX, so NetArchTest, ArchUnitNET and plain reflection tests read the same: rules, passed, failed, skipped and the failing rule names, with the library named from the test project's `PackageReference`. Either part may be null.
- **`check-architecture.mjs`**, the report-then-ratchet gate for Steiger *warnings* per rule against `quality.config.json` `architecture.{mode, since, baseline}`: `report` (the default) never fails; `ratchet` fails a rule over its baseline; a missing report fails only in ratchet mode. `--write-baseline` refuses to raise a ratchet's baseline and `--update-baseline` only lowers, as for dead code.

### Changed

- **`app-ci-dotnet-next`:** the `FSD boundary check (Steiger)` step keeps the app's `lint:fsd` verdict (any Steiger error still fails it) and adds a JSON pass whose report and version go into the `web-quality` artifact; a new `Architecture warnings (Steiger)` step runs the gate. The architecture tests write `TestResults/architecture.trx` and upload it as `architecture-tests`, pass or fail.
- **The facet schema** gains `architecture`, matching project-health's canonical schema; the consumer skill's Quality gates section and `docs/family-templates.md` describe the check.

## 1.27.1

### Fixed

- **The E2E job's API starts on the job's port.** `app-ci-dotnet-next` ran the API with the app's launch profile, whose `applicationUrl` overrides `ASPNETCORE_URLS`: on a consumer whose `launchSettings.json` pins another port, the health check waited on the job's port and the E2E job timed out. The API now starts with `--no-launch-profile`; the job env already sets the URLs, environment and auth provider.
- **Vendored skill scripts stay out of SAST.** The quality-gates `.semgrepignore` replaced a consumer's own copy and dropped its line for `.agents/skills/*/scripts/`, the third-party helper scripts the agent harness installs, so Semgrep blocked on one of them. The managed file now ignores them.
- **size-limit's raw report reaches the `web-quality` artifact,** so `check-bundle-size.mjs --write-baseline` can record a bundle baseline from a CI run.

### Changed

- **The consumer skill explains template refreshes:** `update` does not refresh `add --template` files; `--force` keeps nothing, so a repository's `env:` values and local step fixes must be carried over, and `GH_AW_VERSION` in `agentics-checks.yml` must follow the locks' compiler version.

## 1.27.0

### Added

- **Web dead code (Knip) and bundle size (size-limit) in the quality gates.** Two new checks for the web app, both run in the app's own CI from its own lockfile, with no extra token or service:
  - `scripts/check-dead-code.mjs` reads `knip --reporter json` (Knip 6, the root `knip.json` scoped to `apps/web` with the Next.js, Vitest, Playwright and Biome plugins) and counts the findings per Knip issue type. In ratchet mode a type over its committed baseline fails, and so does any unused or unlisted dependency, which is never baselined.
  - `scripts/check-bundle-size.mjs` reads `size-limit --json` (`@size-limit/file` over `apps/web/out/_next/static/chunks/**/*.js`, the root `.size-limit.json`) and the chunk directory, and holds the total to a budget of the baseline plus 10%.
- **Report first, then ratchet.** Both checks read a `mode` from `quality.config.json` (`deadCode`, `bundle`): `report`, the default, never fails CI; `ratchet` holds the committed baseline, so existing debt never blocks and only getting worse does. `since` records the day the check was introduced. Nothing flips a mode automatically: the switch is a reviewed change. A `ratchet` without a baseline is a config error, and a check that could not measure (Knip exit 2, a size-limit path that matches nothing) fails in ratchet mode instead of reading as green. `--write-baseline` records the first baseline and refuses to raise a ratchet's; `--update-baseline` only ever lowers it.
- **Facets.** The hygiene facet's `deadCode` gains an optional `web` block (`unusedFiles`, `unusedExports`, `unusedDependencies`, `unlistedDependencies`, `byType`, `baseline`, `gate`), and a new `bundle` facet (`totalJsBytes`, `largestChunkBytes`, `largestChunk`, `chunks`, `compression`, `baselineBytes`, `limitBytes`, `overBudget`, `gate`) uploads as `engineering-excellence-bundle`. `gate` is `{ mode, since, violations, failed }` for both. A repository that runs neither tool publishes the hygiene facet exactly as before. Project-Health reads the new fields from the matching schema release; update the dashboard before the apps, or it rejects a hygiene facet that carries `deadCode.web`.
- **CI templates.** `app-ci-dotnet-next` runs `Dead code (Knip)` and `Bundle size (size-limit)` in the web job after the build, uploads the reports as `web-quality`, and builds and uploads the bundle facet in the engineering-excellence job. `app-ci-node-monorepo` runs the two checks in its web job where the quality-gates scripts are installed. Each step skips with a notice until its tool is a root devDependency (`pnpm add -Dw knip@6.44.2 size-limit@14.3.0 @size-limit/file@14.3.0`).
- **The consumer skill has a "Quality gates" section**: every gate, its `quality.config.json` keys, how to read a failure and how to update a baseline without silencing it.

## 1.26.12

### Fixed

- **The train finishes a merge the gate decided on.** When the gate's verdict was `auto-merge` and the merge itself did not happen (on 1.26.8 the token could not read the workflow runs), the train held the pull request until its base branch moved. A stack child's base is its feature branch, which moves only when a child lands, so on a consumer two approved, green children sat parked for hours. The train now lands a parked `auto-merge` verdict when CI is green and the pull request does not conflict, through the same landing checks the gate uses. A stack root's verdict still waits for a person.

## 1.26.11

### Fixed

- **The train stops asking a gate that says "remediated" and pushes nothing.** A real repair pushes a commit, so exactly one `remediated` verdict is newer than the head it produced. When the gate answered `remediated` without a patch, the head did not move, the verdict reset the attempt budget, and the train sent the pull request back to repair on every tick: on a consumer, a dozen repair runs over four hours on one pull request, holding the only repair slot while another pull request waited. A second `remediated` verdict on the same head now makes the train skip the pull request, and `(repair)` gate runs count toward the attempt budget like any other gate run.
- **A stack child is dispatched even when its feature branch runs older workflows.** The router merges the default branch into `feat/N` before dispatching a child there; when that merge conflicts, the branch keeps an older `agent-implement` that may not declare an input the router now passes (`queue`), and GitHub refused the whole dispatch, so the child was lost until housekeeping noticed. The router now dispatches again without that input and warns that the branch needs the default branch merged in.

## 1.26.10

### Fixed

- **The bot tokens carry the permissions their jobs use, so the gate lands again.** 1.26.0 scoped each worker's GitHub App token to a few permissions, and several jobs needed more. The merge gate's `reserve` job could not read the pull request ("Resource not accessible by integration"), so every gate run ended red and conflict repair never started; its `conclude` job could not read workflow runs, so no auto-merge verdict landed; implement's `conclude` could not open or link a pull request or re-dispatch the router; every `incomplete` job could not read runs or re-dispatch a retry. Each token now asks for `pull-requests` and `actions` where its job reads pull requests, reads runs or dispatches a workflow. The route matrix checks each job's token against the calls it makes.

## 1.26.9

### Fixed

- **A gate that fails before its agent starts is counted, so the train stops asking again.** 1.24.4 counted only gate runs whose agent job ran, so that a gate handing a pull request back by design would not strand it. A gate whose activation failed (for example, the engine's API key secret is missing) was left out too, and the train dispatched a new gate on every tick: in a repository without that secret, 33 gate runs in two hours on one pull request, each one a runner. A failed `activation` or `pre_activation` job now counts as a gate run, for the silent-gate guard and the attempt budget.
- **An approved, green pull request lands when its gate can no longer decide.** When the gate spent its attempt budget on a head, or ran without a verdict, the train skipped the pull request even after a writer approved that exact head with CI green. The train now lands it, the same way it lands an approved pull request that a gate parked for a person.

## 1.26.4

### Fixed

- **Published work is kept even when the agent job's own outputs are empty.** 1.22.0 and 1.24.3 let implement, apply-review and the merge gate conclude when the agent job ended red after publishing, keyed on the agent job's `output_types`. When the job dies late that output can be empty although safe_outputs published the work: on a consumer an implement run pushed its branch, was refused the pull request, and `conclude` (where the pull request rescue lives) was skipped, so the issue was flagged stalled with the finished work on a branch. The three workers now also count safe_outputs' own published-item counter (`process_safe_outputs_items_succeeded`).

## 1.25.0

### Changed

- **Every agent runs as its own workflow run.** The router classifies and authorizes the event, dispatches the worker with `gh workflow run` and the App token, and ends. In the Actions tab each agent has its own entry and its own run, titled with its issue or pull request (`Agent: Implement - #42`), instead of eight called workflows drawn inside every router run. The router's `call-*` jobs are now `dispatch-refine`, `dispatch-implement`, `dispatch-triage`, `dispatch-apply-review`, `dispatch-audit`, `dispatch-docs-audit`, `dispatch-release` and `dispatch-evidence`. The merge gate is still called from the merge belt, which waits for its verdict.
  - Each worker accepts `workflow_dispatch` with the same inputs as `workflow_call`, and declares the concurrency group the router's call job held: `refine-<issue>`, `implement-queue-<queue>` (FIFO), `triage-<issue>`, `pr-feedback-<pr>`, `evidence-<pr>`, `audit`, `docs-audit`.
  - A flat implement and a stack child are one dispatch; only the ref differs. The implement queue travels as a new `queue` input.
  - Triage for a trusted actor and for an outside collaborator is one job. The outside collaborator's triage no longer re-enters the router.
  - `check-implement-pr` also treats a live `Agent: Implement - #N` run as a duplicate, except for the worker's own retry.
  - The stack in-flight check in `check-stack-branch` counts pending, waiting and requested implement runs as well as queued and running ones. A dispatched child waits its turn in its implement queue as `pending`, and a sibling labelled meanwhile would otherwise have been dispatched onto the same feature branch.
  - `check-stack-branch` has `pull-requests: read`. Without it, both of its pull request lookups got 403 and read the error as "nothing found": a blocker merged into the feature branch never counted as landed, so a child released by `land-stack-child` was held again with nothing left to release it, and an open sibling pull request never held a child back. The blocker lookup also lists the branch's merged pull requests instead of searching them, since the release arrives seconds after the merge, before the search index catches up. The route matrix now fails any job that reads pull requests with `GITHUB_TOKEN` without that permission.
  - **Fixed:** `check-implement-pr` had neither `actions: read` nor `issues: read`, so its run listings answered 403 and its `implement-pr` marker lookup failed, and the failures read as "nothing found". Its duplicate guard never held an implement back. It now has both reads, and a listing that fails logs a warning. The route matrix checks that every step listing runs with `GITHUB_TOKEN` sits in a job with `actions` permission.
  - The janitor looks for stuck pending runs in every worker's workflow.
  - `agent-audit`, `agent-docs-audit` and `agent-release` list the App in `GH_AW_ALLOWED_BOTS`, because the App is now their actor.
  - No secret travels with a dispatch. The worker reads the repository's secrets; its engine key already falls back to `FORGE_API_KEY`.
  - The route matrix has a worker dispatch section that checks, for every worker, the inputs sent against the inputs accepted, the run title, the concurrency group and queue, the App token and allowed bot, and the janitor's list.
- **The router keeps only the events that may start an agent.** The jobs that never start one move, unchanged, to three plain workflows that hear only the events they need. Every workflow runs the same classifier, checks `AGENTIC_WORKFLOWS_DISABLED`, and keeps its concurrency groups and run titles. A push to a pull request, a CI completion and the hourly tick no longer open a router run.
  - `agentics-housekeeping.yml`: `housekeeping`, `audit-close` and `cleanup-artifacts`, on their crons (`23 */6 * * *`, `43 3 * * *`, `0 6 * * *`), with the `HOUSEKEEPING_*`, `DEPENDABOT_*` and `AUDIT_STALE_AFTER_DAYS` settings.
  - `agentics-merge-belt.yml`: the merge train, `merge-approved`, `reconcile-bot-pr-runs` and the call to the merge gate. It hears CI completions (`workflow_run`), merges, approvals and the hourly cron (`17 * * * *`), and carries `MAX_GATE_ATTEMPTS`, `MERGE_TRAIN_*` (except the hold label) and `REFINE_ANSWER_TIMEOUT_HOURS`.
  - `agentics-pr-plumbing.yml`: `bot-approve`, `land-stack-child` and `stack-landed`. It hears pull requests opened, pushed, reopened, labelled and closed. The router now hears only `labeled` (for the `merge-gate` label) and `closed` (for evidence).
- **Old entry points still work.** The router still accepts `operation=housekeeping`, `audit-close`, `cleanup-artifacts`, `merge-gate`, `merge-train` and `reconcile-bot-pr-runs`, and a person adding the `merge-gate` label, and forwards each to the file that owns it. The `merge-gate` forward uses the App token: the classifier turns a `merge-gate` dispatched by `github-actions[bot]` into a merge train tick, so a forward sent with `GITHUB_TOKEN` would never reach the gate.
- `merge-train.sh` dispatches the gate in `agentics-merge-belt.yml` and looks for live gates in both files, so a gate run queued before the update still counts. The housekeeping sweep reads stuck runs from both files and ticks the train in the belt.
- **`workflows update` installs and fills the new files.** On the first install each file takes the values the repository had set in its router, and the moved keys are removed from the router. `CI_WORKFLOW_NAME`, `TRUSTED_BOTS`, `MERGE_TRAIN_HOLD_LABEL` and `UNATTENDED` stay in the router and are copied into the new files on every update, so the router is still the place to change them. `CI_WORKFLOW_NAME` is also written into the belt's `workflow_run` trigger. A repository without the merge gate gets a belt without the gate's jobs and a router without the forwarder.
- `verify-route-matrix.sh` reads each moved job from its new file and has a section per file that asserts both halves of the move: the job exists in exactly one file, the triggers and run titles moved with it, the shared values agree, and the forwards exist.
- **What 1.21.0 to 1.24.5 changed in the moved jobs lives in their new files.** `HUMAN_REVIEW_TIMEOUT_HOURS` and its `human-review-timeout-hours` input belong to `agentics-merge-belt.yml` and leave the router with the other train settings. Refine's auto-accept, which finds its questions by their visible prefix, runs in the belt. The train looks for a live apply-review run in the router and in the worker, and counts only gate runs whose agent ran, in both gate files.
- **`agent-audit` and `agent-docs-audit` can search issues when the router dispatches them.** Their `skip-if-match` search runs in `pre_activation` with the run's own token. Called from the router the token came from the caller; dispatched, it is empty, and on a private repository GitHub refuses the search ("The listed users and repositories cannot be searched"), so the audit failed before it started. Found on Hermes. Both workers now give `pre_activation` `issues: read` (`on.permissions`), and the route matrix fails any worker that uses `skip-if-match` without it.
- **The bot login reaches the split-out files too.** `agentics-merge-belt.yml`'s `TRUSTED_BOTS`, `bot-approve`'s `if:` in `agentics-pr-plumbing.yml`, and `GH_AW_ALLOWED_BOTS` in `agent-audit`, `agent-docs-audit` and `agent-release` read `vars.BOT_LOGIN` with the same default as the router and the other workers.

Downgrading below 1.25.0 needs care: an older CLI does not know the new files and leaves them in place, so their jobs would run twice. Delete `agentics-housekeeping.yml`, `agentics-merge-belt.yml` and `agentics-pr-plumbing.yml` from `.github/workflows/` after the downgrade.

## 1.24.6

### Fixed

- **Housekeeping picks up implement work nothing else will.** An issue could carry `implement` with nothing ever coming for it: a hand-over dispatch from refine that was lost, or a failed attempt whose retry never ran. With no working, stalled, review or pr-pending label, no stack hold, no open blocker, no open pull request and no live run, no event and no sweep looked at it again; on a consumer three stack heads and one retried story sat that way for two days. Housekeeping now sends such an issue back through the router, after the usual retry wait and at most once a day per issue, with a comment saying why.

## 1.24.5

### Fixed

- **A stack child the merge train lands is closed.** GitHub closes a pull request's linked issue only when it merges into the default branch, and the merge gate closes a stack child's issue itself when it merges one. Since 1.22.0 the train also lands an approved pull request on its own, and for a child that lands in its feature branch nothing closed the issue: the finished child stayed open and the stack root was never gated ("its stack still has 1 open child issue"), until housekeeping's six-hourly sweep. On a consumer the engine's and the evaluation harness's roots waited that way. After landing into a non-default branch the train now closes the issue the pull request names and clears its working labels.

## 1.24.4

### Fixed

- **A gate that hands a pull request back no longer strands it.** When the CI run the train passed to the gate judged an older commit and CI was still running on the new head, the gate handed the pull request back before its agent started, leaving no verdict and no attempt (by design). The train counted that run anyway, called it "a gate that ran and left no verdict or attempt", and never offered the pull request again on that head: on a consumer, an approved, green pull request sat waiting. The train now counts only gate runs whose agent job ran, for the silent-gate guard and for the attempt budget alike.

## 1.24.3

### Fixed

- **Apply-review and the merge gate keep what the agent published when its job ended red.** The engine can exit non-zero after the agent has written its output, and safe_outputs still publishes it; both workers then skipped validation and `conclude`, so the push the agent made was never applied and the run was reported incomplete. On a consumer, a reviewer-requested fix was lost this way and had to be applied by hand. Validation now runs whenever safe_outputs succeeded and the agent produced output, and `conclude` follows the validator's verdict, as implement has done since 1.22.0. A run that produced nothing still goes to `incomplete`.

## 1.24.2

### Fixed

- **Evidence no longer strands a stack root.** After a stack child merged, the evidence job committed its screenshots beside the plans on the branch the child merged into, with `[skip ci]` and the run's own token. That branch is the head of the stack's root pull request, so the root's newest commit never had a CI run, its required check never reported, and the root stayed blocked even with an auto-merge verdict (five roots on one consumer). Screenshots are now archived only on the default branch; a child's run says it will be archived when its feature merges, and the root's own evidence run replays every plan the stack carries.

## 1.24.1

### Fixed

- **The merge train no longer updates a stack root while its children are open.** 1.22.0 brought a root behind its base up to date with update-branch, and every update started the root's full CI: on a consumer, four full root runs sat in the runner queue ahead of the child work that was the point, for pull requests that could not merge until their children landed. A root with open children is now passed by entirely. GitHub reports a conflict without an update, and the digest (1.24.0) names a conflicting root.

## 1.24.0

### Added

- **The "Needs a human" digest names what only a person can do now.** Two new entries:
  - A stack root whose branch conflicts with its base while children are still open. The merge train keeps a clean root current (1.22.0), but a conflict needs a hand merge into the feature branch: the agent's push of a base merge is refused whenever the base carries workflow files or lockfiles. Until now such a root sat silent until a person happened to look.
  - The pull requests the review timer (1.23.0) merged in the metrics window, under "Merged on the review timer, worth a read", so the decisions the machine took on someone's behalf can be read and reverted afterwards.

## 1.23.2

### Fixed

- **Apply-review keeps a fix whose comment left out the pull request number.** The worker's comment target is `"*"`, so each `add_comment` names its pull request in `item_number`. An agent that left it out wrote a correct fix and a correct "Review outcome: implemented" comment, and the validator, which only counted comments addressed to the pull request, called the output invalid: the fix was never pushed and the pull request was flagged as stalled (seen on a consumer's stack root, twice, on a transaction fix the reviewer had asked for). A comment with no `item_number` now goes to the worker's pull request, both in the validator and when it is posted (`apply-agent-output` and `apply-agent-comments` take an optional default number).

## 1.23.1

### Fixed

- **The merge train asks apply-review once per change request.** A dispatched apply-review run was titled `dispatch: apply-review`, with no pull request number, so the train (1.22.0) could not see one already queued behind the fleet and would dispatch another on every tick until the first ran. Dispatched apply-review runs are now titled `Agent: Apply Review - PR #N`, and the train skips a pull request that has one waiting or running. Found by replaying the train against a consumer's open pull requests before rolling it out.

## 1.23.0

### Added

- **A human-review verdict can time out, like refine's questions.** New router setting `HUMAN_REVIEW_TIMEOUT_HOURS` (merge-train input `human-review-timeout-hours`), in working hours, Monday to Friday. When a pull request the merge gate handed to a person (`human-review`) gets no review and no comment from anyone in that time, the gate's own review stands: the train lands it if its CI is green and it has no conflict, and labels it `auto-decided` so it is easy to find and revert. Anyone speaking after the verdict stops the clock. `owner-review` (protected paths, owner paths, high blast radius) never times out. The default is `"0"`, which waits for a person as before; a repository that runs unattended sets it (for example `"6"`).

## 1.22.0

Fewer places where the loop waits for a person. Each change below replaces something a supervisor had to do by hand on a consumer during two days of unattended running.

### Fixed

- **A pull request the run could not open is opened anyway.** When the repository does not let GitHub Actions create pull requests, gh-aw pushed the agent's branch, was refused the pull request ("GitHub Actions is not permitted to create or approve pull requests"), and filed the work as a fallback issue. The implement rescue now finds the branch gh-aw pushed, checks its tree is exactly the agent's work, and opens the pull request with the App token, which that setting does not bind; it closes the fallback issue. A base that moved under the run is still rebased first, as before.
- **A run that published its pull request request concludes, even if the agent job failed.** The engine can exit non-zero after the payload is written; safe_outputs still publishes it. `conclude` (where the rescue lives) used to require a green agent job, so `incomplete` took over, called it a failure and retried the whole implementation. One consumer issue was implemented three times this way. `conclude` now runs whenever safe_outputs succeeded and the agent asked for a pull request, and `incomplete` stays out of it.
- **Housekeeping never re-implements work that exists.** A stalled `implement` issue with an open pull request that closes it is moved to `pr-pending` instead of being retried. A stalled issue whose implement run pushed a branch (`…issue-N…`) that never had a pull request gets one, from the newest such branch.
- **The route matrix's stack checks no longer fail at random.** A `printf | grep -q` under `pipefail` failed whenever grep exited before the writer finished; it reads a here-string now.

### Changed

- **A stack root is gated once, when its stack is complete.** The merge train used to dispatch the gate on a root after every child landing, and the gate answered "blocked: the other children are missing" each time. It now skips a root whose child issues are still open (sub-issues first, the `split-parent` marker as fallback; a listing that fails counts nothing, so the root is gated as before).
- **A stack root is kept up to date while its children are open.** When a root is behind its base and has no conflict, the train brings it up to date with GitHub's update-branch, which merges the base in on GitHub's side. The children then merge into a current branch, and nobody has to ask an agent to merge `main`, a push the protected-files rule refuses whenever `main` carries workflow files or lockfiles.
- **The merge train answers reviews whose event never reached the router.** Reviews submitted through the API sometimes start no router run. A pull request whose gate verdict is waiting for a person, approved by a writer on its current head and green, is now landed by the train. A writer's change request newer than the head commit with no apply-review run after it sends the pull request to apply-review.

## 1.21.7

### Fixed

- **Apply-review reads the summary of a review.** "Request changes" from the review box puts its whole numbered list in the review's summary body, with no thread and no inline comment. The worker told the agent the whole conversation was on disk, but its collection step wrote only the threads, the inline comments and the conversation comments, so such a review read as "no feedback": the agent answered "nothing to apply" and pushed nothing, and the pull request stayed blocked on a change request nobody was acting on (seen on three pull requests of one consumer, five runs). The step now also writes `reviews.json` (id, author, state, body, commit) and the prompt names it: a human's `CHANGES_REQUESTED` review with a body that lists requests is actionable unless the same person approved afterwards or a later commit already does it. The route matrix asserts the fetch, the file name and the rule.

## 1.21.6

### Fixed

- **A stack child whose merge gate failed once is retried again.** GitHub links `Closes #N` only on pull requests into the default branch, so a stack child (into `feat/N`) has no linked issue. The merge train looked for the gate's attempt notes only there, missed the one the failed gate left on the issue, and read the run as a gate that did nothing: the child was skipped on every tick ("its gate already ran on this head and left no verdict or attempt") and never merged. The train now reads `Closes #N` from the body, as the gate already does. The route matrix asserts it.

## 1.21.5

### Fixed

- **Platform conformance compares with the template, or says it did not.** The template repository is private, and the conformance job had only `GITHUB_TOKEN`, so every run printed "cannot read … owned files were not compared with the source" and then "✓ owned files match the template". Now:
  - The job mints the bot App token (`BOT_APP_ID`, `BOT_PRIVATE_KEY`, new optional `workflow_call` secrets) and hands it to git through process-scoped config.
  - With that token, `check-platform-conformance.mjs --require-source` makes an unreadable template a failure.
  - Without a token (Dependabot, or a caller that passes no secrets) the job warns that it did not compare, and the script no longer prints "owned files match" when it compared nothing.
  - A deploy pipeline that calls the CI with `uses:` passes the two secrets; the platform template's `app-deploy.yml` does so from its next version.

## 1.21.4

### Fixed

- **Refine's proposed answers are taken again, by thumbs-up or after the timeout.** The router's step looked for the `<!-- agent-refine -->` marker in refine's questions, but gh-aw strips HTML comments from safe-output comments, so it never found any: issues with accepted or timed-out questions stayed parked (seen in Bots, Odyssey and a Labs repository). It now also matches refine's visible `Refinement update` prefix. The route matrix asserts it.

## 1.21.3

### Fixed

- **Implement can spawn `planner-sub` again.** agent-harness before 3.12.1 generates `resource: *` in the planner agents; a bare `*` is a YAML alias, so opencode dropped their `mode` and refused to spawn them ("Agent planner-sub cannot run as a subagent"). 1.20.2 quoted the generated files, but the harness plugin rewrites them when opencode starts, so the fix never reached the agent. The CI setup now quotes the value in the plugin's generator (`pc-subagent-tiers-core.js`) before the sync, and fails the step if it cannot. Verified in a consumer: the same patch took the implement run from the spawn error to a planner-sub and backend-engineer run and an opened pull request. The route matrix asserts it.

## 1.21.2

### Fixed

- **The platform template sync installs copier on the self-hosted runners.** Their Python has no `python3-venv`, so the sync's last fallback, `python3 -m venv`, failed: no app had ever synced a template version through the workflow. Where neither `uvx` nor `pipx` is present and `ensurepip` is missing, `platform-template-sync.yml` now downloads uv `UV_VERSION` (0.13.5), checks it against `UV_SHA256` and runs copier through `uvx`. The route matrix asserts the pin, the check and the guard.

## 1.21.1

### Fixed

- **The test timings parser passes the consumers' SAST.** `scripts/lib/test-timings.mjs` built a `RegExp` from a variable to read a `.trx` attribute, and Semgrep's `detect-non-literal-regexp` (a blocking rule in every consumer's SAST job) failed the first app that installed 1.21.0. It now reads every attribute of a tag with one literal pattern.
- **This repository runs the consumers' SAST on what it ships.** A new CI job scans `loops/actions` and the quality-gates and platform-template scripts with the same blocking rule sets and exclusions the consumers use, so such a finding fails here before it reaches an app.

## 1.21.0

### Added

- **Test timings in the .NET CI.** Every test step of `app-ci-dotnet-next.yml` writes a `.trx` report, and a new `Test timings` step puts where the time went in the job summary: per test project the wall time, the summed test time and the average number of tests running at once, then the slowest classes (with the time of their first test, where a class fixture's setup is paid) and the slowest tests. `scripts/test-timings.mjs` and `scripts/lib/test-timings.mjs` ship with the quality gates, with their `node:test` suite. It never fails the job.
- **A ruleset that requires `Full CI`.** `loops/templates/rulesets/main-required-checks.json` requires `Full CI` on the default branch, with repository admins able to bypass it. Without a required check nothing stopped a merge while a job was red.
- **Side workflows block a landing.** `land-pull-request/side-checks.sh` refuses a head whose `Agentics checks` run (or any workflow in `SIDE_CHECK_WORKFLOWS`) failed or is still running. Both merge points call it (`land-pull-request` and `merge-agent-pr`), and the merge train holds such a pull request instead of dispatching a gate. That workflow runs only when workflow files change, so no ruleset can require it, and the CI verdict the train reads never included it. 1.20.0's release button merged into three apps with its workflow lint red that way.
- **`CI_JOBS_PER_VM`** on the runner scaler: queued CI/Deploy jobs per VM, default 4 (unchanged). Lowering it shortens CI queues at the cost of more VMs. The runners README no longer describes `MAX_VMS` as a compile-time 2.

### Changed

- **`Full CI` needs every blocking job.** In both CI templates it now also needs the scans (TruffleHog, Trivy, Semgrep), and in the .NET template the Markdown, repository and platform conformance checks, so the one required check covers them.

## 1.20.2

### Fixed

- **`planner-sub` can be spawned again.** `agent-harness` before 3.11.3 wrote `resource: *` into the generated `plan.md`, `planner.md` and `planner-sub.md`. A bare `*` is a YAML alias, so the frontmatter did not parse, opencode dropped each agent's `mode`, treated it as primary and refused to spawn it (`Agent planner-sub cannot run as a subagent`). The implement worker mandates `planner-sub` for propose and archive, so a run either recovered by luck or ended with nothing and a stalled issue. The shared CI setup (`opencode-ci.md`) now quotes the value in the generated agent files before opencode reads them, and fails with a clear error if one is still unquoted. It is a no-op once the repository takes the harness fix. Needs no action from consumers beyond `workflows update`.
- **Implement stops at the first spawn error.** Where the prompt said to report when `planner-sub` is not in the task tool's list, it now also covers an error on spawning it, and forbids retrying with `planner` or another agent. A run used to spend seven minutes and ten errors on the fallbacks before giving up.

## 1.20.1

### Fixed

- **The Release to production button passes actionlint.** The release worker's `deploy` input is now a `boolean`, and `release-to-production.yml` passes `deploy: true`. Before, it passed the string `"true"`, which actionlint reads as a bool and refuses for a `string` input, so every consumer's workflow lint failed on the installed button. The route matrix asserts that both sides are boolean, since this repository's own actionlint pass cannot see the consumer's compiled lock.

## 1.20.0

### Added

- **Release to production, one button.** The `release` route now installs `release-to-production.yml`: Actions, Release to production, Run workflow, with a `bump` input that defaults to `minor`. It runs the release worker directly with `deploy=true`, as the router's call-release job does, because the router's `workflow_dispatch` is already at GitHub's ten-input limit; the release worker then writes a `<!-- release-deploy -->` marker and a visible notice into the release pull request, which auto-merges as before. `release-tag.yml` tags it and, finding the marker, starts `DEPLOY_WORKFLOW` (default `app-deploy.yml`) on the new tag with `GITHUB_TOKEN`; a missing deploy workflow is a warning, not a failure. The marker and the notice stay out of the published release notes. A `pro` environment with required reviewers still asks a person before production. A release started from the router alone still tags without deploying.

## 1.19.0

### Added

- **`BOT_LOGIN` repository variable: the workflows trust the repository's own GitHub App.** The bot login was hard-coded as `platform-devbox[bot]` in the router's `TRUSTED_BOTS`, in every worker's `GH_AW_ALLOWED_BOTS` and in `bot-approve`'s `if:`, which is package code a consumer cannot override. A repository whose `BOT_APP_ID` is another App was silently untrusted: after a person added `refine`, the App's `bot-working` label left `authorize.outputs.trusted` false, `call-refine` skipped, and the issue stayed at `refine,bot-working` with no comment and no error (#527). All three now read `vars.BOT_LOGIN || 'platform-devbox[bot]'`; set it with `gh variable set BOT_LOGIN --body '<app-slug>[bot]'`. A repository on the Platform App needs no change. The route matrix runs the router's `authorize` step with the variable set and unset, checks `bot-approve` and every worker resolve it, and fails a second spelling or a bare literal.

### Fixed

- **A failed harness preflight is reported as configuration, not as a provider outage.** When the agent job stopped in `Sync harness agents and print model routing` (`sync-agents.mjs --strict` exits 1 with no specialist `*-engineer.md`) or in the CI provider merge, the run ended in a minute, read as a short run, was commented as "what a provider outage looks like" and retried five times, each failing the same way (#527). `decide-agent-retry` now reads the failed step's name from the jobs API; `classify-failure.sh` names those steps `configuration`, which is never retried, whatever the duration. Refine, implement, triage and apply-review park it with `review` but not `stalled` (the janitor would retry it) and post one comment naming the step and the fix (`/make-engineer` for the missing templates). The action gains `failed-step` and `reason` outputs.

## 1.18.1

### Fixed

- **`capture-mockup.mjs` uses literal regular expressions.** It built one from a variable, which the family's blocking Semgrep scan reports as `detect-non-literal-regexp`, so every consumer that installed 1.18.0 failed SAST on the vendored action.

## 1.18.0

### Added

- **Refine draws a UX mockup for frontend work.** A standard-path story whose work units change files matching the new `MOCKUP_PATHS` (default `apps/web/**`) gets a mockup from the harness skill `pc-plan-mockup` (agent-harness 3.11.0): one self-contained HTML file built from the repository's own `DESIGN.md` tokens, with every region mapped to the real component to build it with. A mockup a person already published with `/plan-mockup` is kept instead. Two new jobs with no model, `mockup_render` and `mockup_publish`, check it against its contract, render it at 1440 and 390 pixels wide in the Playwright image with no network, and push it to the `mockups` branch at `issue-<number>/`. Conclude then stamps a `UX mockup` section on the issue with the picture, the link and the component table, re-stamped on every pass, and on each split child with the sections its `Mockup sections:` line names. Neither job can fail a refinement.
- **Implement reads the mockup as intent.** A `load-mockup` step copies the issue's mockup (a split child's parent's) to `/tmp/gh-aw/agent/mockup/`, and the prompt says to build with the components its table names and never copy its markup. The merge gate never counts a visual difference from the mockup as a finding or an unmet criterion, and does count copied mockup markup.
- **Evidence shows the mockup next to the result.** The evidence comment adds the mockup the closing issue was refined with, so a reviewer judges the experience against the intent.
- **`platform-mockup-markup-in-code` Semgrep rule** in the quality-gates bundle: fails a pull request that carries a mockup's `data-mockup-section` or `data-component` references. `app-ci-node-monorepo` now passes `--config .semgrep/` when the folder exists, so the family rules run there too.
- **`capture-mockup` and `load-mockup` composite actions.**

### Fixed

- **Route matrix.** The check that every CI template hands a pull request's verdict to the merge train skips templates that never run on a pull request; `quality-mutation.yml` made it fail on main since 1.17.0. The implement base-branch check no longer races SIGPIPE under `pipefail`.

## 1.17.1

### Changed

- **Implement keeps the end-to-end tests in step.** The implement worker still does not run end-to-end suites in its sandbox, but a change that moves, renames or removes something a person clicks or reads now updates every end-to-end test that uses it in the same pull request. This matters most where the suite runs only at night: there the pull request stays green and the next morning's run fails with no author attached (Pliny-Bot #1506, ten journeys). The worker also no longer claims that CI runs every suite on the pull request, which is not true in such a repository.

## 1.17.0

### Changed

- **Mutation testing no longer runs on pull requests.** `app-ci-dotnet-next` drops `Mutation (.NET, diff)` and `Mutation (web, diff)`, and `app-ci-node-monorepo` drops `Mutation (web, diff)` and `MUTATION_THRESHOLD`; `Full CI` and `Dispatch merge gate` no longer need them. Stryker over one changed React page took 15 minutes on an Odyssey pull request (the dry run alone reran the 710-test suite) and then failed the run on Stryker's own `break` threshold. The per-change gate is the coverage floor, as in Atlas. A repository that made either job a required status check must drop it from the ruleset.

### Added

- **`quality-mutation` template**: the weekly out-of-band mutation run Atlas uses, as `.github/workflows/quality-mutation.yml`. A Saturday cron plus `workflow_dispatch` with a `scope` input; one Stryker.NET job per `DOTNET_SCOPES` entry (run per project, `perTest` asserted), one StrykerJS web job, each gated by `check-mutation.mjs` on its `quality.config.json` floor, then the `engineering-excellence-mutation` facet for a full run on main. `workflows add --template quality-mutation`; needs `quality-gates`.

## 1.15.0

### Changed

- **Refine no longer refuses large issues.** The `size_guard` job, the `refuse_big_issue` job, the `REFINE_MAX_BODY_CHARS`, `REFINE_MAX_WORK_UNITS`, and `REFUSE_MARKER` env vars, and the `measure-issue-size` step in the refine worker are all removed. Refine now accepts any issue implement accepts — they consume the issue identically (`load-issue-context` → `ISSUE_CONTEXT_PATH` JSON), and there was never a reason to gate one on the input size and not the other. The failure the gate existed for (Pliny-Bot #305: the model writing one giant refined body and dying at the provider's 32K single-response output cap) is bounded on the OUTPUT side by the split mechanism (estimate `>= 8` writes `<= MAX_SPLIT_CHILDREN` small child bodies, one per turn), the prompt's "tighten the body" rule, plus `max-turns` and `max-ai-credits` — none of which depends on the input size. The old `8000`/`24` limit (and a `100000`/`150` step considered on the way) just re-created the asymmetry that mis-routed Bots #1357 (a 23,388-char UX contract) to implement, which read it as nothing-to-do and emitted `noop`. `verify-route-matrix.sh` drops the assertions that required refine to carry a gate; the `measure-issue-size` action stays for the audit workers, whose own `AUDIT_MAX_*` limits are about how they file, not about what refine reads.

### Fixed

- Refine validator: a draft body paired with a 'Refinement complete' comment is `invalid` (a self-contradiction), not `questions`. Regression from the 1.14.1 `has_draft_body` fallback.
- Silenced SC2016 shellcheck false positive on a JSON test fixture carrying literal markdown backticks.
- Removed the stale `agentics-error-report` template entry left by #503 (fleet error reporting removal).

## 1.14.0

### Changed

- The implement worker lets `harness.json` drive the tiers (`plan=glm-5-3`, `build/fast=glm-5-2`) instead of pinning every tier to one model. It spawns `planner-sub` for propose and archive, and the pre-agent setup runs `sync-agents` and `harness-doctor` so the task enum includes the generated agents. `verify-route-matrix.sh` asserts `subagent_type: planner-sub`.

## 1.13.1

### Fixed

- `merge-dependabot` reads with the workflow token and writes with the App token. 1.13.0 did everything with the App token, and where the App installation holds no Checks permission (Project-Health-Platform) every run failed on the first check-runs read with `403 Resource not accessible by integration`. The action takes a new `read-token` input, default `GITHUB_TOKEN`, for the pull requests, commits, comments, check runs and commit statuses; approve, merge, the rebase comment, the branch delete and the post-merge dispatch stay on `token`, so a merge still starts the push workflows. The `dependabot-merge` template passes `read-token: ${{ github.token }}` with `checks: read` and `statuses: read`, and the router's `housekeeping` job now grants `checks: read` and `statuses: read` and passes the same.
- A read that is still refused no longer fails the run. That pull request is skipped with a `::warning::` naming the missing permission, for example `cannot read checks: grant Checks: read to the App or the workflow token`, the same line heads the job summary, and the next pull request is judged. Any other API failure still turns the run red.
- `verify-route-matrix.sh` asserts the router's Dependabot merge reads with `GITHUB_TOKEN` and that the `housekeeping` job grants `checks: read`.

Existing installs keep reading with the App token until `workflows update` refreshes them.

## 1.13.0

Includes 1.12.1 (the audit's report and stories under refine's size gate), so publishing 1.13.0 ships both.

### Added

- Dependabot auto-merge. The new `merge-dependabot` action squash-merges the open Dependabot pull requests whose checks are all green, at the head commit it judged, and deletes their branches. Only a pull request Dependabot opened, on a `dependabot/` branch of this repository, targeting the default branch, not a draft, without `do-not-merge`, `blocked`, `human-review` or the hold label, and with every commit authored by Dependabot, committed by GitHub and signature-verified, is touched. A failing check leaves it open and listed in the job summary; a pending one waits for the next run; one behind or conflicting gets a single `@dependabot rebase` per head commit; one with no checks at all is merged once its head is an hour old. API calls only: nothing of the pull request is checked out or run, and no model decides. At most 5 merges a run; every run writes a table of what it merged, skipped and why.
- The router's six-hourly maintenance run (`housekeeping`, `23 */6 * * *`) runs it as its last step with the App token, so a merge starts the default branch's push workflows. No new cron or route. `DEPENDABOT_MERGE` (`all`, `minor`, `patch` or `off`, default `all`: CI is the gate) and `DEPENDABOT_MERGE_WITHOUT_CHECKS` (default `true`) are new values in the router's `env:` block; a repository variable `DEPENDABOT_MERGE` overrides the file. A grouped update counts as its highest bump.
- `dependabot-merge` template, opt-in with `workflows add --template dependabot-merge`, for a repository without the router: `.github/workflows/dependabot-merge.yml`, every six hours and on dispatch, plus the action it calls. It uses the Platform App token when `BOT_APP_ID` and `BOT_PRIVATE_KEY` exist and `GITHUB_TOKEN` otherwise; a `GITHUB_TOKEN` merge starts no other workflow and cannot merge a change to `.github/workflows/`. A bundle can now carry actions from the catalog, which do not count towards whether the bundle is installed.
- `docs/dependabot-merge.md`: where it runs, what it merges, the configuration, the security model and how to turn it off.

### Fixed

- The docs audit's issues reach refine. It filed one report of every finding labelled `refine`, the shape the audit dropped in 1.12.1, and refine refused it once it grew past the size gate. It now files like the audit, through the same `file-audit-issues` step: a compact tracking report labelled `docs-audit` and never `refine`, and one story per top-3 finding labelled `documentation` + `refine`, linked under the report. Every body is measured with `issue-size.cjs` against `DOCS_AUDIT_MAX_BODY_CHARS` (6000) and `DOCS_AUDIT_MAX_WORK_UNITS` (18) and trimmed to fit before anything is filed. `file-audit-issues` takes a `report-title` pattern for this.
- The `app-ci-dotnet-next` and `app-ci-node-monorepo` merge-train dispatch skips Dependabot's pull requests. Dependabot's runs get a read-only token, so the dispatch failed and held every Dependabot pull request red. Existing copies of those templates keep the old condition until they are reinstalled.

### Changed

- `workflows update` in a repository that holds only bundle templates, with no router and no worker, refreshes those bundles and installs nothing else. It used to install the whole catalog, router included.

## 1.12.1

### Fixed

- The audit's issues reach refine again. Since refine's size gate arrived (0.28.0), every audit filed one issue holding every finding and three stories with Gherkin, labelled `refine`, and every one was over the gate: refine refused all of them from 2026-09-21 on (Lyceum #36 the first, Numa #826 at 22,034 chars and 35 work units the latest), so no audit was refined or implemented in any repository. The audit now files a compact tracking report, labelled `audit` + `bug` and never `refine`, with one entry per finding (`file:line`, problem, fix), and one issue per top-3 story, labelled `bug` + `refine`, linked under the report as a sub-issue, listed in it as a task, and pointing back to it. A story already tracked by an open issue with the same title is listed against that issue instead of filed again, and running the step again reuses what it filed without restarting refine.
- Every audit issue is measured before it is filed, with the rule refine's guard applies, and has to fit `AUDIT_MAX_BODY_CHARS` (6000) and `AUDIT_MAX_WORK_UNITS` (18), three quarters of refine's limits. A body over them is trimmed: a story from the end with its open code fence closed, the report by cutting every finding to a share of the budget so all of them stay listed. A report written the old way is split, its "To implement" section becoming the stories. The audit is staged (`create-issue: max: 4`) and the new `file-audit-issues` action does the filing.

### Changed

- Refine's size guard measures with the new `measure-issue-size` action, which reads `issue-size.cjs`, the rule the audit also uses, instead of its own shell. The counts are the same: UTF-8 bytes of the title, a blank line and the body, and one work unit per `-` or `*` bullet line.

## 1.12.0

### Added

- The platform contract, `.platform/contract.yml`: an open file in which a repository names the template it receives shared code from (`source`), the paths that template owns (`owned`), its exceptions file and how it syncs (`sync.marker`, `sync.version`, `sync.update`). `docs/platform-contracts.md` documents the format with a neutral example, what this package does with each field, and that other tools may read the same file while none is required.
- `check-platform-conformance.mjs --compare`: fetches `source.url` at the version `sync.version` records and fails an owned file that differs or is missing, unless an unexpired exception covers it. When git cannot read the template, it says so and runs the other checks. `--contract` prints the resolved contract for a workflow.

### Changed

- `platform-template` is template-agnostic. The conformance script reads the contract with its own small parser, and an invalid one fails with one error naming the file and the field. A template sync is a pull request that changes `sync.marker` or moves `sync.version`, and messages name `source.name` and `source.changes` instead of Kitchen-Sink. The repository whose `origin` is `source.url` is the template itself and passes.
- `platform-template-sync.yml` runs `sync.update` and opens or updates one pull request from `platform/template-sync`, titled with the new version. It installs copier only when the command starts with `copier`; any other command is the repository's to provide. Without a contract, in the template itself or without `sync.update` it does nothing.
- `app-ci-dotnet-next`'s `Platform conformance` job runs where a contract exists, or the legacy `.copier-answers.yml` with `.platform/manifest`, and compares the owned files with the template.
- `.copier-answers.yml` with `.platform/manifest` and no `contract.yml` is read as the contract it implies, so 1.11.0 installs keep working. `.copier-answers.yml` alone is no longer a contract: the guard passes such a repository instead of failing it for a missing manifest.
- `docs/family-templates.md` keeps the quality gates, the gates CI and the Dependabot settings, and points at `docs/platform-contracts.md` for the template sync and the guard.

## 1.11.0

### Added

- `quality-gates` template, opt-in with `workflows add --template quality-gates`: Kitchen-Sink's coverage, complexity, duplication and mutation gates, the Engineering Excellence facets and their schema, `scripts/lib/*` with its tests, `dast-wait-stable.sh`, the Semgrep hygiene rules as `.semgrep/platform-hygiene.yml`, `.jscpd.json` and `.zap/rules.tsv`. The floors moved out of code into the app's `quality.config.json`; baselines stay app files and are never installed.
- `platform-template` template, opt-in with `workflows add --template platform-template`: `.github/workflows/platform-template-sync.yml`, a weekly `copier update` against the Kitchen-Sink template that opens one pull request per new tag, and `scripts/check-platform-conformance.mjs`, which fails a pull request that changes `.platform/manifest` paths outside a sync or an unexpired exception, conflict markers, and expired exceptions. Both do nothing without `.copier-answers.yml`.
- Bundle templates: several package-managed files that keep the ownership header, are stamped like the catalog, and are refreshed by `update` only where one of their files carries the header. A repository with its own headerless copies of the same paths, such as Atlas or Pliny-Bot, gets nothing from `update`, with or without `--force`.
- `docs/family-templates.md`: the templates, the `quality.config.json` schema, the gates CI settings and the Dependabot settings family apps need.

### Changed

- `app-ci-dotnet-next` is now the platform family's gates CI, reconciled from the Kitchen-Sink, Numa, Odyssey and Hermes `app-ci.yml` with Kitchen-Sink's as the base: CI depth, change scope, the engineering gates and facets, optional E2E, the `Platform conformance` job and the `dispatch-merge-gate` handoff to the merge train. Everything that differed between the apps is a top-level `env:` value or a floor in `quality.config.json`. It stays an opt-in, single-file template.
- The CLI's vitest run is scoped to `cli/src`, so the `node:test` suites the templates ship are not collected from the generated payload.

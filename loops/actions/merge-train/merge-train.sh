#!/usr/bin/env bash
# Managed by @plainconceptsplatform/workflows. Source: loops/actions/merge-train/merge-train.sh. Update with `workflows update --force`; consumer edits may be overwritten.
# Move the merge train: look at every open pull request, oldest first, and do for each the one
# thing it needs, with merges one at a time and repairs in parallel.
#
# The belt this replaces dispatched the gate for every eligible pull request at once. Each gate
# then resolved its branch against a default branch the gate ahead of it was about to move, so a
# night of ten pull requests became ten repairs, ten CI runs and ten more gates after every merge,
# and a verdict that parked a pull request held it however stale it went.
#
# What races is a merge, because it moves the default branch under everyone else. A repair (a gate
# handed red CI) pushes to its own branch and can never merge, so it races nothing. So:
#   merge    one at a time, the oldest ready pull request first; nothing behind a pull request that
#            is waiting on its CI, or behind a gate that may merge, merges or is brought up to date
#   repair   a red or conflicting pull request goes to the gate at once, up to MAX_REPAIRS together
#   approve  its CI is waiting for approval and a trusted bot opened it
#   update   it is green but behind the default branch: merge the default branch in, CI reruns
# A pull request a person has to decide on, or that carries the hold label, is skipped, so it never
# blocks the line. Ticks come from every merge, every CI completion, every finished gate, and the
# hourly schedule as the fallback.
#
# `train_move` is pure, so the route matrix sources this file and exercises the same decision the
# train runs. Everything below it reads GitHub and acts.

set -euo pipefail

# Facts in, one move out. Every input is a plain string the I/O layer measured:
#   HOLD               true when the pull request carries the hold label
#   REVIEW_DECISION    GitHub's review decision (CHANGES_REQUESTED holds it for its author)
#   PARK               none, or held when a standing gate verdict covers this head
#   ATTEMPTS           failed gate attempts on this head; MAX_ATTEMPTS is the budget. Counts the
#                      larger of the attempt comments and the gate runs, so a gate that fails
#                      without a comment still spends it
#   REMEDIATED_ON_HEAD remediated verdicts newer than the head commit; a real repair leaves one
#   SILENT_GATE        true when a gate already ran on this head and left no verdict and no attempt
#                      comment: it declined, or died before it could say so. Handing it the same
#                      pull request again reproduces that, a hot loop with every tick
#   MERGEABLE          MERGEABLE, CONFLICTING or UNKNOWN
#   CI_STATUS          none, or the latest CI run's status (queued, in_progress, completed, ...)
#   CI_CONCLUSION      that run's conclusion when it completed
#   CI_STUCK           true when that run has been pending longer than the train waits
#   SAME_AS_MAIN       true when every check that failed on the head also fails on the base branch
#                      tip: the failure is the base's, and repairing the pull request spends its
#                      attempts on code that is not at fault (Pliny-Bot, 2026-10-17: a red main
#                      cost every open pull request its repairs for seven hours)
#   BEHIND_BY          commits on the base branch the head does not have
#   TRUSTED_AUTHOR     true when a trusted bot opened it (only those runs are approved)
#   APPROVED_ON_HEAD   true when a writer approved the head commit itself, so a parked verdict has its
#                      answer. The approval event that should land it does not always reach the
#                      router (reviews submitted through the API went missing on a consumer), and
#                      the pull request then sat approved, green and parked
#   CHANGES_UNANSWERED true when a writer's change request is newer than the head commit and no
#                      apply-review run has answered it: the same lost event, on the other verdict
#   VERDICT            the standing gate verdict word on this head (with PARK=held)
#   REVIEW_TIMED_OUT   true when that verdict is human-review and HUMAN_REVIEW_TIMEOUT_HOURS working
#                      hours passed with no review and no comment from anyone after it: the gate's
#                      review stands, as refine's proposed answers do when nobody replies
#   OPEN_CHILDREN      for a stack's root pull request, how many of its child issues are still open.
#                      A root is gated once, when its stack is complete: gating it after every child
#                      landing spent a runner on a "blocked: the other children are missing" verdict
#                      each time (a consumer's six roots took dozens of gate runs in a day)
#   CI_INFRA           true when a job of the failed CI run died with its runner rather than on a
#                      step: GitHub lost the machine or shut it down, and no check judged the code
#   CI_RERUNS          how many times that CI run has already been re-run (its attempt number - 1);
#                      MAX_CI_RERUNS is the budget, after which the failure goes to the gate as before
train_move() {
  local move="" reason="" stranded=false

  if [ "${HOLD:-false}" = true ]; then
    move=skip; reason="it carries the hold label"
  elif [ "${REVIEW_DECISION:-}" = CHANGES_REQUESTED ] && [ "${CHANGES_UNANSWERED:-false}" = true ]; then
    move=apply-review; reason="a change request has not reached the agent"
  elif [ "${REVIEW_DECISION:-}" = CHANGES_REQUESTED ]; then
    move=skip; reason="a reviewer requested changes"
  elif [ "${OPEN_CHILDREN:-0}" -gt 0 ]; then
    # Not even brought up to date: every update of a root starts its full CI, and a consumer's
    # roots queued four full runs ahead of the child work that was the point (1.22.0 did this).
    # GitHub reports a conflict without an update, and the digest names a conflicting root.
    move=skip; reason="its stack still has ${OPEN_CHILDREN} open child issue(s)"
  elif [ "${CI_STATUS:-none}" = completed ] && [ "${CI_CONCLUSION:-}" = failure ] &&
    [ "${CI_INFRA:-false}" = true ] && [ "${CI_RERUNS:-0}" -lt "${MAX_CI_RERUNS:-2}" ] &&
    [ "${MERGEABLE:-UNKNOWN}" != CONFLICTING ] &&
    { [ "${PARK:-none}" != held ] || [ "${VERDICT:-}" = blocked ]; }; then
    # The runner died, so the run says nothing about the code. Handing it to the gate spent an agent
    # run that found no logs, reproduced every check green and still had to say `blocked`, because
    # CI was red: Hermes #148 and #149 sat parked three days that way, four gate runs between them.
    # A `blocked` verdict given on such a run is the machine's own, so it does not stop the re-run;
    # a verdict that waits for a person does.
    move=rerun; reason="CI failed because its runner died, not on a check (re-run $((${CI_RERUNS:-0} + 1)) of ${MAX_CI_RERUNS:-2})"
  elif [ "${PARK:-none}" = held ] && [ "${APPROVED_ON_HEAD:-false}" = true ] &&
    [ "${CI_STATUS:-none}" = completed ] && [ "${CI_CONCLUSION:-}" = success ] &&
    [ "${MERGEABLE:-UNKNOWN}" != CONFLICTING ]; then
    move=land; reason="a writer approved this head after the gate handed it over"
  elif [ "${PARK:-none}" = held ] && [ "${VERDICT:-}" = auto-merge ] && [ "${STACK_ROOT:-false}" != true ] &&
    [ "${CI_STATUS:-none}" = completed ] && [ "${CI_CONCLUSION:-}" = success ] &&
    [ "${MERGEABLE:-UNKNOWN}" != CONFLICTING ]; then
    # The gate already decided to merge this head; the merge itself did not happen (a token that
    # could not read the runs, a side check still running). Waiting for the base to move left a
    # stack child parked for good, since its feature branch moves only when a child lands.
    move=land; reason="its gate decided to merge this head and the merge did not happen"
  elif [ "${PARK:-none}" = held ] && [ "${VERDICT:-}" = human-review ] && [ "${REVIEW_TIMED_OUT:-false}" = true ] &&
    [ "${CI_STATUS:-none}" = completed ] && [ "${CI_CONCLUSION:-}" = success ] &&
    [ "${MERGEABLE:-UNKNOWN}" != CONFLICTING ]; then
    move=land; reason="nobody reviewed it in the time allowed, so the gate's review stands (auto-decided)"
  elif [ "${PARK:-none}" = held ]; then
    move=skip; reason="a gate verdict on this head is waiting for a person"
  elif [ "${APPROVED_ON_HEAD:-false}" = true ] &&
    { [ "${ATTEMPTS:-0}" -ge "${MAX_ATTEMPTS:-6}" ] || [ "${SILENT_GATE:-false}" = true ]; } &&
    [ "${CI_STATUS:-none}" = completed ] && [ "${CI_CONCLUSION:-}" = success ] &&
    [ "${MERGEABLE:-UNKNOWN}" != CONFLICTING ]; then
    # The gate cannot decide on this head any more, and a writer already did: an approved, green
    # pull request used to sit skipped until someone merged it by hand.
    move=land; reason="a writer approved this head and its gate can no longer decide on it"
  elif [ "${ATTEMPTS:-0}" -ge "${MAX_ATTEMPTS:-6}" ]; then
    move=skip; reason="its gate attempt budget on this head is spent"
  elif [ "${SILENT_GATE:-false}" = true ]; then
    move=skip; reason="its gate already ran on this head and left no verdict or attempt"; stranded=true
  elif [ "${REMEDIATED_ON_HEAD:-0}" -ge 2 ]; then
    # The gate answered remediated and pushed nothing, more than once: asking again repeats it.
    # A consumer's pull request was repaired about every fifteen minutes for hours this way, and
    # held the only repair slot while another pull request waited.
    move=skip; reason="its gate said remediated ${REMEDIATED_ON_HEAD} times on this head without pushing a fix"; stranded=true
  elif [ "${MERGEABLE:-UNKNOWN}" = CONFLICTING ]; then
    # A conflicting pull request has no merge ref, so CI can never run on it: waiting for a
    # verdict would wait forever. Resolving the conflict is the gate's job.
    move=gate; reason="it conflicts with its base branch"
  else
    case "${CI_STATUS:-none}" in
      none)
        move=skip; reason="no CI run on its head, nothing to gate on" ;;
      completed)
        case "${CI_CONCLUSION:-}" in
          success)
            if [ "${BEHIND_BY:-0}" -gt 0 ]; then
              move=update; reason="green but ${BEHIND_BY} commit(s) behind its base branch"
            elif [ "${CI_SHALLOW:-false}" = true ]; then
              move=deepen; reason="green on the light checks only; the full CI has not run on this head"
            else
              move=gate; reason="green and up to date"
            fi
            ;;
          failure)
            if [ "${SAME_AS_MAIN:-false}" = true ]; then
              move="wait"; reason="CI failed, but only on checks that fail on the base branch too; waiting for the base to be fixed"
            else
              move=gate; reason="CI failed"
            fi
            ;;
          action_required)
            if [ "${TRUSTED_AUTHOR:-false}" = true ]; then
              move=approve; reason="CI is waiting for approval"
            else
              move=skip; reason="CI is waiting for a person to approve it"
            fi
            ;;
          *) move=skip; reason="CI concluded '${CI_CONCLUSION:-none}', which is no verdict" ;;
        esac
        ;;
      *)
        if [ "${CI_STUCK:-false}" = true ]; then
          move=skip; reason="CI has been '${CI_STATUS}' for longer than the train waits"
        else
          move="wait"; reason="CI is ${CI_STATUS}"
        fi
        ;;
    esac
  fi

  printf 'move=%s
reason=%s
stranded=%s
' "$move" "$reason" "$stranded"
}

# The moment the gate's budgets on a head start counting. A budget spent on a head stays spent until
# the head moves, and the head of a pull request the gate cannot repair never moves: Numa #870 and
# #880 were skipped for good after their gates said remediated twice without pushing, and the
# release that fixed that (1.32.1) reached the repository three days later and was never tried on
# them. So the latest of the head commit, a verdict the train is retrying, and the last change to
# the gate's own workflow on the default branch: an updated gate gets a fresh budget on every head
# it gave up on, and only an update does, so the reset is bounded by how often the loop changes.
# ISO 8601 UTC timestamps compare as strings. Empty arguments are ignored.
#   budget_since HEAD_COMMITTED [VERDICT_AT] [GATE_CHANGED_AT]
budget_since() {
  local latest="" t
  for t in "$@"; do
    [ -n "$t" ] || continue
    if [ -z "$latest" ] || [ "$t" \> "$latest" ]; then latest="$t"; fi
  done
  echo "${latest:-1970-01-01T00:00:00Z}"
}

# A standing verdict holds the pull request when it is newer than the head commit. Two verdicts
# never hold: `remediated` is the gate saying it pushed and wants the next CI, and its comment is
# always newer than the commit it pushed. `blocked` and a merge that did not happen expire once
# the base branch moves, a bounded number of times: the failure may have been the base's, and a
# repair attempt on a newer base is cheap next to a weekend of waiting.
#   VERDICT            the latest gate verdict word, or empty
#   VERDICT_NEWER      true when that verdict is newer than the head commit
#   BASE_MOVED         true when the base branch has a commit newer than the verdict
#   RETRIES            blocked or failed-merge verdicts already given on this head
#   MAX_RETRIES        how many of those the train retries before leaving it to a person
#   STACK_ROOT         true for a stack's root pull request, which a person merges unless it is ready
#   STACK_ROOT_READY   true for a root whose stack was announced complete after the last verdict, with
#                      STACK_ROOT_AUTOMERGE on: the train gives it one more gate run, which merges it
#                      unless the blast radius or a finding says a person must
#   CI_RERUN_AFTER     true when the head's CI run was re-run and finished after the verdict: a
#                      `blocked` verdict judged a result that no longer stands. Only `blocked`, the
#                      machine's own word; a re-run never reopens a verdict that waits for a person
train_park() {
  local park=none
  if [ "${VERDICT_NEWER:-false}" = true ]; then
    case "${VERDICT:-}" in
      remediated | "") park=none ;;
      blocked | auto-merge)
        if [ "${STACK_ROOT:-false}" = true ] && [ "${STACK_ROOT_READY:-false}" = true ]; then
          park=none
        elif [ "${STACK_ROOT:-false}" = true ]; then
          park=held
        elif [ "${VERDICT:-}" = blocked ] && [ "${CI_RERUN_AFTER:-false}" = true ]; then
          park=none
        elif [ "${BASE_MOVED:-false}" = true ] && [ "${RETRIES:-0}" -lt "${MAX_RETRIES:-3}" ]; then
          park=none
        else
          park=held
        fi
        ;;
      *) park=held ;;
    esac
  fi
  echo "$park"
}

# How much of a CI run whose runner died is run again: `failed` (only the jobs that failed) or `full`.
# Re-running only the failed jobs is cheap, and it works while the artifacts the earlier jobs
# uploaded still exist. On an old run they have been cleaned up, and the re-run then fails on a
# real step: Hermes #148 and #149, five and six days old, failed "Missing: Cobertura.xml (artifact
# api-coverage-merged)" and went to the gate as a real failure; a full re-run of each passed.
#   rerun_scope AGE_HOURS FULL_AFTER_HOURS
rerun_scope() {
  local age="${1:-0}" after="${2:-6}"
  case "$age" in ''|*[!0-9]*) age=0 ;; esac
  case "$after" in ''|*[!0-9]*) after=6 ;; esac
  if [ "$age" -ge "$after" ]; then echo full; else echo failed; fi
}

if [ "${BASH_SOURCE[0]}" != "$0" ]; then
  return 0
fi

: "${REPO:?}" "${DEFAULT_BRANCH:?}" "${CI_WORKFLOW_NAME:?}"
TRUSTED_BOTS="${TRUSTED_BOTS:-}"
HOLD_LABEL="${HOLD_LABEL:-hold}"
REVIEW_LABEL="${REVIEW_LABEL:-review}"
STRANDED_MARKER="<!-- merge-train-stranded -->"
MAX_ATTEMPTS="${MAX_ATTEMPTS:-6}"
MAX_RETRIES="${MAX_RETRIES:-3}"
MAX_REPAIRS="${MAX_REPAIRS:-1}"
case "$MAX_REPAIRS" in ''|*[!0-9]*|0) MAX_REPAIRS=1 ;; esac
MAX_CI_RERUNS="${MAX_CI_RERUNS:-2}"
case "$MAX_CI_RERUNS" in ''|*[!0-9]*) MAX_CI_RERUNS=2 ;; esac
CI_RERUN_FULL_AFTER_HOURS="${CI_RERUN_FULL_AFTER_HOURS:-6}"
MAIN_RED_WAIT_HOURS="${MAIN_RED_WAIT_HOURS:-2}"
STUCK_HOURS="${STUCK_HOURS:-3}"
DRY_RUN="${DRY_RUN:-false}"
SELF_RUN_ID="${GITHUB_RUN_ID:-0}"
GATE_TITLE_PREFIX="Agent: Merge Gate - PR #"
# The gate runs in agentics-merge-belt.yml. Runs started before the split ran in work-router.yml and
# may still be queued there after an update, so every lookup reads both; a dispatch goes to the
# belt alone.
GATE_WORKFLOW="agentics-merge-belt.yml"
GATE_WORKFLOWS="agentics-merge-belt.yml work-router.yml"
# apply-review is dispatched through the router, which starts the worker as its own run.
ROUTER_WORKFLOW="work-router.yml"
APPLY_REVIEW_WORKFLOWS="work-router.yml agent-apply-review.lock.yml"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
# The compiled gate. A commit that touches it on the default branch is a new gate (budget_since).
GATE_LOCK_PATH="${GATE_LOCK_PATH:-.github/workflows/agent-merge-gate.lock.yml}"

now_epoch=$(date -u +%s)
HUMAN_REVIEW_TIMEOUT_HOURS="${HUMAN_REVIEW_TIMEOUT_HOURS:-0}"
case "$HUMAN_REVIEW_TIMEOUT_HOURS" in ''|*[!0-9]*) HUMAN_REVIEW_TIMEOUT_HOURS=0 ;; esac
# Hours since $1 that fall on a weekday, in UTC, counted up to the timeout and no further: the
# same clock refine's proposed answers run on.
working_hours_since() {
  local t h=0
  t=$(date -u -d "$1" +%s 2>/dev/null || echo "$now_epoch")
  while [ "$t" -lt "$now_epoch" ] && [ "$h" -lt "$HUMAN_REVIEW_TIMEOUT_HOURS" ]; do
    [ "$(date -u -d "@$t" +%u)" -le 5 ] && h=$((h + 1))
    t=$((t + 3600))
  done
  echo "$h"
}
iso_epoch() { date -u -d "$1" +%s 2>/dev/null || echo 0; }

# The failing jobs of the CI run on a commit, read from the Actions API. The App behind the train's token
# can dispatch workflows but may not read check runs (403 "Resource not accessible by integration"): the
# check-runs calls then returned the same error text for the head and for the base, "what fails here" was
# always a subset of "what fails on the base", and every red pull request was left waiting. Nothing is
# printed, and the status is non-zero, when the run cannot be read, so the caller claims nothing.
ci_runs_for_sha() {
  local sha="$1" runs
  # Every completed run on the commit, not only the CI workflow's: on the default branch the CI runs inside the
  # deploy workflow. Extra failures on the base are harmless, the rule only asks that the pull request's own
  # failures are among them.
  runs=$(gh api "repos/$REPO/actions/runs?head_sha=$sha&per_page=100" \
      --jq '.workflow_runs[] | select(.status == "completed") | .id' 2>/dev/null) || return 1
  [ -n "$runs" ] || return 1
  printf '%s
' "$runs"
}

ci_failed_jobs() {
  local run="$1"
  gh api "repos/$REPO/actions/runs/$run/jobs?per_page=100" \
    --jq '.jobs[] | select(.conclusion == "failure") | [(.name | sub("^.* / "; "")), .completed_at] | @tsv' 2>/dev/null
}

# What GitHub writes on a job whose machine went away, the same phrases decide-agent-retry's
# classify-failure.sh reads for an agent job. Only GitHub writes annotations, so no test output can
# fake one. A timeout is left out: a job that ran out of time runs out of it again.
RUNNER_LOST='exit code 143|runner has received a shutdown signal|lost communication with the server|runner.*(was|has been) (deleted|terminated)'

# True when a failed job of the run died with its runner rather than on a step. Read from the job's
# annotations; when the token may not read them (check runs are refused to some Apps, see below),
# from the job itself: a job that failed with no step marked failed never reached a verdict. Any
# such job is enough. The aggregate job that fails because another failed ("Full CI") has a failed
# step of its own, and `rerun --failed` runs it again with the rest.
ci_died_with_runner() {
  local run="$1" jobs id failed_steps annotations
  jobs=$(gh api "repos/$REPO/actions/runs/$run/jobs?per_page=100" \
    --jq '.jobs[] | select(.conclusion == "failure") | [.id, ([.steps[]? | select(.conclusion == "failure")] | length)] | @tsv' 2>/dev/null) || return 1
  while IFS=$'\t' read -r id failed_steps; do
    [ -n "$id" ] || continue
    if annotations=$(gh api "repos/$REPO/check-runs/$id/annotations?per_page=50" --jq '.[].message' 2>/dev/null) && [ -n "$annotations" ]; then
      grep -qiE "$RUNNER_LOST" <<<"$annotations" && return 0
      grep -qiE 'maximum execution time' <<<"$annotations" && continue
    fi
    [ "${failed_steps:-1}" = 0 ] && return 0
  done <<<"$jobs"
  return 1
}

# shellcheck disable=SC2317 # called through act
rerun_failed_jobs() {
  local run="$1" scope="${2:-failed}"
  # A CI handover reaches the train from inside the run, and a run still going cannot be re-run.
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    [ "$(gh api "repos/$REPO/actions/runs/$run" --jq .status 2>/dev/null)" = completed ] && break
    sleep 10
  done
  if [ "$scope" = full ]; then
    gh run rerun "$run" --repo "$REPO" >/dev/null 2>&1
  else
    gh run rerun "$run" --repo "$REPO" --failed >/dev/null 2>&1
  fi
}

summary() { printf '%s
' "$*" >>"$SUMMARY"; }

# Every write goes through this, so a dry run is honest: there is no second path that forgets.
act() {
  local what="$1"
  shift
  if [ "$DRY_RUN" = true ]; then
    echo "[dry-run] $what"
    summary "**Next move (dry run):** $what"
    return 0
  fi
  echo "$what"
  summary "**Next move:** $what"
  "$@"
}

# Tiered CI: the label that asks a pull request's CI for the full depth. The CI's depth job reads the
# pull request's labels at run time, so a re-run of the same pull_request run turns full: the event and
# its context stay the pull request's, which the scope, mutation and coverage jobs rely on (a separate
# workflow_dispatch run would lose it, and mutation runs on pull_request events only).
CI_FULL_LABEL="ci-full"

mark_full_ci() {
  local pr="$1"
  gh label create "$CI_FULL_LABEL" --repo "$REPO" --color 0E8A16 \
    --description "The CI runs at full depth on this pull request (set by the merge train)" >/dev/null 2>&1 || true
  gh api -X POST "repos/$REPO/issues/$pr/labels" -f "labels[]=$CI_FULL_LABEL" >/dev/null 2>&1
}

deepen_ci() {
  local pr="$1" run="$2"
  [ -n "$run" ] || return 1
  mark_full_ci "$pr" || return 1
  # A CI handover reaches the train from inside the run, and a run still going cannot be re-run.
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    [ "$(gh api "repos/$REPO/actions/runs/$run" --jq .status 2>/dev/null)" = completed ] && break
    sleep 10
  done
  gh run rerun "$run" --repo "$REPO" >/dev/null 2>&1
}

# Where a pull request stands in its base branch's merge queue: QUEUED, AWAITING_CHECKS, LOCKED,
# UNMERGEABLE or MERGEABLE, or empty when it is not in one.
queue_state() {
  local pr="$1"
  # shellcheck disable=SC2016
  gh api graphql -f query='query($o:String!,$n:String!,$p:Int!){repository(owner:$o,name:$n){pullRequest(number:$p){mergeQueueEntry{state}}}}' \
    -f o="${REPO%%/*}" -f n="${REPO#*/}" -F p="$pr" \
    --jq '.data.repository.pullRequest.mergeQueueEntry.state // ""' 2>/dev/null || true
}

# The failed merge-group CI run behind the queue's last ejection of a pull request since its head
# was pushed, or nothing. The queue names its branches gh-readonly-queue/<base>/pr-<number>-<sha>.
queue_ejection_run() {
  local pr="$1" since="$2" removed
  removed=$(gh api --paginate "repos/$REPO/issues/$pr/timeline?per_page=100" \
    --jq '.[] | select(.event == "removed_from_merge_queue") | .created_at' 2>/dev/null | sort | tail -1)
  [ -n "$removed" ] || return 0
  [ -z "$since" ] || [ "$removed" \> "$since" ] || return 0
  gh api "repos/$REPO/actions/runs?event=merge_group&per_page=100" \
    --jq "[.workflow_runs[] | select(.name == env.CI_WORKFLOW_NAME and .conclusion == \"failure\"
            and (.head_branch | test(\"/pr-$pr-\")))] | sort_by(.created_at) | last | .id // empty" 2>/dev/null || true
}

is_trusted_bot() {
  case " $TRUSTED_BOTS " in *" $1 "*) return 0 ;; esac
  return 1
}

# Who may ride the train: a trusted bot, or a person with write access. Asked once per login.
declare -A WRITE_ACCESS=()
can_ride() {
  local login="$1" permission
  is_trusted_bot "$login" && return 0
  if [ -z "${WRITE_ACCESS[$login]+set}" ]; then
    permission=$(gh api "repos/$REPO/collaborators/$login/permission" --jq '.permission' 2>/dev/null || echo none)
    case "$permission" in admin | maintain | write) WRITE_ACCESS[$login]=true ;; *) WRITE_ACCESS[$login]=false ;; esac
  fi
  [ "${WRITE_ACCESS[$login]}" = true ]
}

# The gates on the belt, one title per line. A gate handed red CI repairs and pushes and cannot
# merge, so run-name gives it a " (repair)" suffix and the router queues it per pull request;
# every other gate may merge, and there is one of those at a time across the repository. The run
# this tick belongs to is excluded: the tick after a gate runs inside the gate's own router run.
live_gates() {
  local status workflow
  for workflow in $GATE_WORKFLOWS; do for status in queued in_progress waiting pending requested; do
    gh api "repos/$REPO/actions/workflows/$workflow/runs?status=$status&per_page=100" \
      --jq ".workflow_runs[]
        | select(.id != $SELF_RUN_ID)
        | select(.display_title | startswith(\"$GATE_TITLE_PREFIX\"))
        | .display_title" 2>/dev/null
  done; done | sort -u
}

# GitHub works mergeability out on demand: the first read of a pull request nobody has opened
# recently answers UNKNOWN while it computes. Ask until it settles.
mergeable_state() {
  local pr="$1" state=UNKNOWN
  for _ in 1 2 3 4 5 6; do
    state=$(gh pr view "$pr" --repo "$REPO" --json mergeable --jq '.mergeable' 2>/dev/null || echo UNKNOWN)
    [ "$state" = UNKNOWN ] || break
    sleep 5
  done
  echo "$state"
}

# Gate comments carry the marker and a Verdict line, on the pull request or on its issue. The
# agent's own report says `assessed` and is always followed by the disposition the workflow
# computed from it, so it is not a verdict of its own.
verdict_comments() {
  local number="$1"
  gh api --paginate "repos/$REPO/issues/$number/comments?per_page=100" \
    --jq '.[] | select((.body | contains("<!-- agent-merge-gate -->")) and (.body | test("Verdict:[*]+ [a-z-]+")))
      | [.created_at, (.body | capture("Verdict:[*]+ (?<v>[a-z-]+)").v)]
      | select(.[1] != "assessed") | @tsv' 2>/dev/null || true
}

# shellcheck disable=SC2317 # called through act
approve_runs() {
  local branch="$1" id
  gh api "repos/$REPO/actions/runs?status=action_required&branch=$branch" --jq '.workflow_runs[].id' |
    while IFS= read -r id; do
      gh api "repos/$REPO/actions/runs/$id/approve" --method POST >/dev/null
    done
}

# shellcheck disable=SC2317 # called through act
update_branch() {
  local pr="$1" head_sha="$2"
  gh api "repos/$REPO/pulls/$pr/update-branch" --method PUT -f expected_head_sha="$head_sha" >/dev/null
}

# How many gate runs were started for a pull request since a moment, whatever became of them. A
# run is titled by the router's run-name; this is the one count that does not depend on the gate
# having written anything.
# Gate runs on this pull request since $2 whose agent actually ran. A gate that hands the pull request
# back before its agent starts (CI still running on a new head, the subject gone) leaves no verdict and
# no attempt by design; counting it made the train call the next one "a gate that did nothing" and
# never offer the pull request again on that head (a consumer's approved, green PR sat that way).
# A gate whose activation failed (a missing engine secret, a broken setup) counts too: it is broken,
# not handing back, and leaving it out made the train ask again on every tick (33 runs in two hours
# in a repository without the secret, each one a runner).
gate_run_count() {
  local pr="$1" since="$2" id workflow ran=0
  for workflow in $GATE_WORKFLOWS; do
    for id in $(gh api --paginate "repos/$REPO/actions/workflows/$workflow/runs?event=workflow_dispatch&per_page=100" \
      --jq ".workflow_runs[] | select(.display_title == \"$GATE_TITLE_PREFIX$pr\" or .display_title == \"$GATE_TITLE_PREFIX$pr (repair)\") | select(.created_at > \"$since\") | .id" 2>/dev/null); do
      # A run whose `superseded` job ran dropped its verdict on purpose: the pull request moved or
      # closed under it. That is no gate that did nothing, and counting it would strand the new
      # head whenever the author's commit is older than the run (committed locally, pushed later).
      if gh api "repos/$REPO/actions/runs/$id/jobs?per_page=100" \
      --jq '([.jobs[] | select(((.name | endswith("/ agent")) and .conclusion != null and .conclusion != "skipped")
        or ((.name | test("/ (pre_)?activation$")) and .conclusion == "failure"))] | length > 0)
        and ([.jobs[] | select((.name | test("(^|/ )superseded$")) and .conclusion == "success")] | length == 0)' \
        2>/dev/null | grep -qx true; then
        ran=$((ran + 1))
      fi
    done
  done
  echo "$ran"
}

attempt_count() {
  local number="$1" since="$2"
  gh api --paginate "repos/$REPO/issues/$number/comments?per_page=100" \
    --jq "[.[] | select(.body | contains(\"<!-- agent-merge-gate-attempt -->\")) | select(.created_at > \"$since\")] | length" \
    2>/dev/null | awk '{ n += $1 } END { print n + 0 }'
}

# shellcheck disable=SC2317 # called through act
close_landed_child() {
  local issue="$1" pr="$2" base="$3" label
  gh issue close "$issue" --repo "$REPO" --reason completed \
    --comment "Done: #$pr landed in \`$base\`." >/dev/null
  for label in implement bot-working review owner-review blocked pr-pending; do
    gh api -X DELETE "repos/$REPO/issues/$issue/labels/$label" >/dev/null 2>&1 || true
  done
}

# shellcheck disable=SC2317 # called through act
dispatch_gate() {
  local pr="$1" conclusion="$2" run_id="$3" attempts="$4" since
  since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  gh api "repos/$REPO/actions/workflows/$GATE_WORKFLOW/dispatches" --method POST \
    -f ref="$DEFAULT_BRANCH" \
    -f "inputs[operation]=merge-gate" \
    -f "inputs[pr-number]=$pr" \
    -f "inputs[ci-conclusion]=$conclusion" \
    -f "inputs[ci-run-id]=$run_id" \
    -f "inputs[attempts_so_far]=$attempts" >/dev/null
  # The next tick waits behind this one and must see the gate it started, or it starts a second.
  for _ in $(seq 1 12); do
    if gh api "repos/$REPO/actions/workflows/$GATE_WORKFLOW/runs?event=workflow_dispatch&created=>=$since&per_page=20" \
      --jq ".workflow_runs[] | select(.display_title | startswith(\"$GATE_TITLE_PREFIX$pr\")) | .id" 2>/dev/null | grep -q .; then
      return 0
    fi
    sleep 5
  done
  echo "::warning::Dispatched the gate for #$pr but its run did not appear within a minute."
}

summary "### Merge train"
summary ""

live_titles="$(live_gates)"
live_repairs=$(printf '%s
' "$live_titles" | grep -c ' (repair)$' || true)
live_merge=$(printf '%s
' "$live_titles" | grep -v ' (repair)$' | grep -c . || true)
live_for_pr() { printf '%s
' "$live_titles" | grep -qE "PR #$1( \(repair\))?$"; }
echo "On the belt: ${live_merge} merging gate(s), ${live_repairs} repair(s). Up to ${MAX_REPAIRS} repair(s) at once."
summary "On the belt: ${live_merge} merging gate(s), ${live_repairs} repair(s); up to ${MAX_REPAIRS} repair(s) at once."
summary ""

# Once a pull request ahead is waiting on its CI, or a gate that may merge is on the belt, nothing
# behind it may merge or be brought up to date: the oldest merges first, and one at a time.
merge_blocked=false
[ "$live_merge" -eq 0 ] || merge_blocked=true

# One call per tick. When it cannot be read the budgets count from the head, as before.
gate_changed_at=$(gh api "repos/$REPO/commits?sha=$DEFAULT_BRANCH&path=$GATE_LOCK_PATH&per_page=1" \
  --jq '.[0].commit.committer.date // ""' 2>/dev/null || true)
[ -z "$gate_changed_at" ] || echo "The gate last changed on $DEFAULT_BRANCH at $gate_changed_at."

# shellcheck disable=SC2317 # called through act
announce_stranded() {
  local pr="$1" reason="$2"
  gh api "repos/$REPO/issues/$pr/comments" --method POST -f body="$STRANDED_MARKER
The merge train stopped offering this pull request to the merge gate: $reason.
Nothing will retry it on this commit until the gate itself is updated. A person can push a fix, merge it, or close it.
[View the merge train run](${GITHUB_SERVER_URL:-https://github.com}/$REPO/actions/runs/$SELF_RUN_ID)" >/dev/null
  gh api "repos/$REPO/issues/$pr/labels" --method POST -f "labels[]=$REVIEW_LABEL" >/dev/null 2>&1 || true
}

base_head_date=""
base_head_date_for() {
  local base="$1"
  gh api "repos/$REPO/commits/$base" --jq '.commit.committer.date' 2>/dev/null || echo ""
}

summary "| PR | Author | Move | Why |"
summary "|---|---|---|---|"

mapfile -t candidates < <(
  gh api --paginate "repos/$REPO/pulls?state=open&per_page=100" |
    jq -r --arg repo "$REPO" --arg hold "$HOLD_LABEL" '
      .[]
      | select(.draft == false and (.head.repo.full_name // "") == $repo)
      | [.number, .user.login, .head.sha, .head.ref, .base.ref,
         ([.labels[].name] | index($hold) != null)] | @tsv' |
    sort -n
)

if [ "${#candidates[@]}" -eq 0 ]; then
  echo "No open pull request on this repository; the train is empty."
  summary "| - | - | empty | no open pull request |"
  exit 0
fi

for line in "${candidates[@]}"; do
  IFS=$'\t' read -r pr author head_sha head_ref base_ref hold <<<"$line"
  # With GitHub's merge queue (MERGE_QUEUE) the queue orders, builds and merges: nothing here waits
  # for the pull request ahead, brings a branch up to date or asks for a deeper CI.
  [ "${MERGE_QUEUE:-false}" = true ] && merge_blocked=false

  if ! can_ride "$author"; then
    echo "#$pr: opened by $author, who has no write access; not on the train."
    continue
  fi

  meta=$(gh pr view "$pr" --repo "$REPO" --json reviewDecision,commits,closingIssuesReferences,body 2>/dev/null || echo '{}')
  review_decision=$(jq -r '.reviewDecision // ""' <<<"$meta")
  head_committed=$(jq -r '[.commits[]?.committedDate] | max // ""' <<<"$meta")
  linked_issue=$(jq -r '.closingIssuesReferences[0].number // ""' <<<"$meta")
  # GitHub links closing keywords only on pull requests into the default branch, so a stack
  # child (into feat/N) has none. The gate reads `Closes #N` from the body instead
  # (identify-gate-subject); the train must find the same issue, or it misses the attempt the
  # gate recorded there, counts a failed gate as a silent one and never retries it.
  if [ -z "$linked_issue" ]; then
    linked_issue=$(jq -r '.body // ""' <<<"$meta" |
      grep -oiE '(close[sd]?|fixe?[sd]?|resolve[sd]?) +#[0-9]+' | grep -oE '[0-9]+' | head -n 1 || true)
  fi

  # The latest verdict on the pull request or its issue, and how many retries it has had.
  verdicts=$(
    {
      verdict_comments "$pr"
      [ -z "$linked_issue" ] || verdict_comments "$linked_issue"
    } | sort
  )
  verdict_line=$(tail -1 <<<"$verdicts")
  verdict_at=$(cut -f1 <<<"$verdict_line")
  verdict=$(cut -f2 <<<"$verdict_line")
  verdict_newer=false
  if [ -n "$verdict_at" ] && { [ -z "$head_committed" ] || [ "$verdict_at" \> "$head_committed" ]; }; then
    verdict_newer=true
  fi
  retries=$(awk -F'\t' -v since="$head_committed" '$1 > since && ($2 == "blocked" || $2 == "auto-merge")' <<<"$verdicts" | grep -c . || true)
  # A real remediation pushes a commit, so exactly one remediated verdict is newer than the head
  # it produced. A second one on the same head is a gate that said it pushed and did not.
  head_since=$(budget_since "$head_committed" "$gate_changed_at")
  remediated_on_head=$(awk -F'\t' -v since="$head_since" '$1 > since && $2 == "remediated"' <<<"$verdicts" | grep -c . || true)

  base_moved=false
  if [ "$verdict_newer" = true ]; then
    base_head_date=$(base_head_date_for "$base_ref")
    if [ -n "$base_head_date" ] && [ "$base_head_date" \> "$verdict_at" ]; then
      base_moved=true
    fi
  fi

  stack_root=false
  stack_root_ready=false
  if [ "$verdict_newer" = true ] && [ -n "$linked_issue" ]; then
    if gh issue view "$linked_issue" --repo "$REPO" --json body --jq '.body // ""' 2>/dev/null |
      grep -q "<!-- stack-root-pr: $pr -->"; then
      stack_root=true
      if [ "${STACK_ROOT_AUTOMERGE:-false}" = true ]; then
        announced_at=$(gh api --paginate "repos/$REPO/issues/$pr/comments?per_page=100" \
          --jq '.[] | select(.body | contains("<!-- stack-complete -->")) | .created_at' 2>/dev/null | sort | tail -1)
        if [ -n "$announced_at" ] && [ "$announced_at" \> "$verdict_at" ]; then
          stack_root_ready=true
        fi
      fi
    fi
  fi

  ci=$(gh api "repos/$REPO/actions/runs?head_sha=$head_sha&per_page=100" \
    --jq '[.workflow_runs[] | select(.name == env.CI_WORKFLOW_NAME)] | sort_by(.created_at) | last // empty
      | [.id, .status, (.conclusion // ""), .created_at, (.run_attempt // 1), (.updated_at // "")] | @tsv' 2>/dev/null || true)
  IFS=$'\t' read -r ci_run_id ci_status ci_conclusion ci_created ci_attempt ci_updated <<<"${ci:-}"
  ci_status="${ci_status:-none}"
  case "${ci_attempt:-1}" in ''|*[!0-9]*) ci_attempt=1 ;; esac
  ci_reruns=$((ci_attempt - 1))
  # A CI run hands its verdict over from its last job, so the run itself is still in progress
  # when this tick reads it. Its own word stands in for the conclusion GitHub has not written yet.
  if [ -n "${HINT_RUN_ID:-}" ] && [ "${ci_run_id:-}" = "$HINT_RUN_ID" ] && [ "$ci_status" != completed ]; then
    case "${HINT_CONCLUSION:-}" in
      success | failure) ci_status=completed; ci_conclusion="$HINT_CONCLUSION" ;;
    esac
  fi
  # A re-run that finished after a `blocked` verdict: the verdict judged the run before it.
  ci_rerun_after=false
  if [ "$ci_status" = completed ] && [ "$ci_reruns" -gt 0 ] && [ "$verdict" = blocked ] &&
    [ -n "$verdict_at" ] && [ -n "${ci_updated:-}" ] && [ "$ci_updated" \> "$verdict_at" ]; then
    ci_rerun_after=true
  fi

  park=$(VERDICT="$verdict" VERDICT_NEWER="$verdict_newer" BASE_MOVED="$base_moved" \
    RETRIES="$retries" MAX_RETRIES="$MAX_RETRIES" STACK_ROOT="$stack_root" STACK_ROOT_READY="$stack_root_ready" \
    CI_RERUN_AFTER="$ci_rerun_after" train_park)

  attempts=0
  horizon=""
  silent_gate=false
  if [ "$park" = none ]; then
    # A retried verdict starts a fresh budget from the verdict it retries, not from the head, and a
    # gate updated since then starts one from its update.
    retried_at=""
    [ "$verdict_newer" = true ] && retried_at="$verdict_at"
    horizon=$(budget_since "$head_committed" "$retried_at" "$gate_changed_at")
    attempts=$(attempt_count "$pr" "$horizon")
    if [ -n "$linked_issue" ]; then
      attempts=$((attempts + $(attempt_count "$linked_issue" "$horizon")))
    fi
    gate_runs=$(gate_run_count "$pr" "$horizon")
    # Comments say what the gate decided. Runs say it was asked. A run on this head that left no
    # attempt comment and no verdict is a gate that did nothing, and the next tick must not ask
    # again: that is the loop.
    if [ "$gate_runs" -gt 0 ] && [ "$attempts" -eq 0 ]; then silent_gate=true; fi
    [ "$gate_runs" -le "$attempts" ] || attempts="$gate_runs"
  fi

  # Tiered CI (CI_DEPTH_TIERED): a bot's push runs the light checks and the full CI runs once, when the
  # pull request is next in line. Pliny-Bot spent two thirds of its pull request CI on heads that were
  # replaced before they merged. A green run without a successful "Full CI" job was light and says
  # nothing about the tests. When the jobs cannot be read the run is taken as full, as before.
  ci_shallow=false
  if [ "${CI_DEPTH_TIERED:-false}" = true ] && [ "$ci_status" = completed ] && [ "$ci_conclusion" = success ] && [ -n "${ci_run_id:-}" ]; then
    full_jobs=$(gh api "repos/$REPO/actions/runs/$ci_run_id/jobs?per_page=100" \
      --jq '[.jobs[] | select((.name | test("(^|/ )Full CI$")) and .conclusion == "success")] | length' 2>/dev/null || echo "")
    [ "$full_jobs" = 0 ] && ci_shallow=true
  fi
  if [ "${MERGE_QUEUE:-false}" = true ]; then
    # The pull request's own CI is the light one; the full CI runs on the queue's merge group.
    ci_shallow=false
    if [ "$(queue_state "$pr")" != "" ]; then
      echo "#$pr ($author): skip, it is in the merge queue."
      summary "| #$pr | $author | skip | in the merge queue |"
      continue
    fi
    # The queue ejected it after this head was pushed: the merge group's CI failed on it, or it
    # conflicted with what was ahead. That run is the verdict the gate repairs from; the pull
    # request's own green light CI says nothing about it.
    if ejected_run=$(queue_ejection_run "$pr" "${head_committed:-}"); [ -n "$ejected_run" ]; then
      ci_run_id="$ejected_run"
      ci_status=completed
      ci_conclusion=failure
      # Re-running a merge group's run does not put the pull request back in the queue.
      ci_reruns="$MAX_CI_RERUNS"
    fi
  fi
  ci_stuck=false
  if [ "$ci_status" != none ] && [ "$ci_status" != completed ] && [ -n "${ci_created:-}" ]; then
    [ $((now_epoch - $(iso_epoch "$ci_created"))) -lt $((STUCK_HOURS * 3600)) ] || ci_stuck=true
  fi

  # A green CI run is not the whole verdict: a side workflow (Agentics checks) on the same head may be
  # red or still running, and the gate could then never land it. Held until that changes.
  if [ "$ci_status" = completed ] && [ "$ci_conclusion" = success ] && [ "$park" = none ]; then
    side=$(bash "$(dirname "${BASH_SOURCE[0]}")/../land-pull-request/side-checks.sh" "$REPO" "$head_sha")
    if [ -n "$side" ]; then
      echo "#$pr ($author): hold, $side."
      summary "| #$pr | $author | hold | $side |"
      continue
    fi
  fi

  mergeable=UNKNOWN
  behind_by=0
  if [ "$park" = none ] && [ "$hold" != true ] && [ "$review_decision" != CHANGES_REQUESTED ]; then
    mergeable=$(mergeable_state "$pr")
    if [ "$ci_status" = completed ] && [ "$ci_conclusion" = success ] && [ "${MERGE_QUEUE:-false}" != true ]; then
      behind_by=$(gh api "repos/$REPO/compare/$base_ref...$head_sha" --jq '.behind_by' 2>/dev/null || echo 0)
    fi
  fi

  # What failed on the head, compared with what is failing on the base branch tip. Names are
  # compared after the last " / ": a check that a reusable workflow runs is "CI / backend" on the
  # base branch and "backend" on a pull request. Only when every failed check is also failing on
  # the base is the pull request left alone.
  same_as_main=false
  if [ "$ci_status" = completed ] && [ "$ci_conclusion" = failure ] && [ "$park" = none ]; then
    failed_here=""
    failed_base=""
    red_since=""
    base_sha=$(gh api "repos/$REPO/commits/$base_ref" --jq .sha 2>/dev/null || true)
    here_jobs=$(ci_failed_jobs "${ci_run_id:-0}" || true)
    failed_here=$(cut -f1 <<<"$here_jobs" | sort -u)
    # A base tip with no completed CI run (a stack branch's tip is a merge commit nothing ran on) says
    # nothing about the base: the pull request is judged on its own failures.
    if [ -n "$base_sha" ] && base_runs=$(ci_runs_for_sha "$base_sha"); then
      base_jobs=""
      for base_run in $base_runs; do
        base_jobs="$base_jobs$(ci_failed_jobs "$base_run" || true)"$'
'
      done
      base_jobs=$(grep -v '^$' <<<"$base_jobs" || true)
      failed_base=$(cut -f1 <<<"$base_jobs" | sort -u)
      # How long the base has been red: the oldest failing job on its tip. The wait is bounded,
      # because waiting for a base nobody fixes starves every pull request behind it. Pliny-Bot's
      # main was red from 19:30 and the train waited until morning, ten hours, saying nothing.
      red_since=$(cut -f2 <<<"$base_jobs" | sort | head -1)
    fi
    red_for_hours=0
    if [ -n "$red_since" ]; then
      # A date that does not parse reads as epoch 0, which made main "red for 497899h" and ended the
      # wait at once (Pliny-Bot repaired five pull requests for failures main had too). No date, no claim.
      red_epoch=$(iso_epoch "$red_since")
      if [ "$red_epoch" -gt 0 ]; then
        red_for_hours=$(( (now_epoch - red_epoch) / 3600 ))
      else
        echo "::warning::Could not read when $base_ref went red ('$red_since'); waiting for it as if it just did."
      fi
    fi
    if [ -n "$failed_here" ] && [ -n "$failed_base" ] &&
      [ -z "$(comm -23 <(sort <<<"$failed_here") <(sort <<<"$failed_base"))" ]; then
      if [ "$red_for_hours" -lt "${MAIN_RED_WAIT_HOURS:-2}" ]; then
        same_as_main=true
      else
        echo "::warning::$base_ref has been red for ${red_for_hours}h on the same checks as #$pr; the train no longer waits for it and repairs #$pr."
      fi
    fi
  fi

  trusted_author=false
  is_trusted_bot "$author" && trusted_author=true

  # Reviews by writers, read once: whether the head carries an approval, and whether the latest
  # change request is still unanswered (newer than the head, and no apply-review run spoke after it).
  approved_on_head=false
  changes_unanswered=false
  if [ "$review_decision" = APPROVED ] || [ "$review_decision" = CHANGES_REQUESTED ]; then
    reviews=$(gh api --paginate "repos/$REPO/pulls/$pr/reviews?per_page=100" \
      --jq '.[] | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED") | [.state, .commit_id, .submitted_at, .user.login] | @tsv' 2>/dev/null || true)
    while IFS=$'\t' read -r r_state r_commit r_at r_user; do
      [ -n "$r_state" ] || continue
      r_perm=$(gh api "repos/$REPO/collaborators/$r_user/permission" --jq '.permission' 2>/dev/null || echo none)
      case "$r_perm" in admin|maintain|write) ;; *) continue ;; esac
      if [ "$r_state" = APPROVED ] && [ "$r_commit" = "$head_sha" ] && [ "$review_decision" = APPROVED ]; then
        approved_on_head=true
      fi
      if [ "$r_state" = CHANGES_REQUESTED ] && [ "$review_decision" = CHANGES_REQUESTED ] &&
        { [ -z "$head_committed" ] || [ "$r_at" \> "$head_committed" ]; }; then
        # shellcheck disable=SC2016 # $at is jq's, not the shell's
        answered=$(gh api --paginate "repos/$REPO/issues/$pr/comments?per_page=100" 2>/dev/null |
          jq -s --arg at "$r_at" '[(add // [])[] | select(.created_at > $at and (.body | contains("<!-- agent-apply-review")))] | length' 2>/dev/null || echo 1)
        if [ "${answered:-1}" = 0 ]; then changes_unanswered=true; else changes_unanswered=false; fi
      fi
    done <<<"$reviews"
  fi

  # The human-review clock. Anyone speaking after the verdict, a review or a comment, stops it:
  # a person is on it, and the train waits for them.
  review_timed_out=false
  if [ "$park" = held ] && [ "$verdict" = human-review ] && [ "$HUMAN_REVIEW_TIMEOUT_HOURS" -gt 0 ] &&
    [ "$(working_hours_since "$verdict_at")" -ge "$HUMAN_REVIEW_TIMEOUT_HOURS" ]; then
    # shellcheck disable=SC2016 # $at is jq's, not the shell's
    spoken=$( {
      gh api --paginate "repos/$REPO/pulls/$pr/reviews?per_page=100" 2>/dev/null |
        jq -s --arg at "$verdict_at" '[(add // [])[] | select(.user.type != "Bot" and (.submitted_at // "") > $at)] | length'
      gh api --paginate "repos/$REPO/issues/$pr/comments?per_page=100" 2>/dev/null |
        jq -s --arg at "$verdict_at" '[(add // [])[] | select(.user.type != "Bot" and .created_at > $at)] | length'
    } | awk '{ n += $1 } END { print n + 0 }')
    [ "${spoken:-1}" = 0 ] && review_timed_out=true
  fi

  # A stack root waits for its children without a gate run. The listing is the one the router's
  # stack-complete announcement uses: sub-issues first, the split-parent marker as fallback. A
  # listing that fails counts nothing, so the root is gated as before rather than parked on a guess.
  open_children=0
  if [ -n "$linked_issue" ] && gh issue view "$linked_issue" --repo "$REPO" --json body --jq '.body // ""' 2>/dev/null |
    grep -q "<!-- stack-root-pr: $pr -->"; then
    open_children=$(gh api "repos/$REPO/issues/$linked_issue/sub_issues?per_page=100" \
      --jq '[.[] | select(.state == "open")] | length' 2>/dev/null || echo 0)
    if [ "${open_children:-0}" = 0 ]; then
      open_children=$(gh issue list --repo "$REPO" --state open --limit 100 \
        --search "\"<!-- split-parent: ${linked_issue} -->\" in:body" --json number --jq 'length' 2>/dev/null || echo 0)
    fi
  fi

  # Asked only where the answer can change the move: red CI, re-runs left, and no person waiting.
  ci_infra=false
  if [ "$ci_status" = completed ] && [ "$ci_conclusion" = failure ] && [ -n "${ci_run_id:-}" ] &&
    [ "$ci_reruns" -lt "$MAX_CI_RERUNS" ] && { [ "$park" = none ] || [ "$verdict" = blocked ]; } &&
    ci_died_with_runner "$ci_run_id"; then
    ci_infra=true
  fi

  decision=$(HOLD="$hold" REVIEW_DECISION="$review_decision" PARK="$park" \
    CI_INFRA="$ci_infra" CI_RERUNS="$ci_reruns" MAX_CI_RERUNS="$MAX_CI_RERUNS" \
    ATTEMPTS="$attempts" MAX_ATTEMPTS="$MAX_ATTEMPTS" SILENT_GATE="$silent_gate" REMEDIATED_ON_HEAD="${remediated_on_head:-0}" MERGEABLE="$mergeable" \
    CI_STATUS="$ci_status" CI_CONCLUSION="$ci_conclusion" CI_STUCK="$ci_stuck" SAME_AS_MAIN="$same_as_main" \
    BEHIND_BY="${behind_by:-0}" TRUSTED_AUTHOR="$trusted_author" CI_SHALLOW="$ci_shallow" \
    OPEN_CHILDREN="${open_children:-0}" APPROVED_ON_HEAD="$approved_on_head" CHANGES_UNANSWERED="$changes_unanswered" \
    VERDICT="$verdict" REVIEW_TIMED_OUT="$review_timed_out" STACK_ROOT="$stack_root" train_move)
  move=$(sed -n 's/^move=//p' <<<"$decision")
  reason=$(sed -n 's/^reason=//p' <<<"$decision")
  stranded=$(sed -n 's/^stranded=//p' <<<"$decision")

  # The skips the gate never announces itself: it left nothing, or it said it pushed and did not.
  # Said once on the pull request per budget, so it reads as waiting for a person rather than in
  # progress, and the digest lists it with the review label.
  if [ "$move" = skip ] && [ "$stranded" = true ]; then
    # shellcheck disable=SC2016 # $since is jq's, not the shell's
    told=$(gh api --paginate "repos/$REPO/issues/$pr/comments?per_page=100" 2>/dev/null |
      jq -s --arg since "${horizon:-$head_since}" --arg marker "$STRANDED_MARKER" \
        '[(add // [])[] | select((.body | contains($marker)) and .created_at > $since)] | length' 2>/dev/null || echo 1)
    if [ "${told:-1}" = 0 ]; then
      act "Telling #$pr it is stranded: $reason." announce_stranded "$pr" "$reason" ||
        echo "::warning::Could not tell #$pr it is stranded."
    fi
  fi

  # A repair gate dispatched for red CI is moot once CI on the head is green: its job was to make
  # that run pass. Left alone it keeps the pull request marked as having a gate, so the train
  # skipped four green Pliny-Bot pull requests with "a gate is already on it" until it was cancelled
  # by hand. Cancel it and let the pull request move.
  if { [ "$move" = gate ] || [ "$move" = update ]; } && [ "$ci_status" = completed ] && [ "$ci_conclusion" = success ] &&
    printf '%s
' "$live_titles" | grep -qE "PR #${pr} \(repair\)$"; then
    for run_id in $(for workflow in $GATE_WORKFLOWS; do gh api "repos/$REPO/actions/workflows/$workflow/runs?per_page=100" \
      --jq ".workflow_runs[] | select(.status != \"completed\" and (.display_title | endswith(\"PR #${pr} (repair)\"))) | .id" 2>/dev/null; done); do
      act "Cancelling the repair gate $run_id on #$pr: its CI is green." \
        gh api -X POST "repos/$REPO/actions/runs/$run_id/cancel" --silent
    done
    live_titles=$(printf '%s
' "$live_titles" | grep -vE "PR #${pr} \(repair\)$" || true)
  fi

  # A gate is already on this pull request, whatever kind: offering it another would run the same
  # work twice. It does not hold the line up for the repair kind; a merging gate already does.
  if [ "$move" != skip ] && live_for_pr "$pr"; then
    move=skip
    reason="a gate is already on it"
  fi

  echo "#$pr ($author): $move, $reason."
  summary "| #$pr | $author | $move | $reason |"

  case "$move" in
    skip) continue ;;
    rerun)
      # Like a repair it moves nothing on the base branch, so nothing behind it waits for it here.
      # The next tick sees the run in progress and waits on it as on any CI.
      ci_age_hours=0
      [ -z "${ci_created:-}" ] || ci_age_hours=$(( (now_epoch - $(iso_epoch "$ci_created")) / 3600 ))
      scope=$(rerun_scope "$ci_age_hours" "$CI_RERUN_FULL_AFTER_HOURS")
      what="the failed jobs of CI run ${ci_run_id}"
      [ "$scope" = full ] && what="all of CI run ${ci_run_id} (${ci_age_hours}h old, its artifacts may be gone)"
      act "Re-running $what on #$pr: its runner died." \
        rerun_failed_jobs "$ci_run_id" "$scope" ||
        echo "::warning::Could not re-run CI run ${ci_run_id} on #$pr; the next tick tries again."
      continue
      ;;
    apply-review)
      # A dispatched apply-review can queue for an hour or two behind the fleet; asking again on
      # every tick would stack copies of the same run. Its title names the pull request.
      if for workflow in $APPLY_REVIEW_WORKFLOWS; do
        gh api "repos/$REPO/actions/workflows/$workflow/runs?event=workflow_dispatch&per_page=50" \
          --jq '.workflow_runs[] | select(.status != "completed") | .display_title' 2>/dev/null
      done | grep -qxF "Agent: Apply Review - PR #$pr"; then
        echo "  #$pr already has an apply-review run waiting or running."
        continue
      fi
      act "Dispatching apply-review for #$pr: its change request never reached the agent." \
        gh api "repos/$REPO/actions/workflows/$ROUTER_WORKFLOW/dispatches" --method POST \
          -f ref="$DEFAULT_BRANCH" -f "inputs[operation]=apply-review" -f "inputs[pr-number]=$pr" >/dev/null ||
        echo "::warning::Could not dispatch apply-review for #$pr."
      continue
      ;;
    land)
      if [ "$merge_blocked" = true ]; then
        echo "  #$pr is approved; it waits for the pull request ahead of it."
        continue
      fi
      if [ "$review_timed_out" = true ]; then
        act "Labelling #$pr auto-decided: nobody reviewed it in ${HUMAN_REVIEW_TIMEOUT_HOURS} working hours." \
          gh api "repos/$REPO/issues/$pr/labels" --method POST -f "labels[]=auto-decided" >/dev/null ||
          echo "::warning::Could not label #$pr auto-decided."
      fi
      if act "Landing #$pr: $reason." \
        env PR="$pr" HEAD_SHA="$head_sha" GITHUB_OUTPUT=/dev/null \
          bash "$(dirname "${BASH_SOURCE[0]}")/../land-pull-request/land-pull-request.sh"; then
        merge_blocked=true
        # GitHub closes the linked issue only on a merge into the default branch. A stack child lands
        # in its feature branch, and the gate, which closes it on its own merges, did not merge this
        # one: left open, the child kept its root from ever being gated (a consumer's engine root
        # waited on two finished children).
        if [ "$base_ref" != "$DEFAULT_BRANCH" ] && [ -n "$linked_issue" ] &&
          [ "$(gh pr view "$pr" --repo "$REPO" --json state --jq .state 2>/dev/null)" = MERGED ]; then
          act "Closing #$linked_issue: its pull request #$pr landed in $base_ref." close_landed_child "$linked_issue" "$pr" "$base_ref" ||
            echo "::warning::Could not close #$linked_issue after #$pr landed."
        fi
      else
        echo "::warning::Could not land #$pr; it stays approved for the next tick."
      fi
      continue
      ;;
    wait)
      # Its CI is running: nothing behind it may merge or be brought up to date first, but the
      # pull requests behind it that need repair do not wait for anyone.
      merge_blocked=true
      continue
      ;;
    approve)
      act "Approving the CI runs waiting on #$pr." approve_runs "$head_ref"
      merge_blocked=true
      continue
      ;;
    deepen)
      if [ "$merge_blocked" = true ]; then
        echo "  #$pr waits for the pull request ahead of it before its full CI runs."
        continue
      fi
      if act "Running the full CI on #$pr, which is next in line." deepen_ci "$pr" "${ci_run_id:-}"; then
        merge_blocked=true
        continue
      fi
      # Never a gate on the light run: it could merge code no test has run on. The pull request is
      # skipped this tick and the line moves on, so one that cannot be deepened does not stop the rest.
      echo "::warning::Could not start the full CI on #$pr; it is skipped this tick."
      continue
      ;;
    update)
      if [ "$merge_blocked" = true ]; then
        echo "  #$pr waits for the pull request ahead of it before it is brought up to date."
        continue
      fi
      # Next in line: with tiered CI the run this update starts is the one that decides, so it runs full.
      if [ "${CI_DEPTH_TIERED:-false}" = true ]; then
        act "Asking for the full CI on #$pr before it is brought up to date." mark_full_ci "$pr" ||
          echo "::warning::Could not label #$pr for the full CI; its update runs the light checks."
      fi
      # Merge, never rebase: the gate's pushes are fast-forward only, and so are a person's.
      if act "Merging $base_ref into #$pr so CI judges it against what it will land on." \
        update_branch "$pr" "$head_sha"; then
        merge_blocked=true
        continue
      fi
      echo "::warning::GitHub could not update #$pr from $base_ref; handing it to the gate."
      act "Dispatching the merge gate for #$pr to bring it up to date." \
        dispatch_gate "$pr" success "${ci_run_id:-}" "$attempts"
      merge_blocked=true
      continue
      ;;
    gate)
      conclusion="${ci_conclusion:-}"
      if [ "$ci_status" != completed ] || { [ "$conclusion" != success ] && [ "$conclusion" != failure ]; }; then
        # Only a conflict gets here without a usable verdict on this head. The branch's last
        # verdict tells the gate which path it is on; with none, the repair path resolves it.
        last=$(gh api "repos/$REPO/actions/runs?branch=$head_ref&per_page=100" \
          --jq '[.workflow_runs[] | select(.name == env.CI_WORKFLOW_NAME and .status == "completed"
                  and (.conclusion == "success" or .conclusion == "failure"))]
                | sort_by(.created_at) | last // empty | [.id, .conclusion] | @tsv' 2>/dev/null || true)
        ci_run_id=$(cut -f1 <<<"$last")
        conclusion=$(cut -f2 <<<"$last")
        [ -n "$conclusion" ] || conclusion=failure
      fi
      if [ "$conclusion" = failure ]; then
        # A repair: it pushes and can never merge, so it races nothing. Up to MAX_REPAIRS at once.
        if [ "$live_repairs" -ge "$MAX_REPAIRS" ]; then
          echo "  #$pr needs a repair; ${live_repairs} already in progress, the limit is ${MAX_REPAIRS}."
          continue
        fi
        act "Dispatching a repair gate for #$pr (CI failed, attempt $((attempts + 1)) of $MAX_ATTEMPTS)." \
          dispatch_gate "$pr" failure "${ci_run_id:-}" "$attempts"
        live_repairs=$((live_repairs + 1))
        continue
      fi
      # CI is green on the verdict: this gate may merge, so it goes only when nothing is ahead of it.
      if [ "$merge_blocked" = true ]; then
        echo "  #$pr is ready for the gate; it waits for the pull request ahead of it."
        continue
      fi
      act "Dispatching the merge gate for #$pr (CI $conclusion, attempt $((attempts + 1)) of $MAX_ATTEMPTS)." \
        dispatch_gate "$pr" "$conclusion" "${ci_run_id:-}" "$attempts"
      merge_blocked=true
      continue
      ;;
  esac
done

echo "That is every open pull request this tick could move."
summary ""
summary "Every open pull request was looked at; those that could move have."

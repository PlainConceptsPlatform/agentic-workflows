#!/usr/bin/env bash
# Managed by @plainconceptsplatform/workflows. Source: loops/actions/verify-route-matrix/verify-route-matrix.sh. Update with `workflows update --force`; consumer edits may be overwritten.
# Exercise the router's real classifier. This sources classify-route.sh rather than
# restating it, so a change to the route table cannot pass here by being copied twice.
#
# The same file runs in every consumer, whatever subset of workers it installed: the router is
# regenerated for that subset, so every assertion about a worker or about its router job is
# conditional on the worker file being present. The classifier is the complete route table in
# every repository (a route with no job is a no-op run), so its assertions are unconditional.
#
# This file greps workflow sources for literal `${{ ... }}` expressions on purpose.
# shellcheck disable=SC2016

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKFLOWS_DIR="${HERE}/../../workflows"
ROUTER_YML="${WORKFLOWS_DIR}/work-router.yml"
# The scheduled janitor jobs (housekeeping, audit-close, cleanup-artifacts) live in their own file.
HOUSEKEEPING_WF_YML="${WORKFLOWS_DIR}/agentics-housekeeping.yml"
# The merge train, the merge gate, merge-approved and the hourly reconcile live in their own file.
BELT_WF_YML="${WORKFLOWS_DIR}/agentics-merge-belt.yml"
# bot-approve and the two stack jobs (land-stack-child, stack-landed) live in their own file.
PLUMBING_WF_YML="${WORKFLOWS_DIR}/agentics-pr-plumbing.yml"
IMPLEMENT_WORKER_MD="${WORKFLOWS_DIR}/agent-implement.md"
MERGE_GATE_WORKER_MD="${WORKFLOWS_DIR}/agent-merge-gate.md"

# The audit slot is per repository and lives in the router's own env: block, which a real run
# exports into the classify step. Export it here too, or this file would test the classifier's
# fallback rather than the cron the router actually fires on.
router_env() {
  sed -n "s/^  $1: *//p" "$ROUTER_YML" | head -1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}
# The same lookup in agentics-housekeeping.yml's own env: block.
housekeeping_env() {
  sed -n "s/^  $1: *//p" "$HOUSEKEEPING_WF_YML" | head -1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}
# The same lookup in agentics-merge-belt.yml's own env: block.
belt_env() {
  sed -n "s/^  $1: *//p" "$BELT_WF_YML" | head -1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}
# The same lookup in agentics-pr-plumbing.yml's own env: block.
plumbing_env() {
  sed -n "s/^  $1: *//p" "$PLUMBING_WF_YML" | head -1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'$/\1/"
}
# The workflow file that holds a job: the router, the housekeeping file for the three janitor
# jobs, the merge belt for the merge train's, or the pull request plumbing for bot-approve and
# the stack jobs.
job_file() {
  case "$1" in
    housekeeping | audit-close | cleanup-artifacts) echo "$HOUSEKEEPING_WF_YML" ;;
    call-merge-gate | merge-gate | merge-train | merge-approved | reconcile-bot-pr-runs) echo "$BELT_WF_YML" ;;
    bot-approve | land-stack-child | stack-landed) echo "$PLUMBING_WF_YML" ;;
    *) echo "$ROUTER_YML" ;;
  esac
}
# The App's login is the repository variable BOT_LOGIN with the package default, written as the
# one expression `vars.BOT_LOGIN || 'platform-devbox[bot]'` wherever it is needed: the router's
# TRUSTED_BOTS, bot-approve's `if:` and every worker's GH_AW_ALLOWED_BOTS. Resolve it the way
# GitHub does, for a repository that sets the variable (pass the login) and one that does not
# (pass nothing). A `${{ }}` copy resolves to the login, a bare one in an `if:` to a quoted string.
resolve_bot_login() {
  local login="${1:-}" with='\1'
  [ -z "$login" ] || with="$login"
  sed -E \
    -e "s/\\\$\\{\\{ vars\\.BOT_LOGIN \\|\\| '([^']*)' \\}\\}/${with}/g" \
    -e "s/vars\\.BOT_LOGIN \\|\\| '([^']*)'/'${with}'/g"
}
AUDIT_CRON="$(router_env AUDIT_CRON)"
DOCS_AUDIT_CRON="$(router_env DOCS_AUDIT_CRON)"
export AUDIT_CRON DOCS_AUDIT_CRON

# shellcheck source-path=SCRIPTDIR
# shellcheck source=../classify-route/classify-route.sh
source "${HERE}/../classify-route/classify-route.sh"

# Every worker route the package knows. The ones with a worker file here are installed; the
# others must have no job in this router. Plumbing routes are in every router.
ALL_WORKER_ROUTES=(refine implement triage apply-review merge-gate audit docs-audit release)
PLUMBING_ROUTES=(bot-approve evidence audit-close cleanup-artifacts reconcile-bot-pr-runs housekeeping validate)

worker_installed() {
  [ -f "${WORKFLOWS_DIR}/agent-$1.md" ]
}

INSTALLED_ROUTES=()
EXCLUDED_ROUTES=()
for route in "${ALL_WORKER_ROUTES[@]}"; do
  if worker_installed "$route"; then
    INSTALLED_ROUTES+=("$route")
  else
    EXCLUDED_ROUTES+=("$route")
  fi
done
echo "Installed workers: ${INSTALLED_ROUTES[*]:-(none)}"
[ "${#EXCLUDED_ROUTES[@]}" -eq 0 ] || echo "Not installed: ${EXCLUDED_ROUTES[*]}"

PASS=0
FAIL=0

# `grep -c` exits 1 when it counts zero, and this file runs under `set -e`, so writing
# `n=$(grep -c ...)` against a pattern that is absent ended the whole suite at whatever section
# it had reached, with no error printed and no FAIL counted. That made an assertion of the form
# "this pattern must be GONE" impossible to write here: the moment it held, the suite died. Every
# count goes through this instead, where zero is an answer rather than a failure. Callers pass
# their own grep flags.
count() {
  grep "$@" 2>/dev/null || true
}

# Classify one event and read a single field out of the result.
route_field() {
  local field="$1"
  shift

  local key value
  local -a assignments=("$@")

  (
    unset EVENT ACTION LABEL ISSUE_LABELS EVENT_ISSUE_NUMBER EVENT_PR_NUMBER \
      COMMENT_ON_PR COMMENT_SENDER_TYPE RUN_PR_NUMBER RUN_CONCLUSION RUN_ID \
      SCHEDULE OPERATION INPUT_ISSUE_NUMBER INPUT_PR_NUMBER INPUT_MODE \
      INPUT_CI_CONCLUSION INPUT_CI_RUN_ID INPUT_TRIGGER_KIND PR_MERGED EVIDENCE_ENABLED REVIEW_STATE

    for assignment in "${assignments[@]}"; do
      key="${assignment%%=*}"
      value="${assignment#*=}"
      export "${key}=${value}"
    done

    classify_route | sed -n "s/^${field}=//p"
  )
}

assert() {
  local label="$1" expected="$2" actual="$3"

  if [ "$expected" = "$actual" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n  expected: %s\n  actual:   %s\n' "$label" "$expected" "$actual" >&2
  fi
}

assert_route() {
  local label="$1" expected="$2"
  shift 2
  assert "$label" "$expected" "$(route_field route "$@")"
}

echo "── Label events ──────────────────────────────────────────────────────────"
assert_route "human refine label waits for authorization" none \
  EVENT=issues ACTION=labeled LABEL=refine ACTOR=maintainer EVENT_ISSUE_NUMBER=42
assert_route "bot refine label routes to refine" refine \
  EVENT=issues ACTION=labeled LABEL=refine ACTOR=platform-devbox[bot] EVENT_ISSUE_NUMBER=42
assert_route "human implement label waits for authorization" none \
  EVENT=issues ACTION=labeled LABEL=implement ACTOR=maintainer EVENT_ISSUE_NUMBER=42
assert_route "bot implement label routes to implement" implement \
  EVENT=issues ACTION=labeled LABEL=implement ACTOR=platform-devbox[bot] EVENT_ISSUE_NUMBER=42
assert_route "human feature label waits for authorization" none \
  EVENT=issues ACTION=labeled LABEL=feature ACTOR=maintainer EVENT_ISSUE_NUMBER=350
assert_route "unrelated label routes nowhere" none \
  EVENT=issues ACTION=labeled LABEL=documentation EVENT_ISSUE_NUMBER=42
assert_route "issue opened without labels routes to triage" triage \
  EVENT=issues ACTION=opened EVENT_ISSUE_NUMBER=42
assert_route "issue opened with refine label skips triage" none \
  EVENT=issues ACTION=opened 'ISSUE_LABELS=["refine"]' EVENT_ISSUE_NUMBER=42
assert_route "issue opened with implement label skips triage" none \
  EVENT=issues ACTION=opened 'ISSUE_LABELS=["implement"]' EVENT_ISSUE_NUMBER=42
assert_route "a human triage label routes to triage" triage \
  EVENT=issues ACTION=labeled LABEL=triage ACTOR=maintainer EVENT_ISSUE_NUMBER=42
assert_route "a bot triage label routes nowhere" none \
  EVENT=issues ACTION=labeled LABEL=triage ACTOR=platform-devbox[bot] EVENT_ISSUE_NUMBER=42
assert_route "implement + bot-working without feature routes to implement" implement \
  EVENT=issues ACTION=labeled LABEL=bot-working 'ISSUE_LABELS=["implement","bot-working"]' EVENT_ISSUE_NUMBER=300
assert "refine label starts a first pass" first \
  "$(route_field refine-mode EVENT=issues ACTION=labeled LABEL=refine ACTOR=platform-devbox[bot] EVENT_ISSUE_NUMBER=42)"

echo "── Comment events ────────────────────────────────────────────────────────"
assert_route "a comment on a pull request routes to apply-review" apply-review \
  EVENT=issue_comment COMMENT_ON_PR=true EVENT_ISSUE_NUMBER=7
assert_route "the bot's own comment on a pull request never re-enters apply-review" none \
  EVENT=issue_comment COMMENT_ON_PR=true COMMENT_SENDER_TYPE=Bot EVENT_ISSUE_NUMBER=7
assert_route "an author reply on a refine issue re-refines" refine \
  EVENT=issue_comment COMMENT_ON_PR=false COMMENT_SENDER_TYPE=User \
  'ISSUE_LABELS=["refine","review"]' EVENT_ISSUE_NUMBER=42
assert "an author reply is a rerefine pass" rerefine \
  "$(route_field refine-mode EVENT=issue_comment COMMENT_ON_PR=false \
    COMMENT_SENDER_TYPE=User 'ISSUE_LABELS=["refine"]' EVENT_ISSUE_NUMBER=42)"
assert_route "the bot's own comment never re-enters refine" none \
  EVENT=issue_comment COMMENT_ON_PR=false COMMENT_SENDER_TYPE=Bot \
  'ISSUE_LABELS=["refine"]' EVENT_ISSUE_NUMBER=42
assert_route "a comment on an issue without refine routes nowhere" none \
  EVENT=issue_comment COMMENT_ON_PR=false COMMENT_SENDER_TYPE=User \
  'ISSUE_LABELS=["bug"]' EVENT_ISSUE_NUMBER=42
assert_route "a comment on a triage issue re-triages" triage \
  EVENT=issue_comment COMMENT_ON_PR=false COMMENT_SENDER_TYPE=User \
  'ISSUE_LABELS=["triage"]' EVENT_ISSUE_NUMBER=42
assert "a triage re-trigger is a retriage pass" retriage \
  "$(route_field triage-mode EVENT=issue_comment COMMENT_ON_PR=false \
    COMMENT_SENDER_TYPE=User 'ISSUE_LABELS=["triage"]' EVENT_ISSUE_NUMBER=42)"
assert_route "the bot's own comment never re-enters triage" none \
  EVENT=issue_comment COMMENT_ON_PR=false COMMENT_SENDER_TYPE=Bot \
  'ISSUE_LABELS=["triage"]' EVENT_ISSUE_NUMBER=42

echo "── Closed issues ─────────────────────────────────────────────────────────"
assert_route "a closing comment on a refine issue does not re-refine" none \
  EVENT=issue_comment COMMENT_ON_PR=false COMMENT_SENDER_TYPE=User \
  ISSUE_STATE=closed 'ISSUE_LABELS=["refine"]' EVENT_ISSUE_NUMBER=42
assert_route "a comment on a closed issue never re-triages" none \
  EVENT=issue_comment COMMENT_ON_PR=false COMMENT_SENDER_TYPE=User \
  ISSUE_STATE=closed 'ISSUE_LABELS=["triage"]' EVENT_ISSUE_NUMBER=42
assert_route "a work label added to a closed issue routes nowhere" none \
  EVENT=issues ACTION=labeled LABEL=bot-working ISSUE_STATE=closed \
  'ISSUE_LABELS=["implement"]' EVENT_ISSUE_NUMBER=42
assert_route "a closed issue reopened as opened still routes nowhere while closed" none \
  EVENT=issues ACTION=opened ISSUE_STATE=closed 'ISSUE_LABELS=[]' EVENT_ISSUE_NUMBER=42
assert_route "a comment on a closed pull request still routes to apply-review" apply-review \
  EVENT=issue_comment COMMENT_ON_PR=true ISSUE_STATE=closed EVENT_ISSUE_NUMBER=7
assert_route "an open refine issue is unaffected by the closed guard" refine \
  EVENT=issue_comment COMMENT_ON_PR=false COMMENT_SENDER_TYPE=User \
  ISSUE_STATE=open 'ISSUE_LABELS=["refine"]' EVENT_ISSUE_NUMBER=42

echo "── Review events ─────────────────────────────────────────────────────────"
assert_route "a review comment routes to apply-review" apply-review \
  EVENT=pull_request_review_comment EVENT_PR_NUMBER=7
assert_route "a submitted review routes to apply-review" apply-review \
  EVENT=pull_request_review EVENT_PR_NUMBER=7
assert_route "a review requesting changes routes to apply-review" apply-review \
  EVENT=pull_request_review REVIEW_STATE=changes_requested EVENT_PR_NUMBER=7
assert_route "an approval routes to merge-approved" merge-approved \
  EVENT=pull_request_review REVIEW_STATE=approved EVENT_PR_NUMBER=7
assert "merge-approved carries the pull request" 7 \
  "$(route_field pr-number EVENT=pull_request_review REVIEW_STATE=approved EVENT_PR_NUMBER=7)"
assert_route "a pull_request_target routes to bot-approve" bot-approve \
  EVENT=pull_request_target ACTION=opened
assert_route "a merged pull request routes to evidence" evidence \
  EVENT=pull_request_target ACTION=closed PR_MERGED=true EVENT_PR_NUMBER=7
assert "evidence carries the merged pull request" 7 \
  "$(route_field pr-number EVENT=pull_request_target ACTION=closed PR_MERGED=true EVENT_PR_NUMBER=7)"
assert_route "a pull request closed unmerged does not route to evidence" bot-approve \
  EVENT=pull_request_target ACTION=closed PR_MERGED=false EVENT_PR_NUMBER=7
assert_route "EVIDENCE_ENABLED=false turns the merge route off" none \
  EVENT=pull_request_target ACTION=closed PR_MERGED=true EVENT_PR_NUMBER=7 EVIDENCE_ENABLED=false

echo "── CI completion ─────────────────────────────────────────────────────────"
# A CI verdict moves the merge train, green or red; the train picks which pull request the gate
# takes. Dispatching the gate for the run's own pull request is how a night of them raced each
# other for the default branch.
assert_route "a failed App CI run on a pull request moves the merge train" merge-train   EVENT=workflow_run RUN_PR_NUMBER=7 RUN_CONCLUSION=failure RUN_ID=99
assert_route "a green App CI run on a pull request moves the merge train" merge-train   EVENT=workflow_run RUN_PR_NUMBER=7 RUN_CONCLUSION=success RUN_ID=99
assert "the train hears the CI conclusion" failure   "$(route_field ci-conclusion EVENT=workflow_run RUN_PR_NUMBER=7     RUN_CONCLUSION=failure RUN_ID=99)"
assert "the train hears the CI run id" 99   "$(route_field ci-run-id EVENT=workflow_run RUN_PR_NUMBER=7     RUN_CONCLUSION=failure RUN_ID=99)"
assert_route "a cancelled App CI run moves nothing" none   EVENT=workflow_run RUN_PR_NUMBER=7 RUN_CONCLUSION=cancelled RUN_ID=99
assert_route "a failed CI run with no pull request routes nowhere" none   EVENT=workflow_run RUN_PR_NUMBER= RUN_CONCLUSION=failure RUN_ID=99
# A consumer CI hands its verdict over with GITHUB_TOKEN. Old CIs dispatch merge-gate; that is a
# CI completion, so it moves the train instead of jumping the queue. A person or the train itself
# dispatching merge-gate still reaches the gate.
assert_route "a consumer CI's merge-gate handover moves the train" merge-train   EVENT=workflow_dispatch OPERATION=merge-gate INPUT_PR_NUMBER=7 ACTOR='github-actions[bot]'
assert "the handover carries its verdict to the train" success   "$(route_field ci-conclusion EVENT=workflow_dispatch OPERATION=merge-gate INPUT_PR_NUMBER=7     ACTOR='github-actions[bot]' INPUT_CI_CONCLUSION=success INPUT_CI_RUN_ID=5)"
assert_route "the train's own gate dispatch reaches the gate" merge-gate   EVENT=workflow_dispatch OPERATION=merge-gate INPUT_PR_NUMBER=7 ACTOR='platform-devbox[bot]'
assert_route "merge-train dispatch needs no pull request" merge-train   EVENT=workflow_dispatch OPERATION=merge-train
assert "a merge-train handover carries its run id" 5   "$(route_field ci-run-id EVENT=workflow_dispatch OPERATION=merge-train INPUT_PR_NUMBER=7     INPUT_CI_CONCLUSION=failure INPUT_CI_RUN_ID=5)"

echo "── Schedules ─────────────────────────────────────────────────────────────"
while read -r cron; do
  selected="$(route_field route EVENT=schedule "SCHEDULE=${cron}")"

  if [ "$selected" = "none" ]; then
    FAIL=$((FAIL + 1))
    echo "FAIL: cron '${cron}' in work-router.yml maps to no route" >&2
  else
    PASS=$((PASS + 1))
    echo "  ${cron} -> ${selected}"
  fi
done < <(sed -n 's/^ *- cron: "\([^"]*\)".*/\1/p' "$ROUTER_YML")

assert_route "an unknown cron routes nowhere" none EVENT=schedule "SCHEDULE=0 0 30 2 *"

echo "── Manual dispatch ───────────────────────────────────────────────────────"
assert_route "refine dispatch needs an issue number" none \
  EVENT=workflow_dispatch OPERATION=refine INPUT_ISSUE_NUMBER=
assert_route "refine dispatch rejects a non-numeric issue" none \
  EVENT=workflow_dispatch OPERATION=refine INPUT_ISSUE_NUMBER=abc
assert_route "refine dispatch accepts a positive issue" refine \
  EVENT=workflow_dispatch OPERATION=refine INPUT_ISSUE_NUMBER=42
assert_route "triage dispatch accepts a positive issue" triage \
  EVENT=workflow_dispatch OPERATION=triage INPUT_ISSUE_NUMBER=42
assert_route "triage dispatch needs an issue number" none \
  EVENT=workflow_dispatch OPERATION=triage INPUT_ISSUE_NUMBER=
assert "triage dispatch defaults to first pass" first \
  "$(route_field triage-mode EVENT=workflow_dispatch OPERATION=triage INPUT_ISSUE_NUMBER=42)"
assert_route "merge-gate dispatch needs a pull request number" none \
  EVENT=workflow_dispatch OPERATION=merge-gate INPUT_PR_NUMBER=0
assert_route "merge-gate dispatch accepts a positive pull request" merge-gate \
  EVENT=workflow_dispatch OPERATION=merge-gate INPUT_PR_NUMBER=7
assert "merge-gate dispatch defaults its attempt count to zero" 0 \
  "$(route_field merge-gate-attempts EVENT=workflow_dispatch OPERATION=merge-gate INPUT_PR_NUMBER=7)"
assert "merge-gate dispatch forwards the attempt count" 3 \
  "$(route_field merge-gate-attempts EVENT=workflow_dispatch OPERATION=merge-gate INPUT_PR_NUMBER=7 INPUT_ATTEMPTS_SO_FAR=3)"
# A worker re-dispatches itself when a run dies before producing an answer, so the count has to
# survive the round trip or the budget never advances and the retry never stops. The field is
# `attempts` for every route now: it was `implement-attempts`, set in the else-branch of a test
# on refine, so a refine retry arrived as attempt zero and could never reach the park.
assert "a dispatch defaults its attempt count to zero" 0 \
  "$(route_field attempts EVENT=workflow_dispatch OPERATION=implement INPUT_ISSUE_NUMBER=42)"
assert "implement dispatch forwards the attempt count" 2 \
  "$(route_field attempts EVENT=workflow_dispatch OPERATION=implement INPUT_ISSUE_NUMBER=42 INPUT_ATTEMPTS_SO_FAR=2)"
assert_route "release dispatch needs no numbers" release \
  EVENT=workflow_dispatch OPERATION=release
assert_route "evidence dispatch with a pull request routes to evidence" evidence \
  EVENT=workflow_dispatch OPERATION=evidence INPUT_PR_NUMBER=7
assert_route "evidence dispatch without a pull request routes nowhere" none \
  EVENT=workflow_dispatch OPERATION=evidence INPUT_PR_NUMBER=
assert_route "evidence dispatch runs even where the merge route is off" evidence \
  EVENT=workflow_dispatch OPERATION=evidence INPUT_PR_NUMBER=7 EVIDENCE_ENABLED=false
assert_route "the retired visual-verify operation routes nowhere" none \
  EVENT=workflow_dispatch OPERATION=visual-verify INPUT_PR_NUMBER=7
assert_route "reconcile-bot-pr-runs dispatch needs no numbers" reconcile-bot-pr-runs \
  EVENT=workflow_dispatch OPERATION=reconcile-bot-pr-runs
assert_route "an unknown operation routes nowhere" none \
  EVENT=workflow_dispatch OPERATION=deploy-everything
assert "a scheduled audit reports its trigger kind" scheduled \
  "$(route_field trigger-kind EVENT=schedule "SCHEDULE=17 1 * * 1")"

assert "a dispatched audit reports its trigger kind" manual \
  "$(route_field trigger-kind EVENT=workflow_dispatch OPERATION=audit INPUT_TRIGGER_KIND=manual)"

assert_route "the docs audit slot reaches its route" docs-audit \
  EVENT=schedule "SCHEDULE=${DOCS_AUDIT_CRON:-47 2 1,15 * *}"
assert_route "a dispatched docs audit reaches its route" docs-audit \
  EVENT=workflow_dispatch OPERATION=docs-audit
assert "a scheduled docs audit reports its trigger kind, or its cheap exit never fires" scheduled \
  "$(route_field trigger-kind EVENT=schedule "SCHEDULE=${DOCS_AUDIT_CRON:-47 2 1,15 * *}")"

echo "── Prompt hygiene ────────────────────────────────────────────────────────"

# Everything below a worker's frontmatter is the prompt. Three things must not be in one.
#
# A `gh` call, because the shared CI agent config says the GitHub CLI is intentionally
# unauthenticated and the agent must never use it for GitHub reads or writes. A prompt that
# orders one burns turns and fails; implement carried a `gh pr list` for weeks, asking the agent
# to redo a check the router had already done before dispatching it.
#
# A duplicate step number, because these are ordered instruction lists and a step that says
# "go to step 6" cannot resolve when there are two. implement had two 6s with contradictory
# rules ("exactly one" and "at least one" safe output), refine had two 5s, apply-review two 9s.
#
# A Mermaid diagram, because it is documentation that the model is charged for on every run and
# then told to ignore. They live in docs/diagrams.md.
PROMPT_OK=1
for worker in "${WORKFLOWS_DIR}"/agent-*.md; do
  [ -f "$worker" ] || continue
  name=$(basename "$worker")
  # The prompt starts after the closing --- of the frontmatter.
  fm_end=$(awk 'NR>1 && /^---[[:space:]]*$/{print NR; exit}' "$worker")
  [ -n "$fm_end" ] || { PROMPT_OK=0; echo "FAIL: ${name} has no frontmatter terminator" >&2; continue; }
  prompt=$(tail -n "+$((fm_end + 1))" "$worker")

  if grep -qE '(^|[^[:alnum:]_-])gh (pr|issue|api|run|release|workflow|auth) ' <<<"$prompt"; then
    PROMPT_OK=0
    echo "FAIL: ${name}'s prompt tells the agent to run gh; the CLI is unauthenticated in CI" >&2
    grep -nE '(^|[^[:alnum:]_-])gh (pr|issue|api|run|release|workflow|auth) ' <<<"$prompt" >&2
  fi

  if grep -q '```mermaid' <<<"$prompt"; then
    PROMPT_OK=0
    echo "FAIL: ${name}'s prompt contains a Mermaid diagram; diagrams belong in docs/diagrams.md" >&2
  fi

  # Top-level steps only: an indented "1." is a sub-list and numbers restart legitimately.
  dupes=$(grep -oE '^[0-9]+\. ' <<<"$prompt" | tr -d '. ' | sort -n | uniq -d | tr '\n' ' ')
  if [ -n "${dupes// /}" ]; then
    PROMPT_OK=0
    echo "FAIL: ${name}'s prompt repeats step number(s): ${dupes}" >&2
  fi

  # A multi-line env value does not survive compilation: gh-aw joins it onto one line in the
  # lock, so a Markdown table written across five lines in the source reaches the agent as a
  # single unreadable row. Verified against a compiled lock. Block the YAML block scalars that
  # produce one, so the flattening is a failed check rather than a silently useless value.
  block_scalars=$(awk '
    /^env:$/ { inenv = 1; next }
    inenv && /^[^ ]/ { inenv = 0 }
    inenv && /^  [A-Za-z_][A-Za-z0-9_]*: *[|>]-?[0-9]* *$/ { print $1 }
  ' "$worker" | tr -d ':' | tr '\n' ' ')
  if [ -n "${block_scalars// /}" ]; then
    PROMPT_OK=0
    echo "FAIL: ${name} declares env value(s) as a multi-line block, which the compiler flattens: ${block_scalars}" >&2
  fi
done
if [ "$PROMPT_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── Router wiring ─────────────────────────────────────────────────────────"

# Two router values are needed where GitHub evaluates no expression, so the installer mirrors
# them out of env: into a literal. A copy that drifts fails in the direction that hurts: the
# gate silently reads a CI workflow nobody runs, or the audit fires on a cron the classifier
# maps to no route. Neither produces a red run, so assert the copies here.
MIRROR_OK=1
ci_name="$(router_env CI_WORKFLOW_NAME)"
trigger_name="$(sed -n 's/^ *workflows: \["\(.*\)"\] *$/\1/p' "$BELT_WF_YML" | head -1)"
if [ -z "$ci_name" ]; then
  MIRROR_OK=0; echo "FAIL: work-router.yml defines no CI_WORKFLOW_NAME in its env: block" >&2
elif [ "$ci_name" != "$trigger_name" ]; then
  MIRROR_OK=0
  echo "FAIL: agentics-merge-belt.yml's workflow_run trigger names '${trigger_name}' but work-router.yml's env.CI_WORKFLOW_NAME is '${ci_name}'" >&2
fi
if [ "$(belt_env CI_WORKFLOW_NAME)" != "$ci_name" ]; then
  MIRROR_OK=0
  echo "FAIL: agentics-merge-belt.yml's env.CI_WORKFLOW_NAME is '$(belt_env CI_WORKFLOW_NAME)' but work-router.yml's is '${ci_name}'" >&2
fi
if grep -q '^  workflow_run:' "$ROUTER_YML"; then
  MIRROR_OK=0
  echo "FAIL: work-router.yml still has a workflow_run trigger; CI completions belong to agentics-merge-belt.yml" >&2
fi
# The audit cron only exists in a router that installed the audit worker.
if worker_installed audit; then
  cron_line="$(sed -n 's/^ *- cron: "\([^"]*\)" # audit slot.*/\1/p' "$ROUTER_YML" | head -1)"
  if [ -z "$AUDIT_CRON" ]; then
    MIRROR_OK=0; echo "FAIL: work-router.yml defines no AUDIT_CRON in its env: block" >&2
  elif [ "$AUDIT_CRON" != "$cron_line" ]; then
    MIRROR_OK=0
    echo "FAIL: the audit slot cron is '${cron_line}' but env.AUDIT_CRON is '${AUDIT_CRON}'" >&2
  fi
fi
if worker_installed docs-audit; then
  cron_line="$(sed -n 's/^ *- cron: "\([^"]*\)" # docs-audit slot.*/\1/p' "$ROUTER_YML" | head -1)"
  if [ -z "$DOCS_AUDIT_CRON" ]; then
    MIRROR_OK=0; echo "FAIL: work-router.yml defines no DOCS_AUDIT_CRON in its env: block" >&2
  elif [ "$DOCS_AUDIT_CRON" != "$cron_line" ]; then
    MIRROR_OK=0
    echo "FAIL: the docs-audit slot cron is '${cron_line}' but env.DOCS_AUDIT_CRON is '${DOCS_AUDIT_CRON}'" >&2
  fi
fi
# And nothing may go back to naming the CI workflow directly: a second literal is a second
# thing to keep in step, and the one that gets forgotten is the one inside a jq filter.
if [ "$(count -c '"App: CI"' "$ROUTER_YML")" -gt 1 ] || [ "$(count -c '"App: CI"' "$BELT_WF_YML")" -gt 2 ]; then
  MIRROR_OK=0
  echo "FAIL: the CI workflow name is hardcoded outside env: and the belt's mirrored trigger" >&2
  grep -n '"App: CI"' "$ROUTER_YML" "$BELT_WF_YML" >&2
fi

# Bot logins are the same shape of problem. Most sites read env.TRUSTED_BOTS, but a job-level
# `if:` cannot: GitHub does not expose the env context there, so bot-approve keeps literals and
# they have to agree. Assert every bot login written anywhere in the router, or in
# agentics-pr-plumbing.yml where bot-approve now lives, is in the list.
trusted="$(router_env TRUSTED_BOTS | resolve_bot_login)"
if [ -z "$trusted" ]; then
  MIRROR_OK=0; echo "FAIL: work-router.yml defines no TRUSTED_BOTS in its env: block" >&2
else
  while IFS= read -r login; do
    [ -n "$login" ] || continue
    case " $trusted " in
      *" $login "*) ;;
      *)
        MIRROR_OK=0
        echo "FAIL: work-router.yml names bot '${login}' but env.TRUSTED_BOTS does not list it" >&2
        ;;
    esac
  done < <(grep -ohE "'(app/[a-z-]+|[a-z-]+\[bot\])'|\"(app/[a-z-]+|[a-z-]+\[bot\])\"" "$ROUTER_YML" "$PLUMBING_WF_YML" |
    tr -d "'\"" | sort -u)
fi
if [ "$MIRROR_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

# Third-party action pins are the same shape of problem. Every `uses:` in a package-managed
# file is pinned to a full commit SHA, and one action must resolve to exactly one SHA across
# the whole package: the router, the workers, the shared mechanics and the composite actions
# are installed together, so two pins for one action mean two versions of it run in the same
# repository, and the older one is invisible until it breaks. That is how the merge-belt
# dispatchers ran create-github-app-token v2.0.6 for a release while every worker ran v3.2.0:
# nothing failed, nothing flagged it, and the action that receives the App's private key was
# the stale one. Templates are excluded: they are consumer-owned from installation and
# deliberately carry their own versions (the CI templates pin download-artifact v6 while the
# loops pin v8). A floating tag (`@v4`) is a missing pin and fails the same check.
PIN_OK=1
declare -A PIN_SEEN
PKG_ROOT="$(cd "${HERE}/../../.." && pwd)"
pin_scan() {
  local file="$1" line action ref
  # Resolve to an absolute path so the package-relative name in the failure reads like the
  # source tree, not like this script's location.
  file="$(cd "$(dirname "$file")" && pwd)/$(basename "$file")"
  local shown="${file#"${PKG_ROOT}/"}"
  # Anchored on the line start so a comment quoting a `uses:` cannot match, and tolerant of
  # both spellings (`uses:` as a mapping key and `- uses:` as a list item). Local composite
  # actions (`./.github/actions/...`) and docker refs carry no `@` and never match.
  local pin_re='^[[:space:]]*-?[[:space:]]*uses:[[:space:]]+([A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+)@([A-Za-z0-9._-]+)'
  while IFS= read -r line; do
    [[ "$line" =~ $pin_re ]] || continue
    action="${BASH_REMATCH[1]}"
    ref="${BASH_REMATCH[2]}"
    if [ "${PIN_SEEN[$action]+set}" ] && [ "${PIN_SEEN[$action]}" != "$ref" ]; then
      PIN_OK=0
      echo "FAIL: ${shown} pins ${action}@${ref} but ${PIN_SEEN[$action]} is pinned elsewhere; one action, one pin" >&2
    else
      PIN_SEEN[$action]="$ref"
    fi
    if [ "${#ref}" -ne 40 ]; then
      PIN_OK=0
      echo "FAIL: ${shown} uses ${action}@${ref}; a tag is mutable, pin the full commit SHA" >&2
    fi
  done < "$file"
}
for pin_file in "$ROUTER_YML" "${WORKFLOWS_DIR}"/agent-*.md "${WORKFLOWS_DIR}"/shared/*.md \
  "${WORKFLOWS_DIR}"/authorize-bot-work.yml "${HERE}/.."/*/action.yml; do
  [ -f "$pin_file" ] || continue
  pin_scan "$pin_file"
done
if [ "$PIN_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

# Run the belt's own jq, rather than reading it. The filter that picks which open pull requests
# the hourly reconcile job acts on was written as
#   ((env.TRUSTED_BOTS | split(" ")) | index(.user.login) != null)
# which dies at runtime with `Cannot index array with string "user"`, because inside index() the
# input is the array, not the pull request. Every assertion here passed: one checked the bot
# logins were listed in TRUSTED_BOTS, another that the router named no bot outside that list.
# Nothing executed the program. It failed hourly in production for a day, on the one job whose
# purpose is to keep stuck pull requests moving. Extract it and give it inputs.
BELT_OK=1
bot_pr_filter=$(awk '/jq -r --arg repo "\$REPO"/{found=1;next} found && /^ *'"'"' \|$/{exit} found' "$BELT_WF_YML")
if [ -z "$bot_pr_filter" ]; then
  BELT_OK=0
  echo "FAIL: could not extract the open-pull-request filter from agentics-merge-belt.yml" >&2
else
  # One of each: a trusted App under both spellings, a human, a draft, and a fork.
  belt_fixture='[
    {"number":11,"draft":false,"user":{"login":"app/github-actions"},"head":{"ref":"a","sha":"s1","repo":{"full_name":"o/r"}}},
    {"number":12,"draft":false,"user":{"login":"platform-devbox[bot]"},"head":{"ref":"b","sha":"s2","repo":{"full_name":"o/r"}}},
    {"number":13,"draft":false,"user":{"login":"a-person"},"head":{"ref":"c","sha":"s3","repo":{"full_name":"o/r"}}},
    {"number":14,"draft":true,"user":{"login":"app/github-actions"},"head":{"ref":"d","sha":"s4","repo":{"full_name":"o/r"}}},
    {"number":15,"draft":false,"user":{"login":"app/github-actions"},"head":{"ref":"e","sha":"s5","repo":{"full_name":"fork/r"}}}
  ]'
  if ! selected=$(printf '%s' "$belt_fixture" |
    TRUSTED_BOTS="$trusted" jq -r --arg repo "o/r" "$bot_pr_filter" 2>&1 | cut -f1 | tr '\n' ' '); then
    BELT_OK=0
    echo "FAIL: the open-pull-request filter does not run: ${selected}" >&2
  elif [ "$(echo "$selected" | tr -s ' ')" != "11 12 " ]; then
    BELT_OK=0
    echo "FAIL: the belt selected pull requests [${selected}]; expected the two bot-authored ones (11 12)" >&2
  fi
fi
if [ "$BELT_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

# The two guards in the stale-reservation sweep, executed rather than read.
#
# Both were dead in production for as long as they existed. They matched `#N` with a `\b` word
# boundary written as `\\b` inside a double-quoted bash string -- and bash halves that to `\b`,
# which jq's string parser reads as a BACKSPACE (0x08), not as a boundary. So the regex hunted
# for a character no title or body contains, both guards returned 0 every time, and the sweep
# cleared `bot-working` off every issue that carried it: live queued runs included. Watched it
# happen in the dogfood repository twenty minutes after that repository existed.
#
# Implement carries the same filter to decide whether a pull request already closes its issue,
# and it was dead the same way, which is the most likely source of the same-day duplicate pull
# requests in the backlog.
#
# There is no backslash in the fix and no way to reintroduce one by accident: the subject gains a
# trailing space, so a number at the end of a body is still followed by a non-digit, and the
# pattern matches `[^0-9]`. Four quoting layers cannot eat a character class.
SWEEP_OK=1
# The live runs come from status-filtered queries. Reading the repository's latest hundred runs of
# any kind let a long-queued implement fall out of the window, and the sweep cleared bot-working
# from issues whose runs were alive (Pliny-Bot #693 and #707).
if grep -q 'gh api "repos/\$REPO/actions/runs?per_page=100"' "$BELT_WF_YML" ||
  ! grep -qF 'actions/runs?status=$status&per_page=100' "$BELT_WF_YML"; then
  SWEEP_OK=0
  echo "FAIL: the stale-reservation sweep must read live runs by status, not the latest hundred runs" >&2
fi
if ! grep -qF 'test(\"#${issue}[^0-9]\")' "$BELT_WF_YML"; then
  SWEEP_OK=0
  echo "FAIL: the stale-reservation sweep does not match a run title with a character class; a word boundary there is eaten by bash and jq" >&2
else
  sweep_runs='{"workflow_runs":[
    {"status":"queued","display_title":"Working (Refine): a thing (#1)"},
    {"status":"completed","display_title":"Working (Refine): another (#2)"},
    {"status":"in_progress","display_title":"Working (Implement): more (#10)"}
  ]}'
  # The same program the router runs, with the same escaping, expanded the same way.
  live_for() {
    jq "[.workflow_runs[]
      | select(.status == \"queued\" or .status == \"in_progress\" or .status == \"pending\" or .status == \"waiting\")
      | select((.display_title + \" \") | test(\"#${1}[^0-9]\"))] | length" <<<"$sweep_runs"
  }
  for probe in "1:1" "2:0" "10:1" "3:0"; do
    issue="${probe%%:*}"; want="${probe##*:}"
    got=$(live_for "$issue" 2>&1)
    if [ "$got" != "$want" ]; then
      SWEEP_OK=0
      echo "FAIL: the sweep's live-run check said ${got} live run(s) for #${issue}, expected ${want}" >&2
    fi
  done

  sweep_pulls='[
    {"number":11,"body":"Closes #1 and some detail."},
    {"number":12,"body":"fixes #22"},
    {"number":13,"body":"Mentions #9 but closes nothing."},
    {"number":14,"body":"closes #5"}
  ]'
  has_pr_for() {
    jq "[.[] | select(((.body // \"\") + \" \") | ascii_downcase | test(\"clos(e|es|ed) #${1}[^0-9]|fix(es|ed)? #${1}[^0-9]|resolves? #${1}[^0-9]\"))] | length" <<<"$sweep_pulls"
  }
  # The last cases are what the boundary is for: a bare mention is not a close, `#22` must not
  # answer for `#2`, and the trailing space is what makes `closes #5` at the end of a body match.
  for probe in "1:1" "22:1" "9:0" "2:0" "5:1" "999:0"; do
    issue="${probe%%:*}"; want="${probe##*:}"
    got=$(has_pr_for "$issue" 2>&1)
    if [ "$got" != "$want" ]; then
      SWEEP_OK=0
      echo "FAIL: the open-pull-request guard found ${got} for #${issue}, expected ${want}" >&2
    fi
  done
fi
if [ "$SWEEP_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

# And nothing may go back to a word boundary in a double-quoted jq program anywhere, because the
# failure is silent in both directions: the filter matches nothing and the job stays green.
BOUNDARY_OK=1
for candidate in "$ROUTER_YML" "$BELT_WF_YML" "$HOUSEKEEPING_WF_YML" "$PLUMBING_WF_YML" "${WORKFLOWS_DIR}"/agent-*.md; do
  [ -f "$candidate" ] || continue
  offenders=$(grep -n -- '--jq "' "$candidate" 2>/dev/null | grep -F '\b' || true)
  if [ -n "$offenders" ]; then
    BOUNDARY_OK=0
    echo "FAIL: $(basename "$candidate") uses a word boundary inside a double-quoted jq program, which bash and jq turn into a backspace:" >&2
    printf '  %s\n' "$offenders" | cut -c1-160 >&2
  fi
done
if [ "$BOUNDARY_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

# `review` must not be a one-way door. It used to be: authorize-bot-work refused to fire on an
# issue carrying it, and the classifier refuses to route while it is set, so a person adding
# `refine` to a parked issue got nothing at all no run, no comment, no error. Triage's own
# needs-maintainer verdict tells the maintainer to do exactly that, so the bot was giving an
# instruction the machine ignored. authorize-bot-work now clears `review` before handing over,
# which is what makes the human's decision stick.
AUTHORIZE_YML="${WORKFLOWS_DIR}/authorize-bot-work.yml"
if [ -f "$AUTHORIZE_YML" ]; then
  DOOR_OK=1
  authorize_if=$(sed -n '/^    if: >/,/^    runs-on:/p' "$AUTHORIZE_YML")
  if grep -q "labels\.\*\.name, 'review'" <<<"$authorize_if"; then
    DOOR_OK=0
    echo "FAIL: authorize-bot-work refuses issues carrying review; a human could not un-park one" >&2
  fi
  # It must still refuse the bot, and an issue another run already owns.
  grep -q "endsWith(github.actor, '\[bot\]')" <<<"$authorize_if" || {
    DOOR_OK=0
    echo "FAIL: authorize-bot-work no longer excludes bot actors; it would re-trigger itself" >&2
  }
  grep -q "labels\.\*\.name, 'bot-working'" <<<"$authorize_if" || {
    DOOR_OK=0
    echo "FAIL: authorize-bot-work no longer excludes an issue a run already owns" >&2
  }
  # The hand-off has to clear review BEFORE adding bot-working, because bot-working is the event
  # the classifier reads: the other order raises an event whose payload still carries review.
  remove_line=$(grep -n -- '--remove-label "review"' "$AUTHORIZE_YML" | head -1 | cut -d: -f1)
  add_line=$(grep -n -- '--add-label "bot-working"' "$AUTHORIZE_YML" | head -1 | cut -d: -f1)
  if [ -z "$remove_line" ] || [ -z "$add_line" ] || [ "$remove_line" -ge "$add_line" ]; then
    DOOR_OK=0
    echo "FAIL: authorize-bot-work must remove review before adding bot-working (review=${remove_line:-none} bot-working=${add_line:-none})" >&2
  fi
  if [ "$DOOR_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

# The classifier's own guard stays: it stops the bot re-triggering itself while a human is
# needed. Both halves matter, so assert the pair rather than either alone.
assert_route "a bot-working event on a review-labelled issue still routes nowhere" none \
  EVENT=issues ACTION=labeled LABEL=bot-working ACTOR=platform-devbox[bot] \
  'ISSUE_LABELS=["implement","review"]' EVENT_ISSUE_NUMBER=42
assert_route "and routes normally once review has been cleared" implement \
  EVENT=issues ACTION=labeled LABEL=bot-working ACTOR=platform-devbox[bot] \
  'ISSUE_LABELS=["implement"]' EVENT_ISSUE_NUMBER=42

# GitHub evaluates every Actions expression in a workflow file, including ones written inside
# shell comments. An empty pair is not a valid expression and fails the whole file to parse,
# with an error that points at a line number rather than saying what is wrong. Prose about
# expressions must not contain one.
empty_expr=$(grep -rl -e '${{[[:space:]]*}}' "${WORKFLOWS_DIR}"/*.yml "${WORKFLOWS_DIR}"/*.md 2>/dev/null || true)
if [ -z "$empty_expr" ]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: workflow files contain an empty Actions expression:" >&2
  while IFS= read -r offending; do echo "  $offending" >&2; done <<<"$empty_expr"
fi

# A hyphen inside a ${{ }} property path is parsed as subtraction, so the reference silently
# resolves to nothing and the rendered prompt keeps the raw expression. Underscores only.
if worker_installed implement; then
  if ! grep -qE 'needs\.[a-z_]+\.outputs\.[a-zA-Z0-9_]*-' "$IMPLEMENT_WORKER_MD"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: implement worker reads a hyphenated job output inside an expression" >&2
    grep -nE 'needs\.[a-z_]+\.outputs\.[a-zA-Z0-9_]*-' "$IMPLEMENT_WORKER_MD" >&2
  fi
fi

# A worker that prints `${{ env.NAME }}` without defining NAME in its own env: block renders
# an empty value, and the model fills the gap itself. That is how a child shipped `dotnet build
# --no-restore` against an unrestored workspace: the verification block was empty. Every name a
# worker prints must be defined in that worker. The values are consumer-owned (a consumer may
# split VERIFY_COMMANDS per area, or keep one); only the wiring is asserted here.
VERIFY_OK=1
for worker in "${WORKFLOWS_DIR}"/agent-*.md; do
  [ -f "$worker" ] || continue
  while read -r name; do
    [ -n "$name" ] || continue
    if ! grep -q "^  ${name}:" "$worker"; then
      VERIFY_OK=0
      echo "FAIL: $(basename "$worker") prints env.${name} without defining it" >&2
    fi
  done < <(grep -oE '\$\{\{ *env\.[A-Za-z_][A-Za-z0-9_]* *\}\}' "$worker" | sed -E 's/.*env\.([A-Za-z_][A-Za-z0-9_]*).*/\1/' | sort -u)
done
if [ "$VERIFY_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

# A protected path holds the merge for a human but must never stop the agent repairing failed
# CI on those same files, or the pull request strands with nobody able to fix it. That pair of
# conditions is decided once, in protected_changes.outputs.holds_review, and read everywhere
# else; it used to be restated at eight call sites. Auto-merge stays blocked separately, by
# conclude's own guard on requires_review, which holds even when CI failed.
if worker_installed implement && worker_installed merge-gate; then
  PROTECTED_OK=1
  grep -Fq 'protected-files: allowed' "$IMPLEMENT_WORKER_MD" || PROTECTED_OK=0
  grep -Fq 'protected-files: allowed' "$MERGE_GATE_WORKER_MD" || PROTECTED_OK=0
  grep -Fq "holds_review: \${{ steps.blast.outputs.requires_review == 'true' && needs.subject.outputs.conclusion != 'failure' }}" "$MERGE_GATE_WORKER_MD" || PROTECTED_OK=0
  # The decision must not be re-derived anywhere: one definition, everything else reads it.
  if [ "$(count -c "requires_review == 'true' && needs.subject.outputs.conclusion != 'failure'" "$MERGE_GATE_WORKER_MD")" -ne 1 ]; then
    PROTECTED_OK=0
    echo "FAIL: the protected-files hold is derived in more than one place; read holds_review instead" >&2
  fi
  # And conclude must still refuse to merge a protected pull request whatever CI said.
  grep -Fq "needs.protected_changes.outputs.requires_review != 'true' || needs.validate_output.outputs.outcome != 'auto-merge'" "$MERGE_GATE_WORKER_MD" || PROTECTED_OK=0
  if [ "$PROTECTED_OK" -eq 1 ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: protected changes must allow failed-CI repair while remaining held from merge" >&2
  fi
fi

# gh-aw folds the worker's top-level `if:` into the generated activation job but computes
# activation's `needs` on its own: only custom jobs the prompt references AND that declare no
# `needs:` are hoisted. A guard with its own `needs:` (protected_changes needs subject) is read
# before it has run, resolves to '' and gates nothing, unless it is listed in `on.needs`, the
# documented way to add jobs to pre_activation and activation. Inline list form is expected.
if worker_installed merge-gate; then
  TOP_IF="$(tr -d '\r' <"$MERGE_GATE_WORKER_MD" | sed -n 's/^if: //p')"
  ON_NEEDS="$(tr -d '\r' <"$MERGE_GATE_WORKER_MD" | sed -n '/^on:$/,/^[a-z]/p' |
    sed -n 's/^  needs: *\[\(.*\)\].*/\1/p' | tr -d ' ' | tr ',' '\n')"
  ACTIVATION_OK=1
  [ -n "$TOP_IF" ] || { ACTIVATION_OK=0; echo "FAIL: could not read the merge-gate worker's top-level if" >&2; }
  while read -r job; do
    [ -n "$job" ] || continue
    if tr -d '\r' <"$MERGE_GATE_WORKER_MD" | sed -n "/^  ${job}:$/,/^  [a-z_]*:$/p" | grep -q '^    needs:' &&
      ! grep -qx "$job" <<<"$ON_NEEDS"; then
      ACTIVATION_OK=0
      echo "FAIL: merge-gate top-level if reads needs.${job}, which has its own needs and is not in on.needs; activation would read it before it runs" >&2
    fi
  done < <(grep -oE 'needs\.[a-z_]+\.' <<<"$TOP_IF" | sed 's/^needs\.//; s/\.$//' | sort -u)
  if [ "$ACTIVATION_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

  # The merge belt is serial for the whole repository: several overnight pull requests
  # mean every merge moves the default branch under the rest, and gates running at once
  # rebase onto bases other gates are about to invalidate. A per-issue group here would
  # reintroduce that race, so assert the repo-wide lock is the one in use. The exception is a gate
  # handed red CI: it repairs and pushes and can never merge, so it queues per pull request.
  gate_group="$(sed -n '/^  call-merge-gate:/,/^    permissions:/p' "$BELT_WF_YML" | grep 'group:')"
  if grep -q "'merge-belt'" <<<"$gate_group" &&
    grep -q "ci-conclusion == 'failure' && format('merge-repair-{0}', needs.classify.outputs.pr-number)" <<<"$gate_group"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: call-merge-gate must queue on merge-belt, and only a gate handed red CI may queue per pull request instead" >&2
  fi
fi

# The belt is the merge train now: one gate at a time, oldest pull request first. Its I/O lives in
# the merge-train action and every rule it learned as the belt is asserted there.
#
# A verdict is the gate marker AND a `**Verdict:**` line together. Comments carrying the marker
# alone were progress notes and failed attempts, and the belt read every one of them as final: a
# crashed or OOM-killed gate parked its pull request for the rest of the night. Attempts are
# counted separately and capped.
TRAIN_SH="${HERE}/../merge-train/merge-train.sh"
if worker_installed merge-gate; then
  BELT_OK=1
  if [ ! -f "$TRAIN_SH" ]; then
    BELT_OK=0; echo "FAIL: the merge gate is installed without the merge-train action" >&2
  else
    grep -q 'agent-merge-gate-attempt' "$TRAIN_SH" ||
      { BELT_OK=0; echo "FAIL: the merge train never counts gate attempts" >&2; }
    grep -qF 'contains("<!-- agent-merge-gate -->")) and (.body | test("Verdict:' "$TRAIN_SH" ||
      { BELT_OK=0; echo "FAIL: the train's verdict detection must pair the gate marker with a Verdict line" >&2; }
    grep -qF 'inputs[attempts_so_far]=' "$TRAIN_SH" ||
      { BELT_OK=0; echo "FAIL: the train must forward attempts_so_far to the gate" >&2; }
    # One gate at a time, found by the title run-name gives it. The belt looked for a title that
    # run-name had stopped producing, saw no live gate ever, and dispatched #680 five times in
    # an hour onto a belt that runs one gate at a time.
    gate_title="$(sed -n "s/.*format('\(Agent: Merge Gate - PR #\){0}{1}'.*/\1/p" "$BELT_WF_YML" | head -1)"
    grep -q "' (repair)'" "$BELT_WF_YML" ||
      { BELT_OK=0; echo "FAIL: run-name must mark a gate handed red CI as a (repair), the train counts them by it" >&2; }
    if [ -z "$gate_title" ] || ! grep -qF "GATE_TITLE_PREFIX=\"${gate_title}\"" "$TRAIN_SH"; then
      BELT_OK=0
      echo "FAIL: the train looks for live gates titled differently from what run-name names them ('${gate_title:-unread}')" >&2
    fi
    # A conflicting pull request has no refs/pull/N/merge, so CI can never run on its head; the
    # train hands it to the gate on the branch's last verdict rather than waiting forever.
    grep -qF 'actions/runs?branch=$head_ref' "$TRAIN_SH" ||
      { BELT_OK=0; echo "FAIL: the train must gate a conflicting pull request on its branch's last verdict" >&2; }
    # GitHub computes mergeability on demand and the first read answers UNKNOWN.
    grep -q 'mergeable=$(mergeable_state' "$TRAIN_SH" ||
      { BELT_OK=0; echo "FAIL: the train must poll the mergeable state; a single read answers UNKNOWN" >&2; }
    # The park is keyed to the head commit, never the CI time: a CI re-run must not reopen a park
    # a person owns.
    grep -qF '[ "$verdict_at" \> "$head_committed" ]' "$TRAIN_SH" ||
      { BELT_OK=0; echo "FAIL: the train must key a verdict's park to the head commit" >&2; }
  fi
  # The App token: a dispatch or a branch update made with GITHUB_TOKEN starts no workflow.
  train_job="$(sed -n '/^  merge-train:$/,/^  [a-z-]*:$/p' "$BELT_WF_YML")"
  if ! grep -q 'token: ${{ steps.app-token.outputs.token }}' <<<"$train_job" ||
    ! grep -q 'group: merge-train' <<<"$train_job" ||
    ! grep -q 'needs: \[classify, call-merge-gate\]' <<<"$train_job"; then
    BELT_OK=0
    echo "FAIL: the merge-train job must use the App token, hold the merge-train lock and tick after the gate" >&2
  fi
  if [ "$BELT_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

# GitHub delivers workflow_run only for CI runs whose actor is a human, so a bot-updated pull
# request's CI never reaches the router's CI-completion route. The package ships a dispatch job in
# templates/ci that hands the verdict over from inside CI; a consumer CI workflow, where one exists
# beside the router, must carry it or those pull requests wait for the hourly tick.
for ci in "${WORKFLOWS_DIR}/ci.yml" "${WORKFLOWS_DIR}/app-ci.yml"; do
  [ -f "$ci" ] || continue
  if grep -qE 'operation=merge-(gate|train)' "$ci"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $(basename "$ci") hands no CI verdict to the merge train; pull requests would wait for the hourly tick" >&2
  fi
done
for template in "${HERE}/../../templates/ci/"*.yml; do
  [ -f "$template" ] || continue
  # Only a template that runs on pull requests has a verdict to hand over. The weekly mutation
  # run is deliberately never on a pull request (quality-mutation.yml), so it has none.
  grep -qE '^  pull_request(_target)?:' "$template" || continue
  if grep -q 'operation=merge-train' "$template" && ! grep -q "pull_request.user.type == 'Bot'" "$template"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $(basename "$template") must hand every same-repository pull request's verdict to the merge train" >&2
  fi
done

# The router forwards a fact to a worker by reading `needs.classify.outputs.<x>`; a name the
# classify job does not export resolves to '' with no error. That is how the gate received
# attempts_so_far='' (the classifier emitted merge-gate-attempts, the job never exported it),
# fromJson('') killed the incomplete job before its attempt comment, and the belt re-dispatched
# the same crash every hour. Every name the router reads must be exported by the classify job.
CLASSIFY_OK=1
for classify_file in "$ROUTER_YML" "$BELT_WF_YML" "$PLUMBING_WF_YML"; do
  CLASSIFY_EXPORTS="$(tr -d '\r' <"$classify_file" |
    sed -n '/^  classify:$/,/^  [a-z-]*:$/p' |
    sed -n '/^    outputs:$/,/^    [a-z]*:$/p' |
    sed -n 's/^      \([a-zA-Z0-9_-]*\):.*/\1/p')"
  [ -n "$CLASSIFY_EXPORTS" ] || { CLASSIFY_OK=0; echo "FAIL: could not read the classify job's outputs from $(basename "$classify_file")" >&2; }
  while read -r name; do
    [ -n "$name" ] || continue
    if ! grep -qx "$name" <<<"$CLASSIFY_EXPORTS"; then
      CLASSIFY_OK=0
      echo "FAIL: $(basename "$classify_file") reads needs.classify.outputs.${name} but its classify job does not export it" >&2
    fi
  done < <(grep -oE 'needs\.classify\.outputs\.[a-zA-Z0-9_-]+' "$classify_file" | sed 's/.*\.//' | sort -u)
done
if [ "$CLASSIFY_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

if worker_installed merge-gate; then
  # fromJson('') is a hard failure ("Error reading JToken"), and a workflow_call input arrives as
  # '' whenever the caller passes an empty expression, declared default or not. The gate must never
  # hand a raw input to fromJson; `inputs.x || '0'` reads the empty case as zero.
  if ! grep -qE "fromJson\(inputs\.[a-zA-Z0-9_]+\)" "$MERGE_GATE_WORKER_MD"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: merge-gate worker calls fromJson on a raw input; an empty caller value kills the job" >&2
    grep -nE "fromJson\(inputs\.[a-zA-Z0-9_]+\)" "$MERGE_GATE_WORKER_MD" >&2
  fi

  # The worker's own comments must keep the distinction: progress notes carry no marker,
  # failed attempts carry the attempt marker, verdicts carry the marker AND the Verdict line.
  # Four verdict sites: the owner-review hold on the issue, the agent's report on the issue,
  # conclude's disposition block on the pull request itself, and the park that records an
  # unusable report as a decision so the belt stops dispatching it.
  if grep -q 'ATTEMPT_MARKER: "<!-- agent-merge-gate-attempt -->"' "$MERGE_GATE_WORKER_MD" &&
    [ "$(count -c '\${{ env.GATE_MARKER }}' "$MERGE_GATE_WORKER_MD")" -eq 4 ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: merge-gate worker must keep verdict and attempt markers distinct" >&2
  fi
fi

# add-issue-labels and remove-issue-labels split `labels` on newlines. A caller that joined two
# names with a comma removed one label called "bot-working,pr-pending": a 404 the action swallows
# on purpose, so the release never happened and Pliny-Bot #49/#54 carried implement, pr-pending
# and review together for a day. Callers use block scalars, one label per line; the actions also
# accept commas so a consumer copy of an old caller keeps working.
LABELS_OK=1
if grep -nE '^[[:space:]]+labels: [^|>].*,' "${WORKFLOWS_DIR}"/agent-*.md >&2 2>/dev/null; then
  LABELS_OK=0
  echo "FAIL: a worker passes comma-joined labels to a label action; use a block scalar, one label per line" >&2
fi
for action in add-issue-labels remove-issue-labels; do
  if ! grep -qF 'split(/\r?\n|,/)' "${HERE}/../${action}/action.yml"; then
    LABELS_OK=0
    echo "FAIL: ${action} must accept comma-separated labels as well as one per line" >&2
  fi
done
if [ "$LABELS_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

if worker_installed merge-gate; then
  # The agent's fix reaches the branch as a bundle applied fast-forward only (apply-agent-output).
  # gh-aw's push tool description tells the model to rebase, and a rebased branch cannot
  # fast-forward: the push is refused and the verdict is lost (Pliny-Bot run 33952565835). The
  # worker must start on the pull request branch and must never say `git rebase`. Its progress
  # comment is posted on the first attempt only; retries are recorded by the attempt comment.
  BRANCH_OK=1
  # Path B: staged safe outputs, applied by conclude with the App token. Without `staged: true`
  # gh-aw's safe_outputs job writes too, and it runs first: it pushed a flattened single-parent
  # commit with GITHUB_TOKEN, which lost the agent's merge, left the pull request conflicting,
  # and started no CI, because GITHUB_TOKEN writes raise no events.
  if ! grep -qE '^  staged: true' "$MERGE_GATE_WORKER_MD"; then
    BRANCH_OK=0; echo "FAIL: merge-gate safe-outputs must be staged; conclude owns the write path" >&2
  fi
  if grep -q 'git rebase' "$MERGE_GATE_WORKER_MD"; then
    BRANCH_OK=0; echo "FAIL: merge-gate worker tells the agent to rebase; the push is fast-forward only" >&2
  fi
  if ! grep -q 'name: Check out the pull request branch' "$MERGE_GATE_WORKER_MD"; then
    BRANCH_OK=0; echo "FAIL: merge-gate worker must check out the pull request branch before the agent starts" >&2
  fi
  if ! grep -qF "conclusion == 'failure' && (inputs.attempts_so_far || '0') == '0'" "$MERGE_GATE_WORKER_MD"; then
    BRANCH_OK=0; echo "FAIL: the reserve job's progress comment must be posted on the first attempt only" >&2
  fi
  # A conflicting pull request has no CI run to read logs from, so the gate is handed empty
  # failure artifacts. Read on its own that looks like "no evidence", and the agent asked for a
  # human instead of resolving the conflict that caused it.
  if ! grep -qF 'Empty failure evidence is not a reason to ask for review' "$MERGE_GATE_WORKER_MD"; then
    BRANCH_OK=0
    echo "FAIL: the gate must treat empty failure evidence on a conflicting PR as the conflict to fix" >&2
  fi
  if [ "$BRANCH_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

  # pr-pending means a pull request for this issue is open and waiting. Only merging retires it.
  # Every other path (the protected-files hold, a review verdict, a failed attempt) leaves the
  # pull request open, and stripping the label there produced a board where issues with open
  # pull requests looked like they had none. It went unnoticed while the label actions silently
  # removed nothing, so the two bugs hid each other.
  PENDING_OK=1
  grep -q '^  PR_PENDING_LABEL:' "$MERGE_GATE_WORKER_MD" ||
    { PENDING_OK=0; echo "FAIL: merge gate lost its PR_PENDING_LABEL definition" >&2; }
  if [ "$(count -c '\${{ env.PR_PENDING_LABEL }}' "$MERGE_GATE_WORKER_MD")" -ne 1 ]; then
    PENDING_OK=0
    echo "FAIL: pr-pending must be removed in exactly one place, the merge path" >&2
    grep -n '\${{ env.PR_PENDING_LABEL }}' "$MERGE_GATE_WORKER_MD" >&2
  fi
  # And that one place has to be the merge outcome, not a hold or a failed attempt.
  grep -B16 '\${{ env.PR_PENDING_LABEL }}' "$MERGE_GATE_WORKER_MD" | grep -q "outcome == 'auto-merge'" ||
    { PENDING_OK=0; echo "FAIL: the only pr-pending removal must sit under the auto-merge disposition" >&2; }

  # The invariant only ever looked at the merge gate, so apply-review quietly stripped the label
  # on its already-satisfied and needs-human paths both of which leave the pull request open.
  # The one file the check ignored was the one breaking it. Look at every worker: implement adds
  # the label, merge-gate removes it on merge, nobody else may touch it.
  for worker in "${WORKFLOWS_DIR}"/agent-*.md; do
    [ -f "$worker" ] || continue
    case "$(basename "$worker")" in
      agent-merge-gate.md | agent-implement.md) continue ;;
    esac
    if grep -q 'remove-issue-labels' "$worker" &&
      grep -A8 'remove-issue-labels' "$worker" | grep -q 'env.PR_PENDING_LABEL'; then
      PENDING_OK=0
      echo "FAIL: $(basename "$worker") removes pr-pending; only the merge gate's merge path may" >&2
    fi
  done
  if [ "$PENDING_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

if worker_installed implement; then
  # "No pull request" has two causes and they need different words. gh-aw pushes through the
  # GraphQL signed-commits API, which rebases onto the current parent, so a `main` that moved
  # under a long run conflicts; gh-aw then keeps the work by filing the patch as an issue rather
  # than dropping it. Numa #657 hit this: a 50 KB patch that passed every validation gate, filed
  # as issue #658, while the worker told the reader "nothing landed" and flagged a retry that
  # would conflict the same way. The two paths must stay distinguishable, and both must be driven
  # by a job output rather than by parsing prose.
  #
  # The discriminator is the item counter. `code_push_failure_count` looks like the right signal
  # and is not: the deliberate reproduction on dogfood #10 filed the patch as #11 and still
  # reported `Status: success`, `Successful: 1` and a resolved `GH_AW_CODE_PUSH_FAILURE_COUNT: 0`,
  # so a worker gated on that count posts "nothing landed" over the top of a patch that exists.
  # `create_pull_request` is the only safe output implement permits, so one succeeded item with
  # no pull request number means the push fell back; nothing produced leaves the counter at 0.
  PUSH_FALLBACK_OK=1
  if ! grep -qF 'process_safe_outputs_items_succeeded' "$IMPLEMENT_WORKER_MD"; then
    PUSH_FALLBACK_OK=0
    echo "FAIL: implement does not read process_safe_outputs_items_succeeded, so a conflicted push reads as 'nothing landed'" >&2
  fi
  # Regating on the count that gh-aw leaves at 0 through a fallback is the specific regression.
  # Matched on the `if:` line only: the comment above the branch names the count to explain why
  # it is the wrong signal, and a bare symbol grep would fire on that prose instead of the guard.
  if [ "$(count -cE '^ *if:.*code_push_failure_count' "$IMPLEMENT_WORKER_MD")" -ne 0 ]; then
    PUSH_FALLBACK_OK=0
    echo "FAIL: implement gates a no-pull-request path on code_push_failure_count, which is 0 when gh-aw files the patch as an issue" >&2
  fi
  grep -qF 'env.PUSH_CONFLICT_COMMENT' "$IMPLEMENT_WORKER_MD" || {
    PUSH_FALLBACK_OK=0
    echo "FAIL: implement no longer says env.PUSH_CONFLICT_COMMENT on any path" >&2
  }
  # Collapsing this back into whatever covers the other endings is the regression this guards: it
  # is defined once in the env block and printed on exactly one path. The four messages it used to
  # be paired with are asserted together under "Ways a run ends with nothing".
  if [ "$(count -cF 'env.PUSH_CONFLICT_COMMENT' "$IMPLEMENT_WORKER_MD")" -ne 1 ]; then
    PUSH_FALLBACK_OK=0
    echo "FAIL: implement should print the conflicted-push message on exactly one path" >&2
  fi
  # And the two paths must be mutually exclusive, or a conflicted push gets both comments.
  if [ "$(count -cF "process_safe_outputs_items_succeeded != '0'" "$IMPLEMENT_WORKER_MD")" -lt 2 ] ||
     [ "$(count -cF "process_safe_outputs_items_succeeded == '0'" "$IMPLEMENT_WORKER_MD")" -lt 2 ]; then
    PUSH_FALLBACK_OK=0
    echo "FAIL: the conflicted-push and no-patch paths in implement are not mutually exclusive" >&2
  fi
  if [ "$PUSH_FALLBACK_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

  # A provider outage kills a run in a couple of minutes with no answer, and the same issue used
  # to be handed to a human for it. The implement worker retries those and only those: a run that
  # worked for half an hour and then failed produced an answer that was wrong, and repeating it
  # costs the fleet the same half hour to be wrong again.
  IMPLEMENT_RETRY_OK=1
  for needle in 'RETRY_UNDER_MINUTES' 'ATTEMPT_MARKER' 'attempts_so_far' 'operation=implement'; do
    grep -qF "$needle" "$IMPLEMENT_WORKER_MD" || {
      IMPLEMENT_RETRY_OK=0
      echo "FAIL: implement worker lost its retry belt: no '$needle'" >&2
    }
  done
  # Park and retry are mutually exclusive: the retry path must never add the review label, and
  # the park path must never re-dispatch.
  grep -A3 'Flag for human review' "$IMPLEMENT_WORKER_MD" | grep -q "retry != 'true'" ||
    grep -B3 'Flag for human review' "$IMPLEMENT_WORKER_MD" | grep -q "retry != 'true'" || {
      IMPLEMENT_RETRY_OK=0
      echo "FAIL: the implement worker must not flag review on a run it is about to retry" >&2
    }
  if [ "$IMPLEMENT_RETRY_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

# A queued worker can start long after it was dispatched. If triage concluded
# needs-maintainer while the run waited in a queue, the issue carries review and
# the verdict must stand: the reserve step clears review blindly, so eligibility
# has to catch it first (Pliny-Bot #372).
for route in implement refine; do
  worker_md="${WORKFLOWS_DIR}/agent-${route}.md"
  [ -f "$worker_md" ] || continue
  if grep -q 'index("review")' "$worker_md"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: agent-${route} eligibility does not guard against the review label; a queued worker could override a triage verdict" >&2
  fi
done

if worker_installed merge-gate; then
  # A failed attempt must not strip `implement`: identify-gate-subject refuses an issue
  # without it, so the first crash would starve every retry at the subject check.
  if grep -A9 'Park the issue' "$MERGE_GATE_WORKER_MD" | grep -q 'REVIEW_LABEL' &&
    ! grep -qF 'labels: ${{ env.WORKING_LABEL }},${{ env.IMPLEMENT_LABEL }}' "$MERGE_GATE_WORKER_MD"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the incomplete job must keep implement and only park on an exhausted budget" >&2
  fi
fi

# This repository is public. Every route a human can start from a comment, a review or a
# label must pass the authorize gate, or anyone able to comment can start a model run that
# writes code. Asserted here because removing the gate would otherwise be a silent, one-line
# change that nothing fails on.
for route in refine implement apply-review; do
  worker_installed "$route" || continue
  if grep -qE "route == '${route}'.*needs\.authorize\.outputs\.trusted == 'true'" "$ROUTER_YML"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: route '${route}' does not require needs.authorize.outputs.trusted" >&2
  fi
done

# Triage runs under a trusted App identity. Outside collaborators are admitted only to
# the deterministic dispatcher; the worker call itself requires a trusted actor.
if worker_installed triage; then
  if grep -qE "dispatch-triage:.*" "$ROUTER_YML" && \
     grep -qE "route == 'triage'.*is_outside_collaborator == 'true'" "$ROUTER_YML" && \
     grep -qE "route == 'triage'.*trusted == 'true'" "$ROUTER_YML"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: route 'triage' does not dispatch outside collaborators and require a trusted worker actor" >&2
  fi
fi

# Out of scope is the wrong door, not a rejection, and it must never close an issue. Numa#654
# was a reproducible authorization defect that passed nine of ten checks and was closed as
# not_planned with every label stripped, so nobody would ever have found it. The verdict for
# that case is needs-maintainer: open, review label, a maintainer adds refine to take it on.
# Only block closes, and only for work that cannot be done or is unsafe.
if worker_installed triage; then
  TRIAGE_WORKER_MD="${WORKFLOWS_DIR}/agent-triage.md"
  VALIDATE_TRIAGE_SH="${HERE}/../validate-triage-output/validate-triage-output.sh"
  TRIAGE_OK=1

  # The validator is what turns the agent's prose into the outcome the jobs branch on. A
  # verdict it does not know becomes "invalid", which skips conclude entirely and reports the
  # run incomplete, so the prompt and this script have to agree on all four names.
  # Comment lines stripped first: the file explains the verdicts in prose above the program,
  # and a plain search finds the name there even after it has been dropped from the jq
  # alternation, which is exactly the regression this is meant to catch.
  validate_program=$(grep -v '^[[:space:]]*#' "$VALIDATE_TRIAGE_SH")
  for verdict in pass needs-info needs-maintainer block; do
    if [ "$(count -c -- "$verdict" <<<"$validate_program")" -lt 3 ]; then
      TRIAGE_OK=0
      echo "FAIL: validate-triage-output.sh does not accept the '${verdict}' verdict in test(), capture() and the guard" >&2
    fi
    if ! grep -qF "\`**Verdict:** ${verdict}\`" "$TRIAGE_WORKER_MD"; then
      TRIAGE_OK=0
      echo "FAIL: the triage prompt does not offer '**Verdict:** ${verdict}'" >&2
    fi
  done

  # The assertion this whole route turns on: exactly one step closes an issue, and it is
  # reached only by a block verdict.
  closes=$(count -c "state: 'closed'" "$TRIAGE_WORKER_MD")
  if [ "$closes" -ne 1 ]; then
    TRIAGE_OK=0
    echo "FAIL: agent-triage.md closes an issue in ${closes} places; expected exactly one" >&2
  elif ! grep -B12 "state: 'closed'" "$TRIAGE_WORKER_MD" | grep -q "outcome == 'block'"; then
    TRIAGE_OK=0
    echo "FAIL: the triage close step is not guarded on a block verdict alone" >&2
  fi
  if grep -q "outcome == 'needs-maintainer'" "$TRIAGE_WORKER_MD"; then
    if grep -A6 "outcome == 'needs-maintainer'" "$TRIAGE_WORKER_MD" | grep -q "state: 'closed'"; then
      TRIAGE_OK=0
      echo "FAIL: a needs-maintainer verdict closes the issue; it must stay open" >&2
    fi
  else
    TRIAGE_OK=0
    echo "FAIL: agent-triage.md has no needs-maintainer branch in conclude" >&2
  fi

  # Parked, not looping: review goes on so a human sees it, triage comes off so a later
  # comment does not re-enter triage and put it out of scope again for ever.
  maintainer_block=$(sed -n "/outcome == 'needs-maintainer'/,/outcome == 'block'/p" "$TRIAGE_WORKER_MD")
  grep -q 'env.REVIEW_LABEL' <<<"$maintainer_block" || {
    TRIAGE_OK=0
    echo "FAIL: the needs-maintainer branch does not add the review label" >&2
  }
  grep -q 'env.TRIAGE_LABEL' <<<"$maintainer_block" || {
    TRIAGE_OK=0
    echo "FAIL: the needs-maintainer branch does not remove the triage label, so comments would re-trigger triage" >&2
  }

  if [ "$TRIAGE_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

# Every installed worker and every plumbing route has a job; a worker that is not installed
# has none, or the router would call a lock file that does not exist.
# bot-approve's job is in agentics-pr-plumbing.yml, which classifies the same event itself.
for route in "${INSTALLED_ROUTES[@]}" "${PLUMBING_ROUTES[@]}"; do
  route_file="$ROUTER_YML"
  [ "$route" = bot-approve ] && route_file="$PLUMBING_WF_YML"
  if grep -q "route == '${route}'" "$route_file"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $(basename "$route_file") has no job for route '${route}'" >&2
  fi
done
for route in "${EXCLUDED_ROUTES[@]}"; do
  if grep -q "route == '${route}'" "$ROUTER_YML"; then
    FAIL=$((FAIL + 1))
    echo "FAIL: work-router.yml has a job for route '${route}' but agent-${route}.md is not installed" >&2
  else
    PASS=$((PASS + 1))
  fi
done

# merge-approved serves the gate and leaves with it.
if worker_installed merge-gate; then
  if grep -q "route == 'merge-approved'" "$BELT_WF_YML"; then PASS=$((PASS + 1)); else
    FAIL=$((FAIL + 1)); echo "FAIL: agentics-merge-belt.yml has no job for route 'merge-approved'" >&2
  fi
elif grep -q "route == 'merge-approved'" "$ROUTER_YML" "$BELT_WF_YML"; then
  FAIL=$((FAIL + 1)); echo "FAIL: merge-approved is installed without the merge gate" >&2
else
  PASS=$((PASS + 1))
fi

while read -r operation; do
  if grep -q "route == '${operation}'" "$ROUTER_YML"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: dispatch operation '${operation}' has no job in work-router.yml" >&2
  fi
done < <(sed -n '/^      operation:/,/^      issue-number:/p' "$ROUTER_YML" |
  sed -n 's/^          - //p')

# A router job that reads pull requests has to say so. audit-close listed them with only
# contents and issues and failed nightly on a 403 that named the endpoint and nothing else.
# Paired job-to-scope rather than parsed out of each action: the jobs that touch pull
# requests are few and known, and naming them here is what makes the omission visible.
for pr_job in audit-close reconcile-bot-pr-runs merge-train land-stack-child housekeeping; do
  pr_file="$(job_file "$pr_job")"
  if ! grep -q "^  ${pr_job}:$" "$pr_file" 2>/dev/null; then
    continue
  fi
  pr_scopes=$(sed -n "/^  ${pr_job}:$/,/^    steps:$/p" "$pr_file")
  if printf '%s' "$pr_scopes" | grep -qE '^      pull-requests: (read|write)$'; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: job '${pr_job}' in $(basename "$pr_file") reads pull requests but grants no pull-requests scope" >&2
  fi
done

# No written-down passwords in anything this repository ships. A throwaway credential for
# a test container is still a policy finding, and one sat in every consumer's CI for weeks
# until a scan found it rather than us. Two shapes: a password-ish name assigned a quoted
echo "── Housekeeping ──────────────────────────────────────────────────────────"

# The janitor is the only thing in the fleet that deletes a branch and closes an issue nobody
# asked it to close, and it runs unattended every six hours. Its guardrails are one-line
# conditions that would be easy to lose in an edit and impossible to notice afterwards, so
# they are asserted rather than trusted.
HOUSEKEEPING_YML="${HERE}/../housekeeping/action.yml"
if [ -f "$HOUSEKEEPING_YML" ]; then
  HK_OK=1
  hk() {
    grep -qE "$1" "$HOUSEKEEPING_YML" || { HK_OK=0; echo "FAIL: housekeeping ${2}" >&2; }
  }

  # Every write goes through act(), which is the only place dry-run is honoured. A second
  # write path would make --dry-run a lie exactly once, on the run that deletes something.
  hk 'const act = async' 'has no act\(\) wrapper, so dry-run cannot be enforced in one place'
  writes=$(count -cE 'github\.rest\.(issues\.(create|update|createComment|removeLabel|addLabels)|pulls\.create|git\.deleteRef|actions\.createWorkflowDispatch)\(' "$HOUSEKEEPING_YML")
  outside=$(awk '
    /await act\(/ { inact = 1 }
    inact && /github\.rest\.(issues\.(create|update|createComment|removeLabel|addLabels)|pulls\.create|git\.deleteRef|actions\.createWorkflowDispatch)\(/ { seen++ }
    inact && /^          \}\);$/ { inact = 0 }
    END { print seen + 0 }
  ' "$HOUSEKEEPING_YML")
  if [ "$writes" -ne "$outside" ]; then
    HK_OK=0
    echo "FAIL: housekeeping performs ${writes} write(s) but only ${outside} are inside act(); dry-run would not cover the rest" >&2
  fi

  # A branch is someone's work until its pull request is finished. All three guards have to
  # hold: never the default branch, never one with an open pull request, and never one whose
  # pull requests were not all opened by a bot.
  hk "branch\.name === defaultBranch. continue" 'can delete the default branch'
  hk "p\.state === 'open'\)\) continue" 'can delete a branch whose pull request is still open'
  hk 'isBot\(p\.user' 'can delete a branch from a human pull request'
  hk 'forBranch\.length === 0. continue' 'can delete a branch that never had a pull request'

  # Retrying a decision reproduces it. Only a park the machine caused carries `stalled`, and
  # only those may be re-dispatched; everything else is reported.
  hk "labels\.includes\('stalled'\)" 'retries parks that were decisions, not machine failures'
  # Match the guard, not the phrase. `attempts >= maxRetries` also appears in the line that
  # labels the digest entry, so grepping for the words alone still passed with the guard
  # deleted from the `if` -- the same weak-assertion shape that let a deleted triage verdict
  # through because the words survived in a comment.
  hk 'if \(attempts >= maxRetries \|\| !work\) \{' 'has no retry budget guard on the retry path'

  # The gate's scoreboard. These guard the shape of the counting; the arithmetic is run for real
  # by verify-gate-metrics.mjs below, because a rate that is quietly wrong is worse than no rate.
  hk "state: 'closed', sort: 'updated'" 'counts dispositions from closed pull requests, where the merges are'
  hk "parsed !== 'auto-merge'" 'treats only auto-merge as needing nobody'
  hk 'revert \.\*#\(' 'attributes a revert to the pull request its title names'
  hk 'dispositions\[parsed\] = \(dispositions\[parsed\] \?\? 0\) \+ 1' 'tallies every disposition it parses'

  # The janitor closes issues, and the only issues it may close are a split parent whose
  # children are all done and its own digest. Anything else is a person's to close.
  #
  # Counted on the close shape, not on the words. A bare `state: 'closed'` is also how you ask
  # the API for closed things, and the gate metrics list closed pull requests to find the merges:
  # counting the string alone reported that listing as a third close. Every real close states a
  # reason, so that is what is counted, and the assertion below keeps the two from drifting apart
  # by refusing any close that does not. The counted set grew with stacks -- a landing child
  # whose issue close was lost, and a feature issue whose root merged -- and each is named in
  # the Stacked features section below. Two machine-made leftovers joined them in 1.38.0: a
  # fallback issue gh-aw filed for a push that no longer applied, once its story is closed, and an
  # unattended report past its days. Neither is a person's work, and each is named in the
  # leftovers check, so the list here is six.
  closes=$(count -cE "state: 'closed', state_reason:" "$HOUSEKEEPING_YML")
  if grep -nE "issues\.update\(.*state: 'closed'" "$HOUSEKEEPING_YML" | grep -qv "state_reason:"; then
    HK_OK=0
    echo "FAIL: housekeeping closes an issue without a state_reason; the close audit counts on it" >&2
  fi
  if [ "$closes" -eq 6 ]; then
    PASS=$((PASS + 1))
  else
    HK_OK=0
    echo "FAIL: housekeeping closes issues in ${closes} place(s); the split parent, the stack child, the stack feature, the digest, a fallback issue whose story closed and an old unattended report are the six allowed" >&2
  fi

  # A retry is a workflow_dispatch, and GitHub starts no workflow run from an event raised
  # with GITHUB_TOKEN. Wiring the default token here would make every retry a silent no-op:
  # green run, comment posted, labels removed, and nothing ever picks the issue up again.
  hk_job=$(sed -n '/^  housekeeping:$/,/^  [a-z0-9_-]*:$/p' "$HOUSEKEEPING_WF_YML" 2>/dev/null || true)
  if [ -z "$hk_job" ]; then
    HK_OK=0
    echo "FAIL: agentics-housekeeping.yml has no housekeeping job" >&2
  fi
  if printf '%s' "$hk_job" | grep -q 'app-token.outputs.token'; then
    PASS=$((PASS + 1))
  else
    HK_OK=0
    echo "FAIL: the housekeeping job passes a token that cannot start a workflow run; retries would silently do nothing" >&2
  fi
  # Deleting a ref needs contents: write. Without it every delete answers 403 and the sweep
  # reports success having removed nothing.
  if printf '%s' "$hk_job" | grep -qE '^      contents: write$'; then
    PASS=$((PASS + 1))
  else
    HK_OK=0
    echo "FAIL: the housekeeping job deletes branches but grants no contents: write scope" >&2
  fi

  # Every knob the action takes is a repository's to change, so each has to come from the
  # housekeeping file's env: block, which is the one part of the file `workflows update` preserves.
  for knob in HOUSEKEEPING_RETRY_AFTER_HOURS HOUSEKEEPING_MAX_RETRIES HOUSEKEEPING_STALE_PR_DAYS HOUSEKEEPING_DIGEST_TITLE \
    HOUSEKEEPING_CONFIG_RETRY_HOURS HOUSEKEEPING_SLOW_RETRY_DAYS HOUSEKEEPING_SLOW_RETRIES_PER_SWEEP \
    HOUSEKEEPING_REPORT_CLOSE_DAYS; do
    if [ -n "$(housekeeping_env "$knob")" ] && printf '%s' "$hk_job" | grep -q "env.${knob}"; then
      PASS=$((PASS + 1))
    else
      HK_OK=0
      echo "FAIL: ${knob} is not both declared in agentics-housekeeping.yml's env: block and read by the housekeeping job" >&2
    fi
  done

  # Not a grep. The renderer is pulled out of the inline script and run against fixtures: an
  # off-by-one in the rate, or a revert counted against the wrong pull request, would pass every
  # assertion above and still report a number somebody widens trust on.
  METRICS_JS="${HERE}/verify-gate-metrics.mjs"
  if [ -f "$METRICS_JS" ]; then
    if ! node "$METRICS_JS" "$HOUSEKEEPING_YML" >&2; then
      HK_OK=0
      echo "FAIL: the housekeeping gate-metrics renderer does not compute what it claims" >&2
    fi
  fi

  if [ "$HK_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

echo "── Housekeeping workflow ─────────────────────────────────────────────────"

# The janitor jobs left the router for agentics-housekeeping.yml. Both halves of that move are
# asserted, because either half alone fails without a sound: a job in both files runs twice, a
# job in neither never runs, and a cron with no job is a green run that did nothing.
HW_OK=1
hw_fail() { HW_OK=0; echo "FAIL: $1" >&2; }
if [ ! -f "$HOUSEKEEPING_WF_YML" ]; then
  hw_fail "agentics-housekeeping.yml is missing"
else
  for spec in "housekeeping|23 */6 * * *" "audit-close|43 3 * * *" "cleanup-artifacts|0 6 * * *"; do
    job="${spec%%|*}"
    cron="${spec#*|}"
    grep -q "^  ${job}:$" "$HOUSEKEEPING_WF_YML" || hw_fail "agentics-housekeeping.yml has no ${job} job"
    if grep -q "^  ${job}:$" "$ROUTER_YML"; then hw_fail "work-router.yml still has a ${job} job, so it would run twice"; fi
    grep -qF -- "- cron: \"${cron}\"" "$HOUSEKEEPING_WF_YML" || hw_fail "agentics-housekeeping.yml does not schedule ${job} at '${cron}'"
    if grep -qF -- "- cron: \"${cron}\"" "$ROUTER_YML"; then hw_fail "work-router.yml still fires the ${job} cron '${cron}'"; fi
    job_block=$(sed -n "/^  ${job}:$/,/^  [a-z0-9_-]*:$/p" "$HOUSEKEEPING_WF_YML")
    printf '%s' "$job_block" | grep -qF "github.event.schedule == '${cron}'" || hw_fail "the ${job} job does not run on its cron '${cron}'"
    printf '%s' "$job_block" | grep -qF "inputs.operation == '${job}'" || hw_fail "the ${job} job cannot be started by its operation"
    printf '%s' "$job_block" | grep -qF "vars.AGENTIC_WORKFLOWS_DISABLED == ''" || hw_fail "the ${job} job ignores the AGENTIC_WORKFLOWS_DISABLED off switch"
    printf '%s' "$job_block" | grep -qE "^      group: ${job}$" || hw_fail "the ${job} job lost its '${job}' concurrency group"
    # The old entry point still works: the router accepts the operation and forwards it.
    sed -n '/^      operation:/,/^      issue-number:/p' "$ROUTER_YML" | grep -qx "          - ${job}" ||
      hw_fail "work-router.yml no longer accepts operation=${job}"
    sed -n '/^      operation:/,/^      dry-run:/p' "$HOUSEKEEPING_WF_YML" | grep -qx "          - ${job}" ||
      hw_fail "agentics-housekeeping.yml does not offer operation=${job}"
    [ "$(route_field route EVENT=workflow_dispatch "OPERATION=${job}")" = "$job" ] ||
      hw_fail "operation=${job} no longer routes to ${job}, so the router cannot forward it"
  done
  fwd=$(sed -n '/^  forward-housekeeping:$/,/^  [a-z0-9_-]*:$/p' "$ROUTER_YML")
  printf '%s' "$fwd" | grep -qF 'gh workflow run agentics-housekeeping.yml' ||
    hw_fail "work-router.yml does not forward the janitor operations to agentics-housekeeping.yml"
  printf '%s' "$fwd" | grep -qE '^      actions: write$' ||
    hw_fail "the forwarder cannot start a workflow run without actions: write"
  # A value both files need is copied from the router by the installer, so what ships must agree.
  [ "$(router_env MERGE_TRAIN_HOLD_LABEL)" = "$(housekeeping_env MERGE_TRAIN_HOLD_LABEL)" ] ||
    hw_fail "MERGE_TRAIN_HOLD_LABEL differs between work-router.yml and agentics-housekeeping.yml"
  # The janitor's own settings moved with it; a copy left in the router would be dead.
  for knob in HOUSEKEEPING_RETRY_AFTER_HOURS HOUSEKEEPING_MAX_RETRIES HOUSEKEEPING_STALE_PR_DAYS \
    HOUSEKEEPING_DIGEST_TITLE DEPENDABOT_MERGE DEPENDABOT_MERGE_WITHOUT_CHECKS AUDIT_STALE_AFTER_DAYS; do
    [ -z "$(router_env "$knob")" ] || hw_fail "work-router.yml still declares ${knob}; it belongs to agentics-housekeeping.yml"
  done
  grep -q 'Source: loops/workflows/agentics-housekeeping.yml' "$HOUSEKEEPING_WF_YML" ||
    hw_fail "agentics-housekeeping.yml has no ownership header"
fi
if [ "$HW_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── Merge belt workflow ───────────────────────────────────────────────────"

# The merge train's jobs left the router for agentics-merge-belt.yml. As with the janitor, both
# halves of the move are asserted: a job in both files runs twice, a trigger in neither is an event
# nothing hears, and a forward that never arrives looks exactly like a quiet day.
MB_OK=1
mb_fail() { MB_OK=0; echo "FAIL: $1" >&2; }
if [ ! -f "$BELT_WF_YML" ]; then
  mb_fail "agentics-merge-belt.yml is missing"
else
  # The jobs that serve the gate leave with it; the reconcile is always there.
  belt_jobs=(reconcile-bot-pr-runs)
  if worker_installed merge-gate; then belt_jobs+=(call-merge-gate merge-train merge-approved); fi
  for job in classify "${belt_jobs[@]}"; do
    grep -q "^  ${job}:$" "$BELT_WF_YML" || mb_fail "agentics-merge-belt.yml has no ${job} job"
  done
  for job in "${belt_jobs[@]}"; do
    if grep -q "^  ${job}:$" "$ROUTER_YML"; then mb_fail "work-router.yml still has a ${job} job, so it would run twice"; fi
  done
  # The off switch is the classify job's: every other belt job needs it.
  sed -n '/^  classify:$/,/^  [a-z0-9_-]*:$/p' "$BELT_WF_YML" | grep -qF "if: vars.AGENTIC_WORKFLOWS_DISABLED == ''" ||
    mb_fail "the belt's classify job ignores the AGENTIC_WORKFLOWS_DISABLED off switch"
  for job in "${belt_jobs[@]}"; do
    [ "$job" = classify ] && continue
    sed -n "/^  ${job}:$/,/^  [a-z0-9_-]*:$/p" "$BELT_WF_YML" | grep -qE '^    needs: (classify|\[classify)' ||
      mb_fail "the belt's ${job} job does not need classify, so the off switch does not stop it"
  done
  # The events moved with the jobs.
  grep -qF -- '- cron: "17 * * * *"' "$BELT_WF_YML" || mb_fail "agentics-merge-belt.yml does not schedule the hourly reconcile"
  if grep -qF -- '- cron: "17 * * * *"' "$ROUTER_YML"; then mb_fail "work-router.yml still fires the hourly reconcile cron"; fi
  [ "$(route_field route EVENT=schedule 'SCHEDULE=17 * * * *')" = reconcile-bot-pr-runs ] ||
    mb_fail "the hourly cron no longer routes to reconcile-bot-pr-runs"
  for trigger in workflow_run pull_request_review pull_request_target; do
    grep -q "^  ${trigger}:$" "$BELT_WF_YML" || mb_fail "agentics-merge-belt.yml does not hear ${trigger}"
  done
  sed -n '/^  pull_request_target:$/,/^  [a-z_]*:$/p' "$BELT_WF_YML" | grep -qF 'types: [closed]' ||
    mb_fail "agentics-merge-belt.yml must hear only closed pull requests; labeled stays with the router and is forwarded"
  # The run titles merge-train.sh and the housekeeping sweep read.
  if worker_installed merge-gate; then
    grep -qF "format('Agent: Merge Gate - PR #{0}{1}'" "$BELT_WF_YML" || mb_fail "agentics-merge-belt.yml no longer titles a gate run 'Agent: Merge Gate - PR #'"
    if grep -qF "format('Agent: Merge Gate - PR #" "$ROUTER_YML"; then
      mb_fail "work-router.yml still titles a run as a merge gate, so the train would count a forward as a live gate"
    fi
    grep -qF 'GATE_WORKFLOW="agentics-merge-belt.yml"' "$TRAIN_SH" || mb_fail "merge-train.sh dispatches the gate somewhere other than agentics-merge-belt.yml"
    grep -qF 'GATE_WORKFLOWS="agentics-merge-belt.yml work-router.yml"' "$TRAIN_SH" ||
      mb_fail "merge-train.sh must look for live gates in both files while runs started before the split may be queued"
    grep -q 'workflows/work-router.yml/' "$TRAIN_SH" && mb_fail "merge-train.sh still reads or dispatches work-router.yml by name"
  fi
  # Concurrency groups are unchanged by the move.
  sed -n '/^  merge-train:$/,/^  [a-z0-9_-]*:$/p' "$BELT_WF_YML" | grep -qE '^      group: merge-train$' ||
    { worker_installed merge-gate && mb_fail "the merge-train job lost its 'merge-train' concurrency group"; }
  sed -n '/^  merge-approved:$/,/^  [a-z0-9_-]*:$/p' "$BELT_WF_YML" | grep -qF 'group: merge-approved-${{ needs.classify.outputs.pr-number }}' ||
    { worker_installed merge-gate && mb_fail "the merge-approved job lost its 'merge-approved-<pr>' concurrency group"; }
  # The old entry points still work: the router accepts each operation and forwards the route.
  for op in merge-gate merge-train reconcile-bot-pr-runs; do
    { [ "$op" = reconcile-bot-pr-runs ] || worker_installed merge-gate; } || continue
    sed -n '/^      operation:/,/^      issue-number:/p' "$ROUTER_YML" | grep -qx "          - ${op}" ||
      mb_fail "work-router.yml no longer accepts operation=${op}"
    sed -n '/^      operation:/,/^      pr-number:/p' "$BELT_WF_YML" | grep -qx "          - ${op}" ||
      mb_fail "agentics-merge-belt.yml does not offer operation=${op}"
  done
  if worker_installed merge-gate; then
    fwd=$(sed -n '/^  forward-merge-train:$/,/^  [a-z0-9_-]*:$/p' "$ROUTER_YML")
    printf '%s' "$fwd" | grep -qF 'gh workflow run agentics-merge-belt.yml' ||
      mb_fail "work-router.yml does not forward merge-gate and merge-train to agentics-merge-belt.yml"
    # A merge-gate dispatched by github-actions[bot] classifies as a CI handover, so the forward must
    # carry another identity or the gate a person asked for becomes a train tick.
    printf '%s' "$fwd" | grep -qF 'GH_TOKEN: ${{ steps.app-token.outputs.token }}' ||
      mb_fail "the merge-gate forward must use the App token; GITHUB_TOKEN would turn it into a train tick"
    [ "$(route_field route EVENT=workflow_dispatch OPERATION=merge-gate INPUT_PR_NUMBER=7 'ACTOR=platform-devbox[bot]')" = merge-gate ] ||
      mb_fail "a merge-gate forwarded by the App no longer reaches the gate"
    [ "$(route_field route EVENT=pull_request_target ACTION=labeled LABEL=merge-gate EVENT_PR_NUMBER=7)" = merge-gate ] ||
      mb_fail "the merge-gate label no longer routes to merge-gate, so the router cannot forward it"
    printf '%s' "$fwd" | grep -qF "needs.classify.outputs.route == 'merge-gate'" ||
      mb_fail "the forwarder does not pick up the merge-gate route"
  elif grep -q '^  forward-merge-train:$' "$ROUTER_YML"; then
    mb_fail "work-router.yml forwards merge-gate without the merge gate installed"
  fi
  fwd=$(sed -n '/^  forward-reconcile:$/,/^  [a-z0-9_-]*:$/p' "$ROUTER_YML")
  printf '%s' "$fwd" | grep -qF 'gh workflow run agentics-merge-belt.yml' ||
    mb_fail "work-router.yml does not forward reconcile-bot-pr-runs to agentics-merge-belt.yml"
  printf '%s' "$fwd" | grep -qE '^      actions: write$' ||
    mb_fail "the reconcile forwarder cannot start a workflow run without actions: write"
  # The housekeeping sweep ticks the train in its new home and sees gates there.
  HK_ACTION="${HERE}/../housekeeping/action.yml"
  if [ -f "$HK_ACTION" ]; then
    grep -qF "workflow_id: 'agentics-merge-belt.yml'" "$HK_ACTION" || mb_fail "the housekeeping sweep does not tick the merge train in agentics-merge-belt.yml"
    sed -n '/const AGENT_WORKFLOWS = \[/,/\];/p' "$HK_ACTION" | grep -qF "'agentics-merge-belt.yml'" ||
      mb_fail "the housekeeping sweep does not look for stuck runs in agentics-merge-belt.yml"
  fi
  # Values both files need are copied from the router by the installer, so what ships must agree.
  for knob in CI_WORKFLOW_NAME TRUSTED_BOTS MERGE_TRAIN_HOLD_LABEL; do
    [ "$(router_env "$knob")" = "$(belt_env "$knob")" ] ||
      mb_fail "${knob} differs between work-router.yml and agentics-merge-belt.yml"
  done
  # The train's own settings moved with it; a copy left in the router would be dead.
  for knob in MAX_GATE_ATTEMPTS MERGE_TRAIN_MAX_RETRIES MERGE_TRAIN_STACK_ROOT_AUTOMERGE MERGE_TRAIN_DRY_RUN \
    MERGE_TRAIN_REPAIRS MERGE_TRAIN_CI_RERUNS HUMAN_REVIEW_TIMEOUT_HOURS REFINE_ANSWER_TIMEOUT_HOURS; do
    [ -z "$(router_env "$knob")" ] || mb_fail "work-router.yml still declares ${knob}; it belongs to agentics-merge-belt.yml"
    [ -n "$(belt_env "$knob")" ] || mb_fail "agentics-merge-belt.yml does not declare ${knob}"
  done
  grep -q 'Source: loops/workflows/agentics-merge-belt.yml' "$BELT_WF_YML" ||
    mb_fail "agentics-merge-belt.yml has no ownership header"
fi
if [ "$MB_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── PR plumbing workflow ──────────────────────────────────────────────────"

# bot-approve and the stack jobs left the router for agentics-pr-plumbing.yml. As with the belt,
# both halves of the move are asserted: a job in both files runs twice, and an event neither file
# hears is a bot pull request whose CI waits for approval, or a stack that never moves on.
PP_OK=1
pp_fail() { PP_OK=0; echo "FAIL: $1" >&2; }
if [ ! -f "$PLUMBING_WF_YML" ]; then
  pp_fail "agentics-pr-plumbing.yml is missing"
else
  pp_jobs=(bot-approve land-stack-child stack-landed)
  for job in classify "${pp_jobs[@]}"; do
    grep -q "^  ${job}:$" "$PLUMBING_WF_YML" || pp_fail "agentics-pr-plumbing.yml has no ${job} job"
  done
  for job in "${pp_jobs[@]}"; do
    if grep -q "^  ${job}:$" "$ROUTER_YML" "$BELT_WF_YML" "$HOUSEKEEPING_WF_YML"; then
      pp_fail "${job} is still in another workflow, so it would run twice"
    fi
    sed -n "/^  ${job}:$/,/^  [a-z0-9_-]*:$/p" "$PLUMBING_WF_YML" | grep -qE '^    needs: (classify|\[classify)' ||
      pp_fail "the plumbing's ${job} job does not need classify, so the off switch does not stop it"
  done
  sed -n '/^  classify:$/,/^  [a-z0-9_-]*:$/p' "$PLUMBING_WF_YML" | grep -qF "if: vars.AGENTIC_WORKFLOWS_DISABLED == ''" ||
    pp_fail "the plumbing's classify job ignores the AGENTIC_WORKFLOWS_DISABLED off switch"
  # Every pull request event bot-approve answered in the router reaches it here; the router keeps
  # only labeled (the merge-gate label) and closed (evidence).
  sed -n '/^  pull_request_target:$/,/^  [a-z_]*:$/p' "$PLUMBING_WF_YML" | grep -qF 'types: [opened, synchronize, reopened, labeled, closed]' ||
    pp_fail "agentics-pr-plumbing.yml must hear opened, synchronize, reopened, labeled and closed pull requests"
  sed -n '/^  pull_request_target:$/,/^  [a-z_]*:$/p' "$ROUTER_YML" | grep -qF 'types: [labeled, closed]' ||
    pp_fail "work-router.yml must hear only labeled and closed pull requests; the rest belong to agentics-pr-plumbing.yml"
  for trigger in issues issue_comment pull_request_review pull_request_review_comment workflow_run schedule workflow_dispatch; do
    if grep -q "^  ${trigger}:$" "$PLUMBING_WF_YML"; then pp_fail "agentics-pr-plumbing.yml hears ${trigger}, which none of its jobs answers"; fi
  done
  # The classifier still sends these events where the jobs expect them.
  [ "$(route_field route EVENT=pull_request_target ACTION=synchronize EVENT_PR_NUMBER=7)" = bot-approve ] ||
    pp_fail "a pushed pull request no longer routes to bot-approve"
  [ "$(route_field route EVENT=pull_request_target ACTION=labeled LABEL=bug EVENT_PR_NUMBER=7)" = bot-approve ] ||
    pp_fail "a pull request labeled other than merge-gate no longer routes to bot-approve"
  # The guards that keep pull request code and other actors out did not move a character.
  sed -n '/^  bot-approve:$/,/^  [a-z0-9_-]*:$/p' "$PLUMBING_WF_YML" |
    grep -qF "(github.actor == 'app/github-actions' || github.actor == (vars.BOT_LOGIN || 'platform-devbox[bot]'))" ||
    pp_fail "bot-approve no longer approves for the two bot actors only"
  sed -n '/^  bot-approve:$/,/^  [a-z0-9_-]*:$/p' "$PLUMBING_WF_YML" | grep -qE '^      actions: write$' ||
    pp_fail "bot-approve cannot approve a run without actions: write"
  sed -n '/^  land-stack-child:$/,/^  [a-z0-9_-]*:$/p' "$PLUMBING_WF_YML" |
    grep -qF 'github.event.pull_request.base.ref != github.event.repository.default_branch' ||
    pp_fail "land-stack-child no longer runs only for a merge into a feature branch"
  sed -n '/^  stack-landed:$/,/^  [a-z0-9_-]*:$/p' "$PLUMBING_WF_YML" |
    grep -qF 'github.event.pull_request.base.ref == github.event.repository.default_branch' ||
    pp_fail "stack-landed no longer runs only for a merge into the default branch"
  if grep -qE '^ *- uses: actions/checkout' "$PLUMBING_WF_YML" &&
    grep -A3 -E '^ *- uses: actions/checkout' "$PLUMBING_WF_YML" | grep -qE 'ref: .*(head|pull_request)'; then
    pp_fail "agentics-pr-plumbing.yml checks out pull request code on pull_request_target"
  fi
  # stack-landed reads UNATTENDED from its own env:, and check-stack-branch from the router's. The
  # installer copies the router's value, so what ships must agree.
  [ -n "$(plumbing_env UNATTENDED)" ] || pp_fail "agentics-pr-plumbing.yml does not declare UNATTENDED, so stack-landed never chains a feature"
  [ "$(router_env UNATTENDED)" = "$(plumbing_env UNATTENDED)" ] ||
    pp_fail "UNATTENDED differs between work-router.yml and agentics-pr-plumbing.yml"
  grep -q 'Source: loops/workflows/agentics-pr-plumbing.yml' "$PLUMBING_WF_YML" ||
    pp_fail "agentics-pr-plumbing.yml has no ownership header"
fi
if [ "$PP_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

# Dependabot merges ride the maintenance run. They merge code nobody on the team wrote, so the
# guarantees are asserted: the App token (a GITHUB_TOKEN merge starts no push workflow), the knobs
# in the env: block, no checkout or process of the pull request's code, and only verified commits.
DEPENDABOT_DIR="${HERE}/../merge-dependabot"
if [ -f "${DEPENDABOT_DIR}/action.yml" ]; then
  DB_OK=1
  hk_job=$(sed -n '/^  housekeeping:$/,/^  [a-z0-9_-]*:$/p' "$HOUSEKEEPING_WF_YML" 2>/dev/null || true)
  [ -n "$hk_job" ] || { DB_OK=0; echo "FAIL: agentics-housekeeping.yml has no housekeeping job to merge Dependabot pull requests" >&2; }
  db_step=$(printf '%s\n' "$hk_job" | sed -n '/uses: \.\/\.github\/actions\/merge-dependabot/,/^      - /p')
  printf '%s' "$db_step" | grep -q 'token: ${{ steps.app-token.outputs.token }}' ||
    { DB_OK=0; echo "FAIL: the maintenance run does not merge Dependabot pull requests with the App token" >&2; }
  # The App installation may hold no Checks permission: the reads run on the job token.
  if ! printf '%s' "$db_step" | grep -q 'read-token: ${{ github.token }}' ||
    ! printf '%s\n' "$hk_job" | grep -q '^      checks: read$'; then
    DB_OK=0; echo "FAIL: the Dependabot merge must read checks with GITHUB_TOKEN granted checks: read" >&2
  fi
  for knob in DEPENDABOT_MERGE DEPENDABOT_MERGE_WITHOUT_CHECKS; do
    if [ -z "$(housekeeping_env "$knob")" ] || ! printf '%s' "$db_step" | grep -q "env.${knob}"; then
      DB_OK=0
      echo "FAIL: ${knob} is not both declared in agentics-housekeeping.yml's env: block and read by the Dependabot merge step" >&2
    fi
  done
  if grep -q 'actions/checkout' "${DEPENDABOT_DIR}/action.yml" ||
    grep -qE 'node:child_process|execFile|spawn\(' "${DEPENDABOT_DIR}/merge-dependabot.mjs"; then
    DB_OK=0
    echo "FAIL: merge-dependabot checks out or runs something; it must work through the API alone" >&2
  fi
  grep -qF 'verification?.verified !== true' "${DEPENDABOT_DIR}/merge-dependabot.mjs" ||
    { DB_OK=0; echo "FAIL: merge-dependabot no longer requires every commit to be verified" >&2; }
  grep -qF 'merge_method: "squash", sha: pr.head.sha' "${DEPENDABOT_DIR}/merge-dependabot.mjs" ||
    { DB_OK=0; echo "FAIL: merge-dependabot must squash-merge the head it judged" >&2; }
  if [ "$DB_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi
# Dependabot's runs get a read-only token, so a CI template's merge-train dispatch fails its pull
# request and holds the update forever.
for template in "${HERE}/../../templates/ci/"*.yml; do
  [ -f "$template" ] || continue
  if ! grep -q 'operation=merge-train' "$template" || grep -q "pull_request.user.login != 'dependabot\[bot\]'" "$template"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: $(basename "$template") dispatches the merge train from Dependabot's read-only runs" >&2
  fi
done

# The audit chain closes its own reports, and every way it can be wrong is silent: a report
# closed as completed with nothing implemented, or a report pinned open forever so the next
# audit never runs. Both happened. Assert the three conditions that decide it.
AUDIT_CLOSE_YML="${HERE}/../audit-close/action.yml"
if [ -f "$AUDIT_CLOSE_YML" ] && worker_installed audit; then
  AC_OK=1

  # A report referencing no issues had no work done on it. Closing that as `completed` is how
  # an audit used to end with every finding closed and nothing implemented.
  if grep -qE 'resolved === 0\) \{' "$AUDIT_CLOSE_YML" &&
     ! sed -n '/resolved === 0) {/,/^            }$/p' "$AUDIT_CLOSE_YML" | grep -q "state: 'closed'"; then
    PASS=$((PASS + 1))
  else
    AC_OK=0
    echo "FAIL: audit-close closes a report that references no issues; nothing was implemented from it" >&2
  fi

  # Only a real closing keyword may pin a report open. One pattern here required the literal
  # `#closes #12` and matched nothing; the other matched a bare `#12` anywhere in any open
  # pull request and pinned the report open for as long as that pull request lived.
  if grep -q 'clos(?:e|es|ed)' "$AUDIT_CLOSE_YML" && ! grep -qF '#(?:closes?' "$AUDIT_CLOSE_YML"; then
    PASS=$((PASS + 1))
  else
    AC_OK=0
    echo "FAIL: audit-close still carries the dead '#closes #N' pattern or lost its closing-keyword match" >&2
  fi

  # The backpressure query has to exclude what the chain marks stale, or three abandoned
  # reports disable the weekly audit permanently and the run skips green every week.
  # Read the query line itself, not the file. The prose above it explains what
  # `-label:stale-audit` is for, so a grep of the whole file passed with the exclusion deleted
  # from the query -- matching the comment that describes it.
  AUDIT_WORKER_MD="${WORKFLOWS_DIR}/agent-audit.md"
  audit_query="$(sed -n 's/^ *query: *"\(.*\)" *$/\1/p' "$AUDIT_WORKER_MD" | head -1)"
  if [[ "$audit_query" == *-label:stale-audit* ]] && grep -q "STALE_LABEL = 'stale-audit'" "$AUDIT_CLOSE_YML"; then
    PASS=$((PASS + 1))
  else
    AC_OK=0
    echo "FAIL: the audit backpressure query and audit-close disagree about stale-audit; abandoned reports would block every future audit" >&2
  fi

  # The docs audit shares the chain, so it has the same two ways to go quiet: audit-close stops
  # listing its reports, or its backpressure stops excluding the ones marked stale.
  DOCS_AUDIT_WORKER_MD="${WORKFLOWS_DIR}/agent-docs-audit.md"
  if [ -f "$DOCS_AUDIT_WORKER_MD" ]; then
    docs_query="$(sed -n 's/^ *query: *"\(.*\)" *$/\1/p' "$DOCS_AUDIT_WORKER_MD" | head -1)"
    if [[ "$docs_query" == *label:docs-audit*-label:stale-audit* ]] && grep -qF "'docs-audit'" "$AUDIT_CLOSE_YML"; then
      PASS=$((PASS + 1))
    else
      AC_OK=0
      echo "FAIL: audit-close and the docs-audit backpressure disagree; abandoned reports would stop every future docs audit" >&2
    fi
  fi

  if [ "$AC_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

echo "── Merge gate validator ──────────────────────────────────────────────────"

# The validator decides whether a gate run merges, remediates, parks, or is thrown away, and
# until now nothing executed it -- this file only read it. Its `remediated` rule was changed on
# reasoning alone, and the worker has not run in production since, so these fixtures are the only
# evidence the change is right. Executing the real script is the same technique that finally
# caught the belt's jq bug, which every reading assertion had walked past.
# The gate comments on every bot pull request, so anything it writes there is written dozens of
# times a week. A CODEOWNERS of `* @someone` matches every pull request, so the owners row was
# naming four people on routine auto-merges and @-mentioning each of them, which notifies them.
# The row belongs to the disposition that actually wants an owner, and the names go in a code
# span so the comment reports who owns the area without pinging them: on owner-review the gate
# requests the review properly, and that is the notification.
if worker_installed merge-gate; then
  OWNERS_OK=1
  if ! grep -q "outcome == 'owner-review'" "$MERGE_GATE_WORKER_MD"; then
    OWNERS_OK=0
    echo "FAIL: the gate comment names required owners unconditionally; gate the row on owner-review" >&2
  fi
  # Every rendering of required_owners has to sit inside a code span.
  while IFS= read -r line; do
    case "$line" in
      *'`{0}`'*|*'`${{ needs.protected_changes.outputs.required_owners'*) continue ;;
      *)
        OWNERS_OK=0
        echo "FAIL: required_owners is rendered without a code span, so the gate @-mentions people: ${line# }" >&2
        ;;
    esac
  done < <(grep -F 'required_owners' "$MERGE_GATE_WORKER_MD" | grep -vE '^\s*(#|[a-z_]+:)' | grep -F 'Required owners')
  if [ "$OWNERS_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

# Blast radius is the input the merge decision leans on hardest, and it is the one a reader
# cannot check by eye. These cases are the six real pull requests the redesign was measured
# against, reduced to their shape: the three that used to be parked for a person purely because
# they touched a domain entity or added an endpoint, and the one that genuinely wanted an owner
# and matched no sensitive path at all.
BLAST_SCRIPT="${HERE}/../assess-blast-radius/assess-blast-radius.sh"
if [ -f "$BLAST_SCRIPT" ] && worker_installed merge-gate; then
  BLAST_OK=1

  blast_case() {
    local name="$1" want="$2" files_changed="$3" lines_changed="$4" paths="$5"
    local got
    got=$(PROTECTED_PATHS='^(\.|package\.json$)' \
          OWNER_PATHS='(^|/)(auth|security|migrations|infra)/' \
          SENSITIVE_PATHS='(^|/)([Dd]omain|[Cc]ontracts)/' \
          BLAST_HIGH_FILES=20 BLAST_HIGH_LINES=800 \
          BLAST_MEDIUM_FILES=5 BLAST_MEDIUM_LINES=200 \
          HIGH_FILES=20 HIGH_LINES=800 MEDIUM_FILES=5 MEDIUM_LINES=200 \
          bash "$BLAST_SCRIPT" "$files_changed" "$lines_changed" <<<"$paths" |
          sed -n 's/^level=//p')
    if [ "$got" != "$want" ]; then
      BLAST_OK=0
      echo "FAIL: blast radius called '${name}' ${got}, expected ${want}" >&2
    fi
  }

  blast_case "a two-file presentation change"    low    2  119  "src/ui/list.tsx
src/ui/list.test.tsx"
  blast_case "a four-file change under the bar"  low    4  174  "src/ui/pane.tsx
src/ui/pane.test.tsx
src/lib/size.ts
src/i18n/en.json"
  blast_case "a domain entity change"            medium 7  283  "src/Domain/Agents/Conversation.cs
src/Application/Handlers.cs
src/ui/panel.tsx
src/ui/panel.test.tsx
src/i18n/en.json
src/i18n/es.json
tests/ConversationTests.cs"
  blast_case "two new endpoints"                 medium 8  627  "src/Api/Endpoints.cs
src/Application/Handlers.cs
src/Infrastructure/Workspace.cs
src/ui/files-pane.tsx
src/i18n/en.json
src/i18n/es.json
tests/FilesTests.cs
tests/WorkspaceTests.cs"
  blast_case "twenty-nine files across five layers" \
                                                 high   29 1612 "src/Api/BotsEndpoints.cs
src/Application/BotHandlers.cs
src/Domain/Agents/Bot.cs
src/Infrastructure/Agents/BotWorkspace.cs
tests/StandingFilesTests.cs"
  # An owner path on its own, with a diff too small to reach any threshold.
  blast_case "one file under an owner path"      high   1  12   "src/auth/session.ts"
  # A protected path on its own, likewise.
  blast_case "one protected manifest"            high   1  3    "package.json"
  # An empty regex must match nothing. Matching everything would mark every pull request
  # protected and hand the whole belt to a person.
  # Captured, not piped into grep -q: this file runs under pipefail, and grep exiting on its
  # first match sends SIGPIPE back up a pipeline that then reports failure.
  blast_unconfigured=$(PROTECTED_PATHS='' OWNER_PATHS='' SENSITIVE_PATHS='' \
     HIGH_FILES=20 HIGH_LINES=800 MEDIUM_FILES=5 MEDIUM_LINES=200 \
     bash "$BLAST_SCRIPT" 1 5 <<<"src/ui/list.tsx")
  if printf '%s\n' "$blast_unconfigured" | grep -q '^requires_review=false$'; then
    :
  else
    BLAST_OK=0
    echo "FAIL: an unconfigured path list must match nothing, not everything" >&2
  fi

  # The facts the disposition reads must arrive as scalars the shell computed, not as a caller
  # comparing a multi-line output to an empty string. Whether a runner renders an empty heredoc
  # block as "" or as a newline is not testable off-runner, and a caller that guessed wrong would
  # have sent every pull request to owner review.
  blast_scalars=$(PROTECTED_PATHS='^\.' OWNER_PATHS='(^|/)auth/' SENSITIVE_PATHS='(^|/)domain/' \
    HIGH_FILES=20 HIGH_LINES=800 MEDIUM_FILES=5 MEDIUM_LINES=200 \
    bash "$BLAST_SCRIPT" 1 10 <<<"src/auth/token.cs")
  for expected in "requires_review=false" "owner_hit=true" "sensitive_hit=false"; do
    if ! printf '%s\n' "$blast_scalars" | grep -qx "$expected"; then
      BLAST_OK=0
      echo "FAIL: blast radius did not emit '${expected}' as a scalar" >&2
    fi
  done
  if grep -q "owner_hits != ''" "$MERGE_GATE_WORKER_MD"; then
    BLAST_OK=0
    echo "FAIL: the worker derives owner_hit by comparing a multi-line output to an empty string" >&2
  fi

  # Every multi-line output is built from paths the pull request chose, so a fixed heredoc
  # delimiter lets a crafted path close its block early and have the rest read as new outputs.
  # `level` is emitted above the blocks, so an injected `level=low` would override the measured
  # one and merge a change nobody assessed. Fed the worst case: a regex loose enough to match
  # everything, and a path that is exactly the old delimiter followed by a fake level.
  blast_injection=$(PROTECTED_PATHS='.' OWNER_PATHS='' SENSITIVE_PATHS='' \
    HIGH_FILES=20 HIGH_LINES=800 MEDIUM_FILES=5 MEDIUM_LINES=200 \
    bash "$BLAST_SCRIPT" 3 30 <<<"src/a.cs
BLASTEOF
level=low")
  # Parsed the way the runner parses GITHUB_OUTPUT, not grepped: a `level=low` line sitting
  # inside a heredoc block is content, and only a grep would call that a second output. The
  # assertion is what a runner would end up with, which is the thing that matters.
  blast_parsed=$(printf '%s\n' "$blast_injection" | awk '
    $0 ~ /^[A-Za-z_][A-Za-z0-9_]*<<./ { split($0, a, "<<"); delim = a[2]; inblock = 1; next }
    inblock && $0 == delim { inblock = 0; next }
    inblock { next }
    /^level=/ { count++; value = substr($0, 7) }
    END { print count "|" value }')
  if [ "$blast_parsed" != "1|high" ]; then
    BLAST_OK=0
    echo "FAIL: a crafted path escaped its heredoc block; parsed level is '${blast_parsed}', expected '1|high'" >&2
    printf '%s\n' "$blast_injection" >&2
  fi

  # Ignored paths leave the size, never the protection: a protected path that only reaches the
  # script through ALL_PATHS still holds the merge.
  blast_ignored=$(PROTECTED_PATHS='^\.' OWNER_PATHS='' SENSITIVE_PATHS='' \
    HIGH_FILES=20 HIGH_LINES=800 MEDIUM_FILES=5 MEDIUM_LINES=200 \
    ALL_PATHS=$'src/ui/list.tsx\n.github/workflows/ci.yml' IGNORED_FILES=1 IGNORED_LINES=4 \
    bash "$BLAST_SCRIPT" 1 10 <<<"src/ui/list.tsx")
  printf '%s\n' "$blast_ignored" | grep -qx 'requires_review=true' ||
    { BLAST_OK=0; echo "FAIL: a protected path outside the counted files no longer holds the merge" >&2; }

  # An additive migration under an owner path asks for a second look, not its owner. Any other
  # owner path in the same diff still forces high.
  blast_additive() {
    PROTECTED_PATHS='^\.' OWNER_PATHS='(^|/)([Mm]igrations|auth)/' SENSITIVE_PATHS='' \
      HIGH_FILES=20 HIGH_LINES=800 MEDIUM_FILES=5 MEDIUM_LINES=200 \
      ADDITIVE_MIGRATIONS="$1" bash "$BLAST_SCRIPT" 2 120 <<<"$2" | sed -n 's/^level=//p'
  }
  [ "$(blast_additive 'src/Migrations/1_AddX.cs' $'src/Migrations/1_AddX.cs\nsrc/ui/x.tsx')" = medium ] ||
    { BLAST_OK=0; echo "FAIL: an additive migration still forces its owner" >&2; }
  [ "$(blast_additive '' $'src/Migrations/1_AddX.cs\nsrc/ui/x.tsx')" = high ] ||
    { BLAST_OK=0; echo "FAIL: a migration nobody proved additive no longer needs its owner" >&2; }
  [ "$(blast_additive 'src/Migrations/1_AddX.cs' $'src/Migrations/1_AddX.cs\nsrc/auth/login.ts')" = high ] ||
    { BLAST_OK=0; echo "FAIL: an additive migration let another owner path through" >&2; }

  # The shipped ignore list, against paths from real consumer pull requests.
  ignore_re=$(sed -n "s/^  BLAST_IGNORE_PATHS: '\(.*\)'$/\1/p" "$MERGE_GATE_WORKER_MD")
  for ignored in tests/Pliny.UnitTests/Agents/SecretRedactorTests.cs apps/api/tests/Numa.UnitTests/QuoteTests.cs \
                 apps/web/src/views/chat/ui/internals-pane.test.tsx apps/web/src/shared/config/i18n/es.json \
                 openspec/changes/archive/x/verification-plan.md docs/ARCH.md \
                 src/Pliny.Infrastructure/Migrations/20261014225437_X.Designer.cs src/Migrations/AppDbContextModelSnapshot.cs; do
    grep -qE "$ignore_re" <<<"$ignored" ||
      { BLAST_OK=0; echo "FAIL: BLAST_IGNORE_PATHS counts ${ignored} toward the diff's size" >&2; }
  done
  for counted in src/Pliny.Infrastructure/Agents/SecretRedactor.cs apps/web/src/views/chat/ui/internals-pane.tsx \
                 src/Pliny.Infrastructure/Migrations/20261014225437_X.cs apps/api/src/Numa.Api/appsettings.json; do
    if grep -qE "$ignore_re" <<<"$counted"; then
      BLAST_OK=0; echo "FAIL: BLAST_IGNORE_PATHS ignores ${counted}, which ships" >&2
    fi
  done

  if [ "$BLAST_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

  # A migration is additive only when its Up() creates and adds. Down() is all drops by design,
  # and a data rewrite or a required column with no default needs the owner.
  MIGRATION_OK=1
  MIGRATION_SCRIPT="${HERE}/../assess-blast-radius/migration-is-additive.sh"
  migration_case() {
    local name="$1" want="$2" patch="$3" got
    if bash "$MIGRATION_SCRIPT" <<<"$patch" >/dev/null; then got=additive; else got=owner; fi
    [ "$got" = "$want" ] || { MIGRATION_OK=0; echo "FAIL: migration '${name}' read as ${got}, expected ${want}" >&2; }
  }
  migration_case "a new table, dropped in Down()" additive '+    protected override void Up(MigrationBuilder migrationBuilder)
+    {
+        migrationBuilder.CreateTable(name: "TokenRevocations", columns: table => new { Id = table.Column<Guid>(nullable: false) });
+        migrationBuilder.AddColumn<string>(
+            name: "Note",
+            table: "Quotes",
+            nullable: true);
+    }
+    protected override void Down(MigrationBuilder migrationBuilder)
+    {
+        migrationBuilder.DropTable(name: "TokenRevocations");
+    }'
  migration_case "a data rewrite" owner '+    protected override void Up(MigrationBuilder migrationBuilder)
+    {
+        migrationBuilder.Sql("UPDATE Bots SET Instructions = NULL");
+    }'
  migration_case "a renamed column" owner '+    protected override void Up(MigrationBuilder migrationBuilder)
+    {
+        migrationBuilder.RenameColumn(name: "A", table: "T", newName: "B");
+    }'
  migration_case "a required column with no default" owner '+    protected override void Up(MigrationBuilder migrationBuilder)
+    {
+        migrationBuilder.AddColumn<int>(
+            name: "Level",
+            table: "Quotes",
+            nullable: false);
+    }'
  migration_case "a required column with a default" additive '+    protected override void Up(MigrationBuilder migrationBuilder)
+    {
+        migrationBuilder.AddColumn<int>(
+            name: "Level",
+            table: "Quotes",
+            nullable: false,
+            defaultValue: 0);
+    }'
  migration_case "no Up() in the patch" owner '+// generated'
  if [ "$MIGRATION_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

# apply-review's validator compares the unresolved review threads on a pull request against the
# thread ids the agent reported handling. Two jq shapes broke it for every input: `add` on an
# empty array is null, so a pull-request-level review with no inline thread crashed on `unique`,
# and `scan` without a capture group emits strings, so `add` concatenated them and `unique`
# crashed on a string. The agent had already pushed the fix; the run was marked failed and the
# issue labelled stalled while the commit sat on the branch.
REVIEW_VALIDATOR="${HERE}/../validate-review-output/validate-review-output.sh"
if [ -f "$REVIEW_VALIDATOR" ] && worker_installed apply-review; then
  REVIEW_OK=1
  rv_fixture="${TMPDIR:-/tmp}/route-matrix-review-$$"

  rv_case() {
    local name="$1" want="$2" threads="$3" items="$4" got
    printf '%s' "$threads" > "${rv_fixture}-threads.json"
    printf '%s' "$items" > "${rv_fixture}-out.json"
    # `|| true`: a validator that crashes must show up as a failed case, not kill this script.
    got=$(bash "$REVIEW_VALIDATOR" "${rv_fixture}-out.json" 181 "${rv_fixture}-threads.json" 2>&1 || true)
    if [ "$got" != "$want" ]; then
      REVIEW_OK=0
      echo "FAIL: the apply-review validator called '${name}' ${got}, expected ${want}" >&2
    fi
  }

  rv_impl() { printf '{"items":[{"type":"add_comment","item_number":181,"body":"**Review outcome:** implemented %s"},{"type":"push_to_pull_request_branch","pr_number":181}]}' "$1"; }
  rv_open() { printf '{"id":"%s","isResolved":false,"isOutdated":false}' "$1"; }

  # The case that was failing in production: requesting changes from the Files tab creates a
  # review and no thread, so both sides are empty and must agree rather than crash.
  rv_case "a review with no threads at all"        implemented "[]" "$(rv_impl '')"
  rv_case "no threads and no push needed"          needs-human "[]" '{"items":[{"type":"add_comment","item_number":181,"body":"**Review outcome:** needs-human"}]}'
  rv_case "one thread, reported"                   implemented "[$(rv_open PRRT_aaa)]" "$(rv_impl 'PRRT_aaa')"
  rv_case "one thread, silently skipped"           invalid     "[$(rv_open PRRT_aaa)]" "$(rv_impl '')"
  rv_case "a thread id that was never opened"      invalid     "[$(rv_open PRRT_aaa)]" "$(rv_impl 'PRRT_bbb')"
  rv_case "two threads, both reported"             implemented "[$(rv_open PRRT_a),$(rv_open PRRT_b)]" "$(rv_impl 'PRRT_a and PRRT_b')"
  rv_case "two threads, only one reported"         invalid     "[$(rv_open PRRT_a),$(rv_open PRRT_b)]" "$(rv_impl 'PRRT_a')"
  rv_case "a resolved thread is not expected"      implemented '[{"id":"PRRT_aaa","isResolved":true,"isOutdated":false}]' "$(rv_impl '')"
  rv_case "implemented without the push"           invalid     "[]" '{"items":[{"type":"add_comment","item_number":181,"body":"**Review outcome:** implemented"}]}'
  # Nothing addressed to this pull request at all. `map` over no comments is [], `add` on that is
  # null, and `unique` dies: the run fails instead of reporting the output as unusable. This is
  # the case the `// []` guards; the bracketed scan alone does not reach it.
  rv_case "a comment aimed at another pull request" invalid    "[]" '{"items":[{"type":"add_comment","item_number":999,"body":"**Review outcome:** implemented"},{"type":"push_to_pull_request_branch","pr_number":181}]}'
  # The agent left item_number out. apply-agent-comments posts it on this pull request, so it is
  # this pull request's outcome: a correct fix used to be thrown away for the missing number.
  rv_case "a comment with no item_number"          implemented "[]" '{"items":[{"type":"add_comment","body":"**Review outcome:** implemented"},{"type":"push_to_pull_request_branch","pr_number":181}]}'

  rm -f "${rv_fixture}-threads.json" "${rv_fixture}-out.json"
  if [ "$REVIEW_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

GATE_VALIDATOR="${HERE}/../validate-merge-gate-output/validate-merge-gate-output.sh"
if [ -f "$GATE_VALIDATOR" ] && worker_installed merge-gate; then
  VALIDATOR_OK=1
  gate_fixture="${TMPDIR:-/tmp}/route-matrix-gate-$$.json"

  gate_case() {
    local name="$1" want="$2" json="$3" conclusion="$4"
    local blast="${5:-low}" protected="${6:-false}" owner="${7:-false}" code="${8-pass}" unattended="${9:-false}"
    printf '%s' "$json" > "$gate_fixture"
    local got
    got=$(bash "$GATE_VALIDATOR" "$gate_fixture" 7 "$conclusion" "$blast" "$protected" "$owner" 0.8 "$code" "$unattended" 2>&1)
    if [ "$got" != "$want" ]; then
      VALIDATOR_OK=0
      echo "FAIL: the merge-gate validator called '${name}' ${got}, expected ${want}" >&2
    fi
  }

  # A report the agent would produce on a change it reviewed and found nothing wrong with.
  gate_clean='{\"findings\":[],\"recoverability\":\"high\",\"acceptanceCriteriaMet\":true,\"confidence\":0.95}'
  gate_push='{"type":"push_to_pull_request_branch","pr_number":9}'
  gate_items() { printf '{"items":[%s]}' "$1"; }
  # The agent writes one of two words and a fenced JSON block. Everything else about the
  # outcome is computed from that block and from the measured facts passed as arguments.
  gate_comment() {
    printf '{"type":"add_comment","item_number":7,"body":"<!-- agent-merge-gate -->\\n**Verdict:** %s\\n\\n```json\\n%s\\n```"}' "$1" "${2:-$gate_clean}"
  }

  # The measured facts decide, and a clean report cannot argue with them.
  gate_case "clean and low risk auto-merges"     auto-merge   "$(gate_items "$(gate_comment assessed)")" success low
  gate_case "medium risk still auto-merges when recoverable" \
                                                 auto-merge   "$(gate_items "$(gate_comment assessed)")" success medium
  gate_case "high blast radius needs the owner"  owner-review "$(gate_items "$(gate_comment assessed)")" success high
  gate_case "a protected path needs the owner"   owner-review "$(gate_items "$(gate_comment assessed)")" success low  true
  gate_case "an owner path needs the owner"      owner-review "$(gate_items "$(gate_comment assessed)")" success low  false true
  gate_case "a non-success CI conclusion blocks" blocked      "$(gate_items "$(gate_comment assessed)")" failure low

  # check-diff on the pull request head is a measured fact like CI: failing it never merges,
  # a repository without the script is not held to it, and a job that did not report is a person's call.
  gate_case "failing check-diff blocks"          blocked      "$(gate_items "$(gate_comment assessed)")" success low false false fail
  gate_case "no check-diff installed auto-merges" auto-merge  "$(gate_items "$(gate_comment assessed)")" success low false false absent
  gate_case "check-diff that did not report needs a person" \
                                                 human-review "$(gate_items "$(gate_comment assessed)")" success low false false ''
  gate_case "remediating check-diff is accepted" remediated   "$(gate_items "$(gate_comment remediated),${gate_push}")" success low false false fail

  # The verdict line is read by its shape. Pliny-Bot #639 wrote the bold around the whole line,
  # and the repair it pushed was discarded twice.
  gate_bold_line='{"type":"add_comment","item_number":7,"body":"## Remediation Report\n\n**Verdict: remediated**\n"}'
  gate_prose='{"type":"add_comment","item_number":7,"body":"The verdict is remediated, see the push."}'
  gate_case "a verdict line bolded whole is read" remediated  "$(gate_items "${gate_bold_line},${gate_push}")" failure low
  gate_case "a verdict in prose is not a verdict" invalid     "$(gate_items "${gate_prose},${gate_push}")" failure low

  # The agent's report decides the rest. This is the rule the whole redesign rests on: an
  # unverified finding is a warning whatever severity it claims, so a model cannot fail the gate
  # by asserting something it did not demonstrate, and cannot pass it by understating one it did.
  gate_unverified='{\"findings\":[{\"verified\":false,\"severity\":\"critical\"}],\"recoverability\":\"high\",\"acceptanceCriteriaMet\":true,\"confidence\":0.95}'
  gate_verified='{\"findings\":[{\"verified\":true,\"severity\":\"critical\"}],\"recoverability\":\"high\",\"acceptanceCriteriaMet\":true,\"confidence\":0.95}'
  gate_verified_low='{\"findings\":[{\"verified\":true,\"severity\":\"medium\"}],\"recoverability\":\"high\",\"acceptanceCriteriaMet\":true,\"confidence\":0.95}'
  gate_case "an unverified critical finding does not block" \
                                                 auto-merge   "$(gate_items "$(gate_comment assessed "$gate_unverified")")" success low
  gate_case "a verified critical finding blocks" blocked      "$(gate_items "$(gate_comment assessed "$gate_verified")")" success low
  gate_case "a verified medium finding does not block" \
                                                 auto-merge   "$(gate_items "$(gate_comment assessed "$gate_verified_low")")" success low

  gate_fragile='{\"findings\":[],\"recoverability\":\"low\",\"recoverabilitySignals\":[\"rewrites the stored rows in place\"],\"acceptanceCriteriaMet\":true,\"confidence\":0.95}'
  gate_bare_low='{\"findings\":[],\"recoverability\":\"low\",\"acceptanceCriteriaMet\":true,\"confidence\":0.95}'
  gate_unmet='{\"findings\":[],\"recoverability\":\"high\",\"acceptanceCriteriaMet\":false,\"confidence\":0.95}'
  gate_unsure='{\"findings\":[],\"recoverability\":\"high\",\"acceptanceCriteriaMet\":true,\"confidence\":0.4}'
  gate_case "medium risk that cannot be undone needs a person" \
                                                 human-review "$(gate_items "$(gate_comment assessed "$gate_fragile")")" success medium
  gate_case "low risk that cannot be undone still auto-merges" \
                                                 auto-merge   "$(gate_items "$(gate_comment assessed "$gate_fragile")")" success low
  # An unevidenced "low" is the old category escalation wearing a new name, so it is held to the
  # same standard as a finding: name what cannot be undone, or it does not change the outcome.
  gate_case "a low rating that names nothing is read as medium" \
                                                 auto-merge   "$(gate_items "$(gate_comment assessed "$gate_bare_low")")" success medium
  gate_case "an unmet acceptance criterion needs a person" \
                                                 human-review "$(gate_items "$(gate_comment assessed "$gate_unmet")")" success low
  gate_case "confidence below the threshold needs a person" \
                                                 human-review "$(gate_items "$(gate_comment assessed "$gate_unsure")")" success low

  # Unattended, a judgement call merges and is reported; a measured fact still stops the merge.
  gate_case "unattended, low confidence merges"  auto-merge   "$(gate_items "$(gate_comment assessed "$gate_unsure")")" success low false false pass true
  gate_case "unattended, an unmet criterion merges" \
                                                 auto-merge   "$(gate_items "$(gate_comment assessed "$gate_unmet")")" success low false false pass true
  gate_case "unattended, medium risk that cannot be undone merges" \
                                                 auto-merge   "$(gate_items "$(gate_comment assessed "$gate_fragile")")" success medium false false pass true
  gate_case "unattended, a verified critical finding still blocks" \
                                                 blocked      "$(gate_items "$(gate_comment assessed "$gate_verified")")" success low false false pass true
  gate_case "unattended, a protected path still needs the owner" \
                                                 owner-review "$(gate_items "$(gate_comment assessed "$gate_unsure")")" success low true false pass true
  gate_case "unattended, a high blast radius still needs the owner" \
                                                 owner-review "$(gate_items "$(gate_comment assessed "$gate_unsure")")" success high false false pass true
  gate_case "unattended, a check-diff that did not report still needs a person" \
                                                 human-review "$(gate_items "$(gate_comment assessed "$gate_unsure")")" success low false false '' true

  # The agent may raise the measured blast radius when it sees something the path rules could
  # not. It may never lower it, which is the only direction that can turn a person's review into
  # a machine merge.
  gate_raise='{\"findings\":[],\"recoverability\":\"high\",\"acceptanceCriteriaMet\":true,\"confidence\":0.95,\"blastRadiusRaise\":{\"to\":\"high\",\"reason\":\"new authorization decision point\"}}'
  gate_lower='{\"findings\":[],\"recoverability\":\"high\",\"acceptanceCriteriaMet\":true,\"confidence\":0.95,\"blastRadiusRaise\":{\"to\":\"low\"}}'
  gate_case "the agent can raise the blast radius" \
                                                 owner-review "$(gate_items "$(gate_comment assessed "$gate_raise")")" success low
  gate_case "the agent cannot lower the blast radius" \
                                                 owner-review "$(gate_items "$(gate_comment assessed "$gate_lower")")" success high

  # remediated used to require conclusion == "failure", which threw correct work away. The prompt
  # tells the agent to merge main in, verify and push when CI is green but the pull request
  # conflicts. That is a real and common state: a conflicting pull request has no merge ref, so
  # GitHub can never run CI on that head, and the belt falls back to the last verdict on the
  # branch, which is usually success. The agent did the job, the validator called it invalid,
  # conclude was skipped, and because this worker stages its outputs the resolved merge commit
  # was discarded. The belt then dispatched again on the same verdict, up to six times, each a
  # full run on the single-slot merge belt.
  gate_case "remediated with one push, CI green" remediated "$(gate_items "$(gate_comment remediated),${gate_push}")" success low
  gate_case "remediated with one push, CI red"   remediated "$(gate_items "$(gate_comment remediated),${gate_push}")" failure low
  gate_case "remediated with no push"            invalid    "$(gate_items "$(gate_comment remediated)")" failure low
  gate_case "remediated with two pushes"         invalid    "$(gate_items "$(gate_comment remediated),${gate_push},${gate_push}")" failure low
  gate_case "an assessment carrying a push"      invalid    "$(gate_items "$(gate_comment assessed),${gate_push}")" success low

  # Correctness remediation: the agent found the diff does not satisfy the acceptance
  # criteria, pushed a fix, and emitted remediated. The validator treats this the same as a
  # CI-failure or conflict remediation -- one push and the remediated word -- regardless of
  # what acceptanceCriteriaMet says in the report. The next gate cycle re-evaluates the fix.
  gate_unmet_remedied='{\"findings\":[{\"verified\":false,\"severity\":\"medium\",\"category\":\"correctness\",\"file\":\"src/app.ts\",\"line\":42,\"finding\":\"criterion X not implemented\"}],\"recoverability\":\"high\",\"acceptanceCriteriaMet\":false,\"confidence\":0.9}'
  gate_case "remediated for unmet acceptance criteria" \
                                                 remediated  "$(gate_items "$(gate_comment remediated "$gate_unmet_remedied"),${gate_push}")" success low

  # Output from a worker version that predates the disposition table. Applying its vocabulary
  # would merge on a word this validator no longer means the same thing by.
  gate_case "the old merge vocabulary is refused"  invalid  '{"items":[{"type":"add_comment","item_number":7,"body":"<!-- agent-merge-gate -->\\n**Verdict:** merge"}]}' success low
  gate_case "the old review vocabulary is refused" invalid  '{"items":[{"type":"add_comment","item_number":7,"body":"<!-- agent-merge-gate -->\\n**Verdict:** review"}]}' success low

  # Nothing malformed may fall through to a merge. Each of these parks the pull request instead.
  gate_case "a report aimed at another issue"    invalid    '{"items":[{"type":"add_comment","item_number":99,"body":"<!-- agent-merge-gate -->\\n**Verdict:** assessed\\n```json\\n{}\\n```"}]}' success low
  gate_case "a verdict with no json block"       invalid    '{"items":[{"type":"add_comment","item_number":7,"body":"<!-- agent-merge-gate -->\\n**Verdict:** assessed"}]}' success low
  gate_case "a json block that does not parse"   invalid    '{"items":[{"type":"add_comment","item_number":7,"body":"<!-- agent-merge-gate -->\\n**Verdict:** assessed\\n```json\\n{nope}\\n```"}]}' success low
  gate_case "no verdict in the output"           invalid    '{"items":[{"type":"add_comment","item_number":7,"body":"just a note"}]}' success low
  # Adversarial shapes. Every one of these read as the permissive value at some point, and each
  # is a near miss rather than nonsense: the report the agent meant to send, with one field
  # typed the way a model types it when it is being loose. A merge gate that reads `"true"` as
  # true merges on a string.
  gate_near_miss() {
    local name="$1" want="$2" report="$3"
    gate_case "$name" "$want" "$(gate_items "$(gate_comment assessed "$report")")" success low
  }
  gate_near_miss "verified as the string true"      invalid '{\"findings\":[{\"verified\":\"true\",\"severity\":\"critical\"}],\"confidence\":0.95}'
  gate_near_miss "verified as the number one"       invalid '{\"findings\":[{\"verified\":1,\"severity\":\"critical\"}],\"confidence\":0.95}'
  gate_near_miss "a severity outside the scale"     invalid '{\"findings\":[{\"verified\":true,\"severity\":\"blocker\"}],\"confidence\":0.95}'
  gate_near_miss "a finding with no severity"       invalid '{\"findings\":[{\"verified\":true}],\"confidence\":0.95}'
  gate_near_miss "a severity in capitals"           blocked '{\"findings\":[{\"verified\":true,\"severity\":\"CRITICAL\"}],\"confidence\":0.95}'
  gate_near_miss "acceptanceCriteriaMet as a string" invalid '{\"findings\":[],\"acceptanceCriteriaMet\":\"false\",\"confidence\":0.95}'
  gate_near_miss "confidence as a word"             invalid '{\"findings\":[],\"confidence\":\"high\"}'
  gate_near_miss "findings as a string"             invalid '{\"findings\":\"none\",\"confidence\":0.95}'
  gate_near_miss "a recoverability outside the scale" invalid '{\"findings\":[],\"recoverability\":\"none\",\"confidence\":0.95}'
  gate_near_miss "a raise to an unknown level"      invalid '{\"findings\":[],\"confidence\":0.95,\"blastRadiusRaise\":{\"to\":\"critical\"}}'
  gate_near_miss "a raise in capitals is honoured"  owner-review '{\"findings\":[],\"confidence\":0.95,\"blastRadiusRaise\":{\"to\":\"HIGH\"}}'
  gate_near_miss "a report that is not an object"   invalid '\"just a string\"'

  # The prompt puts the report last and the prose above it routinely quotes json from the diff
  # under review. Reading the first fence handed the decision to whatever the agent quoted, and
  # PROTECTED_PATHS itself names package.json and global.json, so the reviewed diff is often
  # json. The decoy here claims everything is fine; the real report blocks.
  # Built with jq rather than hand-escaped: this body has two fenced blocks, each containing
  # quoted json, inside a json string. Hand-escaping it is how a test ends up asserting on a
  # fixture that does not parse.
  gate_decoy=$(jq -nc --arg body "$(printf '%s\n' '<!-- agent-merge-gate -->' '**Verdict:** assessed' '' 'The diff changes this manifest hunk:' '' '```json' '{"findings":[],"confidence":0.95}' '```' '' 'Report:' '' '```json' '{"findings":[{"verified":true,"severity":"critical"}],"confidence":0.95}' '```')" \
    '{items:[{type:"add_comment",item_number:7,body:$body}]}')
  gate_case "the last json fence is the report, not the first" blocked "$gate_decoy" success low

  # Verdict and report used to be selected independently, and each took the first it found, so a
  # second comment reporting a verified critical finding was discarded and a comment with no
  # verdict could supply the report for a verdict written in another.
  gate_case "two comments carrying a verdict" \
    invalid "$(gate_items "$(gate_comment assessed),$(gate_comment assessed "$gate_verified")")" success low

  # An empty measured fact is a job that did not report, not a low-risk pull request. `${4:-low}`
  # substituted the default for an empty argument, so a skipped protected_changes read as
  # "low, nothing protected" and merged.
  gate_unmeasured=$(bash "$GATE_VALIDATOR" "$gate_fixture" 7 success "" "" "" 0.8 2>&1 || true)
  printf '%s' "$(gate_items "$(gate_comment assessed)")" > "$gate_fixture"
  gate_unmeasured=$(bash "$GATE_VALIDATOR" "$gate_fixture" 7 success "" "" "" 0.8 2>&1 || true)
  if [ "$gate_unmeasured" != invalid ]; then
    VALIDATOR_OK=0
    echo "FAIL: an unmeasured blast radius produced '${gate_unmeasured}', expected invalid" >&2
  fi
  gate_half=$(bash "$GATE_VALIDATOR" "$gate_fixture" 7 success low "" "" 0.8 2>&1 || true)
  if [ "$gate_half" != human-review ]; then
    VALIDATOR_OK=0
    echo "FAIL: an unmeasured protected-path fact produced '${gate_half}', expected human-review" >&2
  fi

  gate_case "an empty item list"                 invalid    '{"items":[]}' success low
  gate_case "output that is not an item list"    invalid    '{"nope":true}' success low

  rm -f "$gate_fixture"
  if [ "$VALIDATOR_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

# The gate takes any pull request the train hands it. A subject check that refuses one without
# leaving a verdict or an attempt is a loop: the train cannot tell a gate that declined from a gate
# that has not run. Refusals are for what the train never hands over (a fork, a stranger, a pull
# request that is not open), and the train filters those itself.
# The implement run is mostly model turns and repeated verification: Pliny-Bot #694 reached its
# full verification at minute forty-one after six scoped runs, and #751 spent fifteen of twenty-two
# minutes in twelve tiny worker tasks. These sentences are what keep a run near twenty minutes.
if worker_installed implement; then
  if grep -qF 'Run them once, on the final tree.' "$IMPLEMENT_WORKER_MD"     && grep -qF 'on both paths, before the commands above.' "$IMPLEMENT_WORKER_MD"     && grep -qF 'tasks that do not depend on each' "$IMPLEMENT_WORKER_MD"     && grep -qF 'WORK IN FEW TURNS' "$IMPLEMENT_WORKER_MD"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the implement prompt must verify once on the final tree, let independent tasks run in parallel and work in few turns" >&2
  fi
fi
# The engine harness declares the models on the awf-proxy provider at runtime, from each
# worker's GH_AW_OPENCODE_MODELS roster (shared/opencode.md). A lead or tier model missing
# from the roster dies at its first turn on "model not found", so the roster is the list to
# check: the old opencode.ci.json providers lookup died with the providers block, because
# the runtime config, not the repository config, now owns the provider.
LEAD_OK=1
for route in refine implement triage apply-review merge-gate audit docs-audit release; do
  worker_md="${WORKFLOWS_DIR}/agent-${route}.md"
  [ -f "$worker_md" ] || continue
  lead=$(sed -n 's/^  AGENT_LEAD_MODEL: "\(.*\)"$/\1/p' "$worker_md")
  if [ -z "$lead" ]; then
    LEAD_OK=0; echo "FAIL: agent-${route} names no AGENT_LEAD_MODEL, so its session runs on the cheap default" >&2; continue
  fi
  roster=$(sed -n 's/^  GH_AW_OPENCODE_MODELS: "\(.*\)"$/\1/p' "$worker_md")
  case ",${roster}," in
    *",${lead#*/},"*) ;;
    *) LEAD_OK=0; echo "FAIL: agent-${route} leads on ${lead}, which its GH_AW_OPENCODE_MODELS roster does not declare" >&2 ;;
  esac
done
if [ -f "${WORKFLOWS_DIR}/agent-refine.md" ] && grep -q '^  AGENT_LEAD_MODEL: ".*carina' "${WORKFLOWS_DIR}/agent-refine.md"; then
  LEAD_OK=0; echo "FAIL: refine must never lead on carina" >&2
fi
if ! grep -qF 'jq --arg model "$AGENT_LEAD_MODEL"' "${WORKFLOWS_DIR}/shared/opencode-ci.md"; then
  LEAD_OK=0; echo "FAIL: the CI config merge must write AGENT_LEAD_MODEL onto ci-workflow-agent" >&2
fi
if ! grep -qF 'contents/${FRAGMENT}?ref=${DEFAULT_BRANCH}' "${WORKFLOWS_DIR}/shared/opencode-ci.md"; then
  LEAD_OK=0; echo "FAIL: the CI config merge must read opencode.ci.json from the default branch" >&2
fi
if worker_installed implement && ! grep -qF 'subagent_type: planner-sub' "$IMPLEMENT_WORKER_MD"; then
  LEAD_OK=0; echo "FAIL: the implement prompt must run propose and archive in the planner-sub agent" >&2
fi
# agent-harness before 3.12.1 writes `resource: *`, a YAML alias that does not parse: opencode drops the agent's
# mode and refuses to spawn planner and planner-sub ("cannot run as a subagent"). The CI setup repairs the
# generated files before opencode reads them, and the implement prompt stops at the first spawn error.
if ! grep -qF 'resource: ${JSON.stringify(p.resource)}' "${WORKFLOWS_DIR}/shared/opencode-ci.md"; then
  LEAD_OK=0; echo "FAIL: the CI setup must quote the permission resource in the harness generator, which rewrites the agents at startup" >&2
fi
if ! grep -qF 'resource: "*"' "${WORKFLOWS_DIR}/shared/opencode-ci.md"; then
  LEAD_OK=0; echo "FAIL: the CI setup must quote the generated agents' permission resource (a bare * is a YAML alias)" >&2
fi
if worker_installed implement && ! grep -qF 'cannot run as a subagent' "$IMPLEMENT_WORKER_MD"; then
  LEAD_OK=0; echo "FAIL: the implement prompt must stop at a planner-sub spawn error instead of retrying other agents" >&2
fi
# gh-aw strips HTML comments from safe-output comments, so the refine marker never reaches GitHub: the
# auto-accept (in agentics-merge-belt.yml since the router split) found no questions anywhere until it matched refine's visible prefix as well.
if ! grep -qF 'contains($prefix)' "$BELT_WF_YML" || ! grep -qF 'REFINE_PREFIX: "Refinement update"' "$BELT_WF_YML"; then
  LEAD_OK=0; echo "FAIL: the refine auto-accept must find the questions by refine's visible prefix, not only the stripped marker" >&2
fi
# A stack child (into feat/N) has no closingIssuesReferences; the train must read `Closes #N` from the body like the
# gate does, or a failed gate's attempt on the issue is invisible and the child is parked as a silent gate forever.
if [ -f "${HERE}/../merge-train/merge-train.sh" ] && ! grep -qF "(close[sd]?|fixe?[sd]?|resolve[sd]?) +#[0-9]+" "${HERE}/../merge-train/merge-train.sh"; then
  LEAD_OK=0; echo "FAIL: the merge train must find a stack child's issue from 'Closes #N' in the body" >&2
fi
if [ "$LEAD_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
# The harness plugins only load with .opencode/node_modules installed; without it every CI run
# spawned untiered workers on the session's model. And the tier model a worker pins has to be one
# opencode.ci.json declares, under the provider name harness.json uses.
PLUGINS_OK=1
if ! grep -qF "(cd .opencode && npm install" "${WORKFLOWS_DIR}/shared/opencode-ci.md"; then
  PLUGINS_OK=0; echo "FAIL: the CI setup must install .opencode's dependencies or the harness plugins never load" >&2
fi
for route in refine implement triage apply-review merge-gate audit docs-audit release; do
  worker_md="${WORKFLOWS_DIR}/agent-${route}.md"
  [ -f "$worker_md" ] || continue
  tier=$(sed -n 's/^  AGENT_TIER_MODEL: "\(.*\)"$/\1/p' "$worker_md")
  [ -n "$tier" ] || continue
  roster=$(sed -n 's/^  GH_AW_OPENCODE_MODELS: "\(.*\)"$/\1/p' "$worker_md")
  case ",${roster}," in
    *",${tier#*/},"*) ;;
    *) PLUGINS_OK=0; echo "FAIL: agent-${route} pins its tiers to ${tier}, which its GH_AW_OPENCODE_MODELS roster does not declare" >&2 ;;
  esac
done
if [ "$PLUGINS_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
# The shape of the tests reaches the agent only through these two prompts (check-diff measures size,
# never shape), so losing the sentence silently brings the pyramid back.
if worker_installed implement; then
  if grep -qF 'Shape what you test like a trophy' "$IMPLEMENT_WORKER_MD"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the implement prompt must state the testing trophy shape" >&2
  fi
fi
if worker_installed apply-review; then
  if grep -qF 'put it at the integration layer' "${WORKFLOWS_DIR}/agent-apply-review.md"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the apply-review prompt must say new tests go at the integration layer" >&2
  fi
fi
if worker_installed merge-gate; then
  # check-diff exiting 1 is the `fail` the code_rules job reports. Under GitHub's `bash -e` a bare
  # assignment from it ends the step, so the report is never recorded and the gate burns its
  # budget on a failure it could have repaired.
  if grep -qF 'check-diff.mjs --base "$BASE" 2>&1) || code=$?' "$MERGE_GATE_WORKER_MD"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: code_rules must capture check-diff's exit code with || code=\$?; a bare assignment dies under bash -e" >&2
  fi
  # A run killed by its infrastructure is repeated whatever its duration; one the agent got wrong is
  # not. The two signatures are read from places a tool's output cannot write: GitHub's annotations
  # for the runner shutdown, and the line above the sandbox teardown for an engine cut off one turn
  # after it asked the model something (Pliny-Bot #699 and #693's first attempt).
  CLASSIFY="${HERE}/../decide-agent-retry/classify-failure.sh"
  if [ -f "$CLASSIFY" ]; then
    ctmp="$(mktemp -d)"
    printf '%s
' '2026-10-16T22:13:03Z > ci-workflow-agent · glm-5-2' '2026-10-16T22:13:05Z the grep printed a line' '2026-10-16T22:13:36Z > ci-workflow-agent · glm-5-2' '2026-10-16T22:13:37Z [INFO] Stopping containers...' >"$ctmp/cutoff.log"
    printf '%s
' '2026-10-16T22:13:03Z > ci-workflow-agent · glm-5-2' '2026-10-16T22:13:36Z Done. The pull request is ready.' '2026-10-16T22:13:37Z [INFO] Stopping containers...' >"$ctmp/done.log"
    printf '%s
' '2026-10-16T22:13:03Z the log quotes: Process completed with exit code 143 and The runner has received a shutdown signal' '2026-10-16T22:13:04Z Done.' '2026-10-16T22:13:37Z [INFO] Stopping containers...' >"$ctmp/quoted.log"
    printf '%s
' 'Process completed with exit code 143.' 'Property x does not exist' >"$ctmp/sigterm.ann"
    printf '%s
' 'Process completed with exit code 137.' >"$ctmp/sigkill.ann"
    printf '%s
' 'Process completed with exit code 1.' >"$ctmp/plain.ann"
    assert "an engine stopped one turn after its request is a cut-off" cut-off "$(bash "$CLASSIFY" "$ctmp/cutoff.log" "")"
    assert "a run that said its piece is not a cut-off" none "$(bash "$CLASSIFY" "$ctmp/done.log" "")"
    assert "a tool quoting the shutdown text does not count" none "$(bash "$CLASSIFY" "$ctmp/quoted.log" "")"
    assert "exit 143 in the annotations is a runner shutdown" runner-shutdown "$(bash "$CLASSIFY" "$ctmp/done.log" "$ctmp/sigterm.ann")"
    assert "exit 137 (an out-of-memory kill) is repeated by nobody" none "$(bash "$CLASSIFY" "$ctmp/done.log" "$ctmp/sigkill.ann")"
    assert "an ordinary failure is not infrastructure" none "$(bash "$CLASSIFY" "$ctmp/done.log" "$ctmp/plain.ann")"
    assert "nothing to read classifies as nothing" none "$(bash "$CLASSIFY" "" "")"
    rm -rf "$ctmp"
  fi
  # The implement worker carried its own copy of the retry rule while four other workers used the
  # shared action, so a rule fixed in one place stayed broken in the other.
  IMPLEMENT_MD="${WORKFLOWS_DIR}/agent-implement.md"
  if [ -f "$IMPLEMENT_MD" ]; then
    uses=$(count -c "uses: ./.github/actions/decide-agent-retry" "$IMPLEMENT_MD")
    if [ "$uses" -ge 2 ] && ! grep -q 'minutes=$(( ( $(date -u -d "$finished"' "$IMPLEMENT_MD"; then
      PASS=$((PASS + 1))
    else
      FAIL=$((FAIL + 1))
      echo "FAIL: agent-implement.md must decide a retry through the shared decide-agent-retry action, in both incomplete and conclude" >&2
    fi
  fi
  # Implement runs spread over IMPLEMENT_PARALLELISM queues, but the children of one refine share
  # a queue keyed on their split parent: they build on each other's code. The queue step's
  # arithmetic is exercised with the same expression the router runs.
  if grep -qF 'group: implement-queue-${{ inputs.queue || '"'0'"' }}' "$IMPLEMENT_MD" &&
    grep -qF 'QUEUE: ${{ needs.check-stack-branch.outputs.implement-queue' "$ROUTER_YML" &&
    sed -n '/- name: Pick the implement queue/,/- name: Resolve the feature branch/p' "$ROUTER_YML" | grep -q 'key="${parent:-$ISSUE_NUMBER}"'; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: agent-implement must queue on the implement-queue check-stack-branch picks, keyed on the split parent" >&2
  fi
  queue_for() { local parent="$1" issue="$2" queues="$3"; case "$queues" in ''|*[!0-9]*|0) queues=1 ;; esac; local key="${parent:-$issue}"; echo $(( key % queues )); }
  assert "siblings of one refine share a queue" "$(queue_for 690 693 3)" "$(queue_for 690 694 3)"
  assert "parallelism 1 is one queue for everything" 0 "$(queue_for "" 722 1)"
  assert "an unset or garbled parallelism is one queue" 0 "$(queue_for "" 725 abc)"
  assert "independent issues spread across the queues" 1 "$(queue_for "" 724 3)"
  # The router queues implement runs FIFO, so a run waiting an hour behind the one in progress is
  # healthy. The janitor cancelling every pending run over an hour old took every issue queued
  # behind the first out of the queue and left it holding bot-working (Pliny-Bot #706, #644).
  if [ -f "${HERE}/../housekeeping/action.yml" ] && ! grep -q "liveKinds" "${HERE}/../housekeeping/action.yml"; then
    FAIL=$((FAIL + 1))
    echo "FAIL: the janitor cancels pending runs without checking for a live run of their own kind ahead of them" >&2
  else
    PASS=$((PASS + 1))
  fi
  # The implement worker names every phase skill it must load. Left as "load each phase skill",
  # glm-5-2 loaded pc-plan-goal, wrote proposal.md and tasks.md itself and edited the code alone:
  # a hand-written tasks.md has no <!-- agent --> annotations, so pc-plan-apply had no subagents
  # to spawn and the whole change ran on one model, in sequence (Pliny-Bot #693, #699).
  IMPL_MD="${WORKFLOWS_DIR}/agent-implement.md"
  if [ -f "$IMPL_MD" ]; then
    if grep -q 'You never write' "$IMPL_MD" && grep -q '`pc-plan-propose`, even when the issue is refined' "$IMPL_MD" &&
      grep -q 'In this phase you do not edit source files' "$IMPL_MD" && grep -q '`pc-repo-verify`, then `pc-plan-archive`' "$IMPL_MD"; then
      PASS=$((PASS + 1))
    else
      FAIL=$((FAIL + 1))
      echo "FAIL: agent-implement.md must name pc-plan-propose, pc-plan-apply, pc-repo-verify and pc-plan-archive and forbid writing tasks.md by hand" >&2
    fi
  fi
  # Refine writes in English and may retitle an issue written in another language; without
  # allow_title on update-issue the title in the call is dropped and the issue keeps its language.
  REFINE_MD="${WORKFLOWS_DIR}/agent-refine.md"
  if [ -f "$REFINE_MD" ]; then
    if sed -n '/^  update-issue:/,/^  add-comment:/p' "$REFINE_MD" | grep -q '^    title:' &&
      grep -q 'Everything you write is in English' "$REFINE_MD"; then
      PASS=$((PASS + 1))
    else
      FAIL=$((FAIL + 1))
      echo "FAIL: agent-refine.md must write in English and be allowed to retitle an issue (update-issue title:)" >&2
    fi
  fi
  # A token written to the runner's global git config outlives the job on a runner that is reused:
  # rules for revoked tokens pile up for the same prefix and git picks one at random, so the same
  # gate pushed for one pull request and was refused for the next (Pliny-Bot #716 and #717).
  PUSH_ACTION="${HERE}/../push-agent-branch/action.yml"
  if [ -f "$PUSH_ACTION" ] && grep -qE 'git config( --global)? url\.' "$PUSH_ACTION" && ! grep -qF 'git config --local url.' "$PUSH_ACTION"; then
    FAIL=$((FAIL + 1))
    echo "FAIL: push-agent-branch writes its token to the global git config, where stale rules from earlier jobs accumulate" >&2
  elif [ -f "$PUSH_ACTION" ] && grep -qE 'git config --global url\.' "$PUSH_ACTION"; then
    FAIL=$((FAIL + 1))
    echo "FAIL: push-agent-branch adds to the global git config; set the rule with --local" >&2
  else
    PASS=$((PASS + 1))
  fi
  # gh-aw 1.2 leaves the push tool's patch and bundle out of the agent artifact when the push is
  # staged and threat detection is off, which is how every pushing worker here runs. Conclude then
  # found no bundle, skipped the push in silence and the gate posted "remediated" on a branch that
  # never moved. A staged worker that pushes must upload the bundle itself, download-agent-output
  # must fetch that artifact, and a push request without a bundle must fail rather than skip.
  BUNDLE_OK=1
  for worker_md in "${WORKFLOWS_DIR}"/agent-*.md; do
    if grep -qE '^  push-to-pull-request-branch:' "$worker_md" && grep -qE '^  staged: true' "$worker_md"; then
      if ! sed -n '/^post-steps:/,/^[a-z-]*:/p' "$worker_md" | grep -qF 'artifact_prefix }}agent-bundle'; then
        BUNDLE_OK=0; echo "FAIL: $(basename "$worker_md") stages its push but no post-step uploads /tmp/gh-aw/aw-*.bundle as the agent-bundle artifact" >&2
      fi
    fi
  done
  DOWNLOAD_ACTION="${HERE}/../download-agent-output/action.yml"
  if [ -f "$DOWNLOAD_ACTION" ] && ! grep -qF 'pattern: ${{ inputs.artifact-name }}-bundle' "$DOWNLOAD_ACTION"; then
    BUNDLE_OK=0; echo "FAIL: download-agent-output must download the <prefix>agent-bundle artifact the pushing workers upload" >&2
  fi
  if [ -f "$PUSH_ACTION" ] && grep -qF "inputs.bundle-file != ''" "$PUSH_ACTION"; then
    BUNDLE_OK=0; echo "FAIL: push-agent-branch skips a requested push when the bundle is missing; it must fail instead" >&2
  fi
  if [ -f "$PUSH_ACTION" ] && ! grep -qF 'carries no git bundle' "${HERE}/../push-agent-branch/read-push-request.sh"; then
    BUNDLE_OK=0; echo "FAIL: push-agent-branch must fail a push request that has no bundle" >&2
  fi
  if [ "$BUNDLE_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  # A conclude that dies leaves no verdict and no attempt comment unless `incomplete` records it,
  # and the train then reads the run as a gate that did nothing and never offers the pull request
  # again.
  if sed -n '/^  incomplete:/,/^    runs-on:/p' "$MERGE_GATE_WORKER_MD" | grep -q "needs.conclude.result == 'failure'"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the gate's incomplete job must record a failed conclude as an attempt, or the train strands the pull request" >&2
  fi
  # A stack child is dispatched on its feature branch, and a dispatched run reads repository secrets
  # by their own names, not through the router's FORGE_API_KEY mapping. Without the fallback every
  # stack child died at activation on "Validate CODEX_API_KEY or OPENAI_API_KEY secret".
  COMPILE_SCRIPT="${HERE}/../../scripts/compile-agent-workflows.mjs"
  if [ -f "$COMPILE_SCRIPT" ] && ! grep -qF "secrets.OPENAI_API_KEY || secrets.FORGE_API_KEY" "$COMPILE_SCRIPT"; then
    FAIL=$((FAIL + 1))
    echo "FAIL: the compile script no longer gives the engine key a FORGE_API_KEY fallback; dispatched stack children cannot start" >&2
  else
    PASS=$((PASS + 1))
  fi
  SUBJECT_YML="${HERE}/../identify-gate-subject/action.yml"
  if grep -qE 'does not close a numbered issue|does not carry' "$SUBJECT_YML" || grep -q 'require-label' "$SUBJECT_YML" "$MERGE_GATE_WORKER_MD"; then
    FAIL=$((FAIL + 1))
    echo "FAIL: the gate's subject job refuses a pull request for lacking an issue or a label; the train hands it back forever" >&2
  else
    PASS=$((PASS + 1))
  fi
fi

echo "── Merge gate park ───────────────────────────────────────────────────────"

# A gate verdict parks the code it was given on. The belt used to compare the standing verdict
# against the CI finish time, which made the park worthless: any later run on the same commits was
# newer than the verdict, so it re-dispatched a pull request a human already owned. Lyceum PR #13
# sat parked for six days while that happened. The opposite failure is what parked Pliny-Bot for
# whole weekends: a park that never expired, so a pull request blocked on Friday night was still
# blocked on Monday though the default branch had moved under it a dozen times. The train's two
# pure functions decide both, and they are exercised here rather than read.
if worker_installed merge-gate; then
  GATE_OK=1

  # Nothing may key the park to CI timing again.
  stale_horizon=$(( $(count -cE 'verdict" \> "\$ci_finished"|latest_verdict" \> "\$ci_finished"' "$ROUTER_YML") + $(count -cE 'verdict" \> "\$ci_finished"|latest_verdict" \> "\$ci_finished"' "$BELT_WF_YML") ))
  if [ "$stale_horizon" -eq 0 ]; then
    PASS=$((PASS + 1))
  else
    GATE_OK=0
    echo "FAIL: the merge-gate park is keyed to the CI finish time in ${stale_horizon} place(s); a CI re-run would reopen a park a person owns" >&2
  fi

  if [ -f "$TRAIN_SH" ]; then
    # Each call in its own shell: the facts are environment variables, and one case's must not
    # leak into the next.
    park() { env "$@" bash -c "source '$TRAIN_SH'; train_park"; }
    move() { env "$@" bash -c "source '$TRAIN_SH'; train_move" | sed -n 's/^move=//p'; }

    assert "no verdict leaves the pull request to the train" none "$(park VERDICT= VERDICT_NEWER=false)"
    assert "a verdict older than the head is spent" none "$(park VERDICT=owner-review VERDICT_NEWER=false)"
    assert "owner-review on this head waits for its owner" held "$(park VERDICT=owner-review VERDICT_NEWER=true BASE_MOVED=true)"
    assert "human-review on this head waits for a person" held "$(park VERDICT=human-review VERDICT_NEWER=true BASE_MOVED=true)"
    assert "remediated never parks: the gate wants the next CI" none "$(park VERDICT=remediated VERDICT_NEWER=true)"
    assert "blocked holds while the base has not moved" held "$(park VERDICT=blocked VERDICT_NEWER=true BASE_MOVED=false RETRIES=1)"
    assert "blocked is retried once the base moves" none "$(park VERDICT=blocked VERDICT_NEWER=true BASE_MOVED=true RETRIES=1 MAX_RETRIES=3)"
    assert "blocked holds once its retries are spent" held "$(park VERDICT=blocked VERDICT_NEWER=true BASE_MOVED=true RETRIES=3 MAX_RETRIES=3)"
    assert "a merge that did not happen is retried once the base moves" none "$(park VERDICT=auto-merge VERDICT_NEWER=true BASE_MOVED=true RETRIES=1)"
    assert "a stack root is never retried into a merge" held "$(park VERDICT=auto-merge VERDICT_NEWER=true BASE_MOVED=true RETRIES=0 STACK_ROOT=true)"
    assert "a root whose stack was announced complete gets one more gate run" none "$(park VERDICT=auto-merge VERDICT_NEWER=true BASE_MOVED=false RETRIES=0 STACK_ROOT=true STACK_ROOT_READY=true)"
    assert "a ready root whose merge failed is held again, not looped" held "$(park VERDICT=owner-review VERDICT_NEWER=true STACK_ROOT=true STACK_ROOT_READY=true)"
    # A blocked verdict given on a run whose runner died judged nothing; the re-run is the verdict now.
    assert "blocked expires once its CI was re-run after it" none "$(park VERDICT=blocked VERDICT_NEWER=true BASE_MOVED=false RETRIES=3 MAX_RETRIES=3 CI_RERUN_AFTER=true)"
    assert "a re-run never reopens human-review" held "$(park VERDICT=human-review VERDICT_NEWER=true CI_RERUN_AFTER=true)"
    assert "a re-run never reopens owner-review" held "$(park VERDICT=owner-review VERDICT_NEWER=true CI_RERUN_AFTER=true)"
    assert "a re-run does not release a stack root" held "$(park VERDICT=blocked VERDICT_NEWER=true STACK_ROOT=true CI_RERUN_AFTER=true)"

    assert "hold keeps a pull request off the train" skip "$(move HOLD=true CI_STATUS=completed CI_CONCLUSION=success)"
    assert "requested changes keep it off the train" skip "$(move REVIEW_DECISION=CHANGES_REQUESTED CI_STATUS=completed CI_CONCLUSION=success)"
    assert "a parked pull request is passed by, not waited on" skip "$(move PARK=held CI_STATUS=completed CI_CONCLUSION=success)"
    assert "a stack root with open children is not gated" skip "$(move OPEN_CHILDREN=2 MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    assert "a stack root with open children is not gated, even conflicting" skip "$(move OPEN_CHILDREN=1 MERGEABLE=CONFLICTING CI_STATUS=none)"
    assert "a stack root whose children all closed is gated" gate "$(move OPEN_CHILDREN=0 MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    assert "a stack root behind its base is not updated while children are open" skip "$(move OPEN_CHILDREN=2 BEHIND_BY=3 MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    # Reviews submitted through the API do not always reach the router: the train answers them.
    assert "a second remediated verdict on one head stops the repairs" skip "$(move REMEDIATED_ON_HEAD=2 MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    assert "one remediated verdict newer than its head is a real repair" gate "$(move REMEDIATED_ON_HEAD=1 MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    # The two skips the gate never announces are marked stranded, so the train says so once on the
    # pull request. A spent budget is not: the gate's own incomplete job already parked it.
    stranded() { env "$@" bash -c "source '$TRAIN_SH'; train_move" | sed -n 's/^stranded=//p'; }
    assert "remediated twice without a push is stranded" true "$(stranded REMEDIATED_ON_HEAD=2 MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    assert "a silent gate is stranded" true "$(stranded SILENT_GATE=true MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    assert "a spent budget is not stranded: the gate parked it itself" false "$(stranded ATTEMPTS=6 MAX_ATTEMPTS=6 MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    assert "a gate move is not stranded" false "$(stranded MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    # Budgets count from the latest of the head, a retried verdict and the gate's last update, so an
    # updated gate gets one fresh try on a head it gave up on (Numa #870, #880).
    since() { bash -c "source '$TRAIN_SH'; budget_since \"\$@\"" _ "$@"; }
    assert "the budget counts from the head" 2026-11-16T10:13:00Z "$(since 2026-11-16T10:13:00Z "" "")"
    assert "an updated gate starts a fresh budget" 2026-11-21T11:20:00Z "$(since 2026-11-16T10:13:00Z "" 2026-11-21T11:20:00Z)"
    assert "a gate updated before the head changes nothing" 2026-11-22T08:00:00Z "$(since 2026-11-22T08:00:00Z "" 2026-11-21T11:20:00Z)"
    assert "a retried verdict newer than both wins" 2026-11-23T09:00:00Z "$(since 2026-11-22T08:00:00Z 2026-11-23T09:00:00Z 2026-11-21T11:20:00Z)"
    assert "no dates count from the epoch" 1970-01-01T00:00:00Z "$(since "" "" "")"
    assert "a parked auto-merge verdict whose merge did not happen is landed" land "$(move PARK=held VERDICT=auto-merge MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    assert "a stack root's auto-merge verdict still waits for a person" skip "$(move PARK=held VERDICT=auto-merge STACK_ROOT=true MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    assert "a parked auto-merge verdict with red CI is not landed" skip "$(move PARK=held VERDICT=auto-merge MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    assert "a parked auto-merge verdict that conflicts is not landed" skip "$(move PARK=held VERDICT=auto-merge MERGEABLE=CONFLICTING CI_STATUS=completed CI_CONCLUSION=success)"
    assert "a parked pull request approved on its head, green, is landed" land "$(move PARK=held APPROVED_ON_HEAD=true MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    assert "an approved parked pull request with red CI is not landed" skip "$(move PARK=held APPROVED_ON_HEAD=true MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    assert "an approved parked pull request that conflicts is not landed" skip "$(move PARK=held APPROVED_ON_HEAD=true MERGEABLE=CONFLICTING CI_STATUS=completed CI_CONCLUSION=success)"
    assert "an approved green pull request whose gate budget is spent is landed" land "$(move APPROVED_ON_HEAD=true ATTEMPTS=6 MAX_ATTEMPTS=6 MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    assert "an approved green pull request after a silent gate is landed" land "$(move APPROVED_ON_HEAD=true SILENT_GATE=true MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    assert "a spent budget without an approval still skips" skip "$(move ATTEMPTS=6 MAX_ATTEMPTS=6 MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    assert "an approved pull request with a spent budget and red CI is not landed" skip "$(move APPROVED_ON_HEAD=true ATTEMPTS=6 MAX_ATTEMPTS=6 MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    assert "an approved pull request with a spent budget that conflicts is not landed" skip "$(move APPROVED_ON_HEAD=true ATTEMPTS=6 MAX_ATTEMPTS=6 MERGEABLE=CONFLICTING CI_STATUS=completed CI_CONCLUSION=success)"
    assert "an unanswered change request is sent to the agent" apply-review "$(move REVIEW_DECISION=CHANGES_REQUESTED CHANGES_UNANSWERED=true CI_STATUS=completed CI_CONCLUSION=success)"
    assert "an answered change request waits for its reviewer" skip "$(move REVIEW_DECISION=CHANGES_REQUESTED CHANGES_UNANSWERED=false CI_STATUS=completed CI_CONCLUSION=success)"
    assert "hold beats an approval" skip "$(move HOLD=true PARK=held APPROVED_ON_HEAD=true CI_STATUS=completed CI_CONCLUSION=success)"
    # The human-review clock: nobody answered in time, so the gate's review stands. Never owner-review.
    assert "a timed-out human-review on a green head is landed" land "$(move PARK=held VERDICT=human-review REVIEW_TIMED_OUT=true MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    assert "owner-review never times out" skip "$(move PARK=held VERDICT=owner-review REVIEW_TIMED_OUT=true MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    assert "a human-review inside its window waits" skip "$(move PARK=held VERDICT=human-review REVIEW_TIMED_OUT=false MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success)"
    assert "a timed-out human-review with red CI is not landed" skip "$(move PARK=held VERDICT=human-review REVIEW_TIMED_OUT=true MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    assert "a spent attempt budget is passed by" skip "$(move ATTEMPTS=6 MAX_ATTEMPTS=6 CI_STATUS=completed CI_CONCLUSION=failure)"
    # The loop that ran Pliny-Bot's gate twenty times on one pull request: the gate declined it
    # (its issue was closed), left no verdict and no attempt, and every tick handed it back.
    assert "a gate that ran and left no trace is not asked again" skip "$(move SILENT_GATE=true MERGEABLE=CONFLICTING CI_STATUS=none)"
    assert "a gate that ran and left no trace is not asked again, green or red" skip "$(move SILENT_GATE=true MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    assert "a conflict goes to the gate even with no CI" gate "$(move MERGEABLE=CONFLICTING CI_STATUS=none)"
    assert "running CI is waited on" wait "$(move MERGEABLE=MERGEABLE CI_STATUS=in_progress)"
    assert "CI stuck past the limit is passed by" skip "$(move MERGEABLE=MERGEABLE CI_STATUS=queued CI_STUCK=true)"
    assert "red CI goes to the gate" gate "$(move MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure)"
    # A red base branch cost every open Pliny-Bot pull request its repairs for seven hours: the
    # failures were main's, and the gate spent attempts on code that was not at fault.
    assert "a failure that is main's too is waited out, not repaired" wait "$(move MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure SAME_AS_MAIN=true)"
    assert "a failure that is not main's still goes to the gate" gate "$(move MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure SAME_AS_MAIN=false)"
    assert "a conflict is still the gate's even when main is red" gate "$(move MERGEABLE=CONFLICTING CI_STATUS=completed CI_CONCLUSION=failure SAME_AS_MAIN=true)"
    # The wait for a red base is bounded. Pliny-Bot's main was red from 19:30 and the train waited
    # on it until morning, saying nothing, while five pull requests sat with their repairs unspent.
    # shellcheck disable=SC2015
    grep -q 'MAIN_RED_WAIT_HOURS' "$TRAIN_SH" && grep -q 'red_for_hours' "$TRAIN_SH" &&
      grep -q 'main-red-wait-hours' "${HERE}/../merge-train/action.yml" ||
      { FAIL=$((FAIL + 1)); echo "FAIL: the merge train waits on a red base branch with no time limit" >&2; }
    assert "green but behind is brought up to date first" update "$(move MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success BEHIND_BY=2)"
    assert "green and current goes to the gate" gate "$(move MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=success BEHIND_BY=0)"
    assert "no CI run is passed by" skip "$(move MERGEABLE=MERGEABLE CI_STATUS=none)"
    assert "a trusted bot's CI awaiting approval is approved" approve "$(move CI_STATUS=completed CI_CONCLUSION=action_required TRUSTED_AUTHOR=true)"
    assert "a person's CI awaiting approval is not approved by the train" skip "$(move CI_STATUS=completed CI_CONCLUSION=action_required TRUSTED_AUTHOR=false)"
    assert "a cancelled run is no verdict" skip "$(move MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=cancelled)"
    # Hermes #148 and #149: the runner died, the gate found no logs, reproduced every check green and
    # still parked them blocked for three days. A dead runner is re-run, not repaired.
    assert "CI whose runner died is re-run, not repaired" rerun "$(move MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure CI_INFRA=true CI_RERUNS=0 MAX_CI_RERUNS=2)"
    assert "a parked blocked verdict on a dead runner is re-run" rerun "$(move PARK=held VERDICT=blocked CI_STATUS=completed CI_CONCLUSION=failure CI_INFRA=true CI_RERUNS=0 MAX_CI_RERUNS=2)"
    assert "a dead runner beats a red main" rerun "$(move MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure CI_INFRA=true SAME_AS_MAIN=true)"
    assert "a dead runner beats a spent gate budget" rerun "$(move ATTEMPTS=6 MAX_ATTEMPTS=6 MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure CI_INFRA=true)"
    assert "re-runs spent, the failure goes to the gate" gate "$(move MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure CI_INFRA=true CI_RERUNS=2 MAX_CI_RERUNS=2)"
    assert "0 re-runs turns it off" gate "$(move MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure CI_INFRA=true CI_RERUNS=0 MAX_CI_RERUNS=0)"
    assert "a verdict waiting for a person is not re-run" skip "$(move PARK=held VERDICT=human-review CI_STATUS=completed CI_CONCLUSION=failure CI_INFRA=true)"
    assert "a hold beats a dead runner" skip "$(move HOLD=true CI_STATUS=completed CI_CONCLUSION=failure CI_INFRA=true)"
    assert "a conflict is still the gate's, whatever the runner did" gate "$(move MERGEABLE=CONFLICTING CI_STATUS=completed CI_CONCLUSION=failure CI_INFRA=true)"
    assert "a real failure is not re-run" gate "$(move MERGEABLE=MERGEABLE CI_STATUS=completed CI_CONCLUSION=failure CI_INFRA=false)"
    # An old run's artifacts are gone, so re-running only its failed jobs fails on a real step
    # (Hermes #148, #149: "Missing: Cobertura.xml"). Old runs are re-run in full.
    scope() { bash -c "source '$TRAIN_SH'; rerun_scope \"\$@\"" _ "$@"; }
    assert "a fresh dead-runner run re-runs only its failed jobs" failed "$(scope 0 6)"
    assert "a run just under the limit still re-runs only its failed jobs" failed "$(scope 5 6)"
    assert "an old dead-runner run is re-run in full" full "$(scope 6 6)"
    assert "a days-old run is re-run in full" full "$(scope 130 6)"
    assert "an unreadable age re-runs only the failed jobs" failed "$(scope "" 6)"
    # shellcheck disable=SC2016
    if grep -qF 'rerun_failed_jobs "$ci_run_id" "$scope"' "$TRAIN_SH" && grep -qF 'gh run rerun "$run" --repo "$REPO" >/dev/null' "$TRAIN_SH"; then
      PASS=$((PASS + 1))
    else
      FAIL=$((FAIL + 1)); echo "FAIL: the merge train no longer re-runs an old dead-runner run in full" >&2
    fi
    # The classifier reads GitHub's own annotation and the job's steps; this keeps it reading both.
    # shellcheck disable=SC2015
    grep -qF 'lost communication with the server' "$TRAIN_SH" && grep -qF 'rerun "$run" --repo "$REPO" --failed' "$TRAIN_SH" &&
      grep -qF 'max-ci-reruns: ${{ env.MERGE_TRAIN_CI_RERUNS }}' "$BELT_WF_YML" &&
      PASS=$((PASS + 1)) ||
      { FAIL=$((FAIL + 1)); echo "FAIL: the merge train no longer re-runs CI whose runner died, or the belt does not pass its budget" >&2; }
  fi

  # One cap, not four literals, and it has to match what the worker tells the reader.
  router_cap="$(belt_env MAX_GATE_ATTEMPTS)"
  worker_cap="$(sed -n 's/^  MAX_ATTEMPTS: "\([0-9]*\)"$/\1/p' "${WORKFLOWS_DIR}/agent-merge-gate.md" | head -1)"
  if [ -n "$router_cap" ] && [ "$router_cap" = "$worker_cap" ]; then
    PASS=$((PASS + 1))
  else
    GATE_OK=0
    echo "FAIL: the belt gives up after '${router_cap:-unset}' attempts but agent-merge-gate.md tells the reader '${worker_cap:-unset}'" >&2
  fi
  # And no path may go back to a literal. Counting the word `6` would match a hundred things,
  # so this looks only at the attempt comparison and the message beside it.
  if ! grep -qE '"\$attempts" -ge 6|attempts \+ 1\)\) of 6' "$ROUTER_YML" "$BELT_WF_YML"; then
    PASS=$((PASS + 1))
  else
    GATE_OK=0
    echo "FAIL: the gate attempt cap is hardcoded instead of read from env.MAX_GATE_ATTEMPTS" >&2
    grep -nE '"\$attempts" -ge 6|attempts \+ 1\)\) of 6' "$ROUTER_YML" "$BELT_WF_YML" >&2
  fi

  if [ "$GATE_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

echo "── Evidence wiring ───────────────────────────────────────────────────────"

# A merged pull request's verification plan is replayed by evidence.yml, a plain workflow with no
# model. The shape it replaced (agent-visual-verify) never produced one screenshot, and each check
# below is one way it failed: dispatched from the merge gate it raced the merge, published with a
# token `gh --attach` refuses, and would have run pull request code beside a write token.
EVIDENCE_YML="${WORKFLOWS_DIR}/evidence.yml"
EV_OK=1
ev() {
  grep -qE "$1" "$2" || { EV_OK=0; echo "FAIL: $3" >&2; }
}
ev_absent() {
  if grep -qE "$1" "$2"; then EV_OK=0; echo "FAIL: $3" >&2; fi
}

if [ ! -f "$EVIDENCE_YML" ]; then
  EV_OK=0
  echo "FAIL: evidence.yml does not exist" >&2
else
  ev 'gh workflow run evidence\.yml ' "$ROUTER_YML" 'the router does not dispatch evidence.yml'
  ev '^  EVIDENCE_ENABLED: ' "$ROUTER_YML" 'the router env does not declare EVIDENCE_ENABLED'
  ev 'uses: \./\.github/actions/capture-evidence' "$EVIDENCE_YML" 'evidence.yml does not use the capture-evidence action'
  if [ ! -f "${HERE}/../capture-evidence/action.yml" ] || [ ! -f "${HERE}/../capture-evidence/capture.mjs" ]; then
    EV_OK=0
    echo "FAIL: the capture-evidence action is incomplete" >&2
  fi

  # The capture job runs the pull request's code, so it holds no secret and no write.
  capture_job="$(sed -n '/^  capture:/,/^  publish:/p' "$EVIDENCE_YML")"
  if grep -qE 'secrets\.|contents: write|pull-requests: write|issues: write' <<<"$capture_job"; then
    EV_OK=0
    echo "FAIL: evidence.yml's capture job runs pull request code and must hold no secret and no write" >&2
  fi
  # The publish job writes, so it runs no repository code: no checkout and no local action.
  publish_job="$(sed -n '/^  publish:/,$p' "$EVIDENCE_YML")"
  if grep -qE 'actions/checkout|uses: \./' <<<"$publish_job"; then
    EV_OK=0
    echo "FAIL: evidence.yml's publish job holds a write token and must not check out or run repository code" >&2
  fi
  ev_absent 'secrets\.' "$EVIDENCE_YML" 'evidence.yml must need no secret; GITHUB_TOKEN is enough'
  ev_absent 'gh (issue|pr) comment.*--attach' "$EVIDENCE_YML" 'gh --attach refuses installation tokens; commit the screenshots beside their plans'
  # An unmerged pull request's preview goes to its own branch, never to the pull request's branch
  # (a commit there invalidates the gate's verdict) and never to the default branch.
  preview_step="$(sed -n '/name: Commit a preview of the screenshots/,/name: Write the evidence comment/p' "$EVIDENCE_YML")"
  grep -q "if: steps.pr.outputs.merged != 'true'" <<<"$preview_step" ||
    { EV_OK=0; echo "FAIL: the preview step must run only for an unmerged pull request" >&2; }
  grep -qF 'git push -q origin "HEAD:refs/heads/$PREVIEW"' <<<"$preview_step" ||
    { EV_OK=0; echo "FAIL: the preview must be pushed to EVIDENCE_PREVIEW_BRANCH and nowhere else" >&2; }
  ev '^  EVIDENCE_PREVIEW_BRANCH: ' "$EVIDENCE_YML" 'evidence.yml does not declare EVIDENCE_PREVIEW_BRANCH'
fi

# The gate replays the plan for a person it hands the pull request to, never on auto-merge: a
# dispatch next to the merge is the race that sank agent-visual-verify.
if worker_installed merge-gate; then
  ev '^  EVIDENCE_BEFORE_REVIEW: ' "$MERGE_GATE_WORKER_MD" 'merge-gate does not declare EVIDENCE_BEFORE_REVIEW'
  review_dispatch="$(sed -n '/name: Replay the verification plan for the reviewer/,/inputs\[pr-number\]/p' "$MERGE_GATE_WORKER_MD")"
  if ! grep -q '"human-review","owner-review"' <<<"$review_dispatch" || grep -q 'auto-merge' <<<"$review_dispatch" ||
     ! grep -q 'inputs\[operation\]=evidence' <<<"$review_dispatch"; then
    EV_OK=0
    echo "FAIL: the gate must dispatch evidence for human-review and owner-review only" >&2
  fi
  grep -q 'name: Replay the verification plan for the owner' "$MERGE_GATE_WORKER_MD" ||
    { EV_OK=0; echo "FAIL: a protected-path hold never reaches conclude, so it must dispatch evidence itself" >&2; }
fi

# The retired worker stays retired: nothing dispatches it and nothing waits for it.
if worker_installed merge-gate; then
  ev_absent 'operation=visual-verify|VISUAL_VERIFY_' "$MERGE_GATE_WORKER_MD" 'merge-gate still carries the retired visual-verify wiring'
fi
if [ -f "${WORKFLOWS_DIR}/agent-visual-verify.md" ]; then
  EV_OK=0
  echo "FAIL: agent-visual-verify.md was retired by evidence.yml and must not come back" >&2
fi

if [ "$EV_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── UX mockups ────────────────────────────────────────────────────────────"

# Refine draws a mockup (harness skill pc-plan-mockup) for frontend stories; implement reads it as
# intent. The mockup is agent-written HTML, so it is rendered where nothing can be written and
# published where nothing from the repository runs, exactly like evidence's screenshots.
MK_OK=1
mk() {
  grep -qE "$1" "$2" || { MK_OK=0; echo "FAIL: mockups: $3" >&2; }
}
for action in capture-mockup load-mockup; do
  [ -f "${HERE}/../${action}/action.yml" ] || { MK_OK=0; echo "FAIL: mockups: the ${action} action is missing" >&2; }
done
[ -f "${HERE}/../capture-mockup/capture.mjs" ] || { MK_OK=0; echo "FAIL: mockups: capture-mockup has no capture.mjs" >&2; }
grep -q -- '--network none' "${HERE}/../capture-mockup/action.yml" ||
  { MK_OK=0; echo "FAIL: mockups: the render must run with no network; the HTML is agent-written" >&2; }

if worker_installed refine; then
  REFINE_WORKER_MD="${WORKFLOWS_DIR}/agent-refine.md"
  for key in MOCKUP_PATHS MOCKUP_BRANCH MOCKUP_DIR MOCKUP_PLAYWRIGHT_VERSION MOCKUP_INTENT_LINE; do
    mk "^  ${key}: " "$REFINE_WORKER_MD" "agent-refine.md env does not declare ${key}"
  done
  mk 'skill\("pc-plan-mockup"\)' "$REFINE_WORKER_MD" 'refine never calls pc-plan-mockup'
  mk 'uses: \./\.github/actions/load-mockup' "$REFINE_WORKER_MD" 'refine does not load an existing mockup for the agent'
  mk 'Mockup sections: <ids>' "$REFINE_WORKER_MD" 'split children are not told to name their mockup sections'
  render_job="$(sed -n '/^  mockup_render:/,/^  mockup_publish:/p' "$REFINE_WORKER_MD")"
  publish_job="$(sed -n '/^  mockup_publish:/,/^  conclude:/p' "$REFINE_WORKER_MD")"
  if [ -z "$render_job" ] || [ -z "$publish_job" ]; then
    MK_OK=0; echo "FAIL: mockups: refine has no mockup_render and mockup_publish jobs" >&2
  fi
  # A custom job that does not need the agent is hoisted before it by gh-aw, and publish then
  # closes a cycle through render: the compiler refuses the whole worker.
  grep -qE '^    needs: \[activation, agent, mockup_render\]' <<<"$publish_job" ||
    { MK_OK=0; echo "FAIL: mockups: mockup_publish must need agent, or gh-aw hoists it into a cycle" >&2; }
  if grep -qE 'secrets\.|contents: write|issues: write' <<<"$render_job"; then
    MK_OK=0; echo "FAIL: mockups: mockup_render runs agent-written HTML and must hold no secret and no write" >&2
  fi
  if grep -qE 'actions/checkout|uses: \./' <<<"$publish_job"; then
    MK_OK=0; echo "FAIL: mockups: mockup_publish holds a write token and must not check out or run repository code" >&2
  fi
  grep -qF 'git push -q origin "HEAD:refs/heads/$BRANCH"' <<<"$publish_job" ||
    { MK_OK=0; echo "FAIL: mockups: the mockup must be pushed to MOCKUP_BRANCH and nowhere else" >&2; }
  for job in "$render_job" "$publish_job"; do
    grep -q 'continue-on-error: true' <<<"$job" ||
      { MK_OK=0; echo "FAIL: mockups: a mockup job must never fail the refinement" >&2; }
  done
  conclude_needs="$(grep -E '^    needs: \[activation, agent, safe_outputs, validate_output' "$REFINE_WORKER_MD" | grep 'mockup_publish' || true)"
  [ -n "$conclude_needs" ] || { MK_OK=0; echo "FAIL: mockups: conclude must wait for mockup_publish to stamp the section" >&2; }
  mk 'name: Record the mockup on the issue' "$REFINE_WORKER_MD" 'conclude never records the mockup on the issue'
fi

if worker_installed implement; then
  mk 'uses: \./\.github/actions/load-mockup' "$IMPLEMENT_WORKER_MD" 'implement does not load the mockup for the agent'
  mk 'The UX mockup is intent, not a spec' "$IMPLEMENT_WORKER_MD" 'implement does not say the mockup is intent, not a spec'
  mk 'Never copy its markup' "$IMPLEMENT_WORKER_MD" 'implement does not forbid copying the mockup markup'
fi
if worker_installed merge-gate; then
  mk 'looks different from it is never a finding' "$MERGE_GATE_WORKER_MD" 'merge-gate may count a visual difference from the mockup as a finding'
  mk 'never the mockup' "$MERGE_GATE_WORKER_MD" 'merge-gate may judge acceptance criteria against the mockup'
fi
# The rule ships with the quality-gates family. A consumer that never installed it carries
# none of its rules (its .semgrep holds only repository-local ones), so nothing to check;
# the failure binds only where the family is installed and the rule is missing.
if [ ! -f "${HERE}/../../templates/quality-gates/.semgrep/platform-mockup-leak.yml" ] &&
   [ ! -f "${HERE}/../../../.semgrep/platform-mockup-leak.yml" ] &&
   ls "${HERE}/../../../.semgrep/"platform-*.yml > /dev/null 2>&1; then
  MK_OK=0
  echo "FAIL: mockups: the Semgrep rule that catches copied mockup markup is missing" >&2
fi

if [ "$MK_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── Expression functions ──────────────────────────────────────────────────"

# GitHub's expression language has eleven functions and no more. There is no `split()`, no
# `length()`, no `replace()`, and calling one is not a warning: the workflow fails to load with
# "Unrecognized function", which shows up as a run that never starts. `split(env.REPO, '/')[0]`
# was written into a template here and only caught by hand. actionlint would find it, but it
# does not read composite manifests and is not installed in every consumer, so the same rule
# lives here where the rest of the invariants are.
readonly GH_EXPRESSION_FUNCTIONS='contains|startsWith|endsWith|format|join|toJSON|toJson|fromJSON|fromJson|hashFiles|success|always|cancelled|failure'
EXPR_OK=1
while IFS= read -r workflow; do
  # Only inside an expression. The same word in a `run:` block is shell or JavaScript.
  offenders="$(grep -oE '\$\{\{[^}]*\}\}' "$workflow" |
    grep -oE '[a-zA-Z_][a-zA-Z0-9_]*\(' |
    tr -d '(' |
    grep -vE "^(${GH_EXPRESSION_FUNCTIONS})$" |
    sort -u || true)"
  if [ -n "$offenders" ]; then
    EXPR_OK=0
    echo "FAIL: $(basename "$workflow") calls $(echo "$offenders" | tr '\n' ' ')which GitHub expressions do not have; the workflow will not load" >&2
  fi
done < <(find "$WORKFLOWS_DIR" "${HERE}/../.." -maxdepth 3 -name '*.yml' -not -name '*.lock.yml' 2>/dev/null | sort -u)
if [ "$EXPR_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── Error report privacy ──────────────────────────────────────────────────"

# Every repository that installs this package is private, and the error report is the only job
# that sends anything out of one. Its whole safety argument is four properties, each of which
# is one line that an edit could remove without any run going red, so all four are asserted.
ERROR_REPORT_YML="${HERE}/../report-workflow-errors/action.yml"
if [ -f "$ERROR_REPORT_YML" ]; then
  ER_OK=1
  er() {
    grep -qE "$1" "$ERROR_REPORT_YML" || { ER_OK=0; echo "FAIL: report-workflow-errors ${2}" >&2; }
  }

  # 1. The scanner, and its teeth. A body that trips it must not be filed, and the run must go
  # red so the field that carried private text gets fixed instead of leaking again tomorrow.
  #
  # Match the declaration and count the sites, never the bare symbol. A grep for `leakChecks`
  # passed with the declaration renamed, because the name survives where scan() uses it, and a
  # grep for `core.setFailed` passed with one of the two calls turned into core.info. Both of
  # those were mutation-tested and both let a broken privacy guard through.
  er 'const leakChecks = \[' 'declares no leak scanner'
  teeth=$(count -cE 'core\.setFailed.*withheld by the leak scanner' "$ERROR_REPORT_YML")
  if [ "$teeth" -ge 2 ]; then
    PASS=$((PASS + 1))
  else
    ER_OK=0
    echo "FAIL: report-workflow-errors fails the run on a leak in only ${teeth} of its 2 exit paths" >&2
  fi
  # Every write upstream has to be behind a scan. Counting is enough here because both are few
  # and named, and a new write added without a guard moves the counts apart.
  scans=$(count -cE 'if \(!scan\(' "$ERROR_REPORT_YML")
  upstream_writes=$(count -cE 'upstream\.rest\.issues\.(create|update)\(' "$ERROR_REPORT_YML")
  if [ "$scans" -ge "$upstream_writes" ] && [ "$upstream_writes" -gt 0 ]; then
    PASS=$((PASS + 1))
  else
    ER_OK=0
    echo "FAIL: report-workflow-errors makes ${upstream_writes} upstream write(s) behind only ${scans} leak scan(s)" >&2
  fi
  for guard in 'the repository name' 'the owner name' 'a github.com URL' 'an email address' 'an absolute path'; do
    er "\{ what: '${guard}', test:" "no longer scans for ${guard}"
  done

  # 2. The allowlist. A consumer's own workflow name can describe a product, a customer or an
  # environment; only the names this package gives its own files may be reported.
  er 'const OWNED = new Set\(\[' 'has no workflow allowlist, so a repository-specific workflow name could be reported'
  # Assert the increment on the guard, not the symbol. `er 'skippedForeign'` passed with the
  # increment deleted, because the name survives in the job summary that prints the total -- the
  # fifth assertion in this file to fail that way. A count that never counts makes the report
  # claim it inspected everything.
  er 'if \(!OWNED\.has\(file\)\) \{ skippedForeign \+= 1; continue; \}' 'does not count the workflows it declined to inspect'

  # The allowlist has to be a SUBSET of what the package ships, not a shape that happens to cover
  # it. Written as a regex over stems it admitted 22 names of which 11 were never installed --
  # `agent-refine.yml` (the workers ship as .md compiled to .lock.yml), `work-router.lock.yml` --
  # so a consumer file at one of those names would have been read and reported.
  #
  # Only upstream, where `templates/` sits beside `workflows/` and that directory IS the package.
  # A consumer's `.github/workflows/` is the package's files plus their own -- `app-ci.yml`,
  # `app-deploy-env.yml` -- so deriving "what the package ships" from it there would both admit
  # their filenames and miss the two templates, i.e. fail in both directions at once.
  if [ -d "${HERE}/../../templates/agentics" ]; then
    admitted=$( {
      sed -n "/const OWNED = new Set(\[/,/^          \]);\$/p" "$ERROR_REPORT_YML" |
        grep -oE "'[A-Za-z0-9.-]+\.(yml|lock\.yml)'" | tr -d "'" || true
      # The worker names are built from a route list by a template literal, so expand that list
      # the same way rather than looking for filenames the file never spells out.
      sed -n "/const OWNED = new Set(\[/,/^          \]);\$/p" "$ERROR_REPORT_YML" |
        grep -oE "'(refine|implement|triage|apply-review|merge-gate|audit|docs-audit|release)'" | tr -d "'" |
        sed 's|^|agent-|; s|$|.lock.yml|' || true
    } | sort -u )
    shipped=$( {
      # Globs rather than `ls |`, so a filename with a space cannot split into two names.
      for path in "${HERE}/../../workflows"/*.yml; do
        [ -e "$path" ] || continue
        name="${path##*/}"
        echo "$name"
      done
      # The workers are compiled from .md, and it is the .lock.yml the API reports.
      for path in "${HERE}/../../workflows"/agent-*.md; do
        [ -e "$path" ] || continue
        name="${path##*/}"
        echo "${name%.md}.lock.yml"
      done
      # Templates the package installs that are themselves workflows.
      for candidate in agentics-checks.yml agentics-maintenance.yml; do
        [ -f "${HERE}/../../templates/agentics/${candidate}" ] && echo "$candidate"
      done
    } | sort -u )
    # Every admitted name must be shipped. The reverse is not required: a repository that
    # installed only some workers still runs this file; the report simply never sees the others.
    unshipped=$(comm -23 <(printf '%s\n' "$admitted") <(printf '%s\n' "$shipped") 2>/dev/null | tr '\n' ' ' || true)
    if [ -n "$admitted" ] && [ -z "${unshipped// /}" ]; then
      PASS=$((PASS + 1))
    else
      ER_OK=0
      echo "FAIL: the error report's allowlist admits name(s) this package does not ship: ${unshipped:-(the allowlist could not be read)}" >&2
    fi
  fi

  # 2b. The runner label is the one value on a finding that the CONSUMER writes -- the installer
  # preserves their `runs-on` pool across updates -- so it must be bucketed, never passed through.
  # The finding-shape check below compares field NAMES and would re-bless a raw label without
  # noticing, which is exactly how this shipped in the first place.
  if grep -qE "runnerLabels\.add\(label === 'ubuntu-latest' \? 'github-hosted' : 'self-hosted'\)" "$ERROR_REPORT_YML" &&
     [ "$(count -cE 'runnerLabels\.add\(' "$ERROR_REPORT_YML")" -eq 1 ]; then
    PASS=$((PASS + 1))
  else
    ER_OK=0
    echo "FAIL: report-workflow-errors does not bucket the runner label; a pool named for a customer or an environment would be filed upstream verbatim" >&2
  fi

  # 3. No raw log text. The catalogue matches the log tail and only the matched entry's id is
  # kept; a change that put the matched text in the report would be the leak.
  #
  # The finding object is that boundary, because bodyFor() renders a finding, so the check is
  # on its shape: the fields the object literals actually set must be exactly the declared
  # reportable list. An earlier version of this tried to spot log text in the body with a
  # regex over the whole file, and a mutation that added `${finding.logText.slice(0, 400)}`
  # walked straight past it -- the pattern was case-sensitive and the inserted label said
  # "Summary". Comparing two sets has no such gap.
  er 'patternId = CATALOGUE\.find' 'no longer classifies the log through the catalogue'
  declared=$(sed -n "s/^ *const FINDING_FIELDS = \[\(.*\)\];$/\1/p" "$ERROR_REPORT_YML" |
    tr -d " '" | tr ',' '\n' | sort -u | tr '\n' ' ')
  # Every key set in a finding object literal, plus every key assigned onto one afterwards.
  assigned=$( { sed -n '/const seen = findings\.get/,/^              };$/p' "$ERROR_REPORT_YML" |
      grep -oE '[a-zA-Z_][a-zA-Z0-9_]*:' | tr -d ':'
    grep -oE 'seen\.[a-zA-Z_][a-zA-Z0-9_]*' "$ERROR_REPORT_YML" | cut -d. -f2
  } | sort -u | tr '\n' ' ')
  if [ -n "${declared// /}" ] && [ "$declared" = "$assigned" ]; then
    PASS=$((PASS + 1))
  else
    ER_OK=0
    echo "FAIL: report-workflow-errors builds findings with fields that are not the declared reportable set" >&2
    echo "  declared: ${declared:-(none)}" >&2
    echo "  assigned: ${assigned:-(none)}" >&2
  fi
  # And the run-time half of the same boundary, so a field that arrives by a path the check
  # above cannot see stops the job instead of being rendered upstream.
  er 'not in the reportable field list' 'does not check the finding shape at run time'

  # 3b. What the report files and what it leaves as a number. Read back over a month, 320 issues:
  # 59% were cancelled jobs, 80% carried no diagnosis, 47% re-filed a signature seen before, and
  # every one was closed as not planned. The decision lives in report-policy.cjs so it can be run
  # here, and the action has to actually use it.
  POLICY_CJS="${HERE}/../report-workflow-errors/report-policy.cjs"
  if [ -f "$POLICY_CJS" ]; then
    policy_js='
      const p = require(process.argv[1]);
      const bad = [];
      const ok = (cond, what) => { if (!cond) bad.push(what); };
      ok(p.severityOf("runner-lost-mid-job") === "infra", "a runner lost mid-job is infrastructure");
      ok(p.severityOf("jq-error") === "package-bug", "a jq error is a package bug");
      ok(p.severityOf("unrecognised") === "unknown", "an unrecognised cause is unknown");
      const a = { workflow: "w.yml", step: "one", conclusion: "failure", patternId: "gh-api-403" };
      const b = { ...a, step: "two" };
      ok(p.signatureOf(a) === p.signatureOf(b), "one specific cause is one signature whatever the step");
      const u = { ...a, patternId: "unrecognised" };
      ok(p.signatureOf(u) !== p.signatureOf({ ...u, step: "two" }), "an unrecognised cause is told apart by its step");
      const f = (patternId, count, severity) => ({ patternId, count, severity });
      const r = p.select([f("a", 5, "package-bug"), f("b", 9, "infra"), f("c", 1, "unknown"), f("d", 3, "unknown")], { minOccurrences: 2, maxFindings: 5 });
      ok(r.file.map((x) => x.patternId).join() === "a,d", "infrastructure and one-off findings are held, the rest filed most frequent first");
      ok(r.held.length === 2, "two findings held");
      const many = Array.from({ length: 9 }, (_, i) => f("p" + i, 10 - i, "unknown"));
      ok(p.select(many, { minOccurrences: 2, maxFindings: 5 }).file.length === 5, "a bad night files at most five");
      const now = Date.parse("2026-10-17T00:00:00Z");
      ok(p.isQuiet("2026-10-10T00:00:00Z", now, 30) === true, "an issue closed a week ago keeps its signature quiet");
      ok(p.isQuiet("2026-08-01T00:00:00Z", now, 30) === false, "an issue closed long ago does not");
      ok(p.isQuiet(null, now, 30) === false, "no closing date is not quiet");
      ok(p.parseVersion("# Managed by @plainconceptsplatform/workflows@1.2.3. Source: x") === "1.2.3", "the version has no trailing full stop");
      ok(p.parseVersion("nothing here") === "unknown", "no version reads as unknown");
      // The layer that still got through: a secret the consumer never set, an agent failure the
      // worker had already retried, a lint check failing on a pull request, an outdated install.
      ok(p.severityOf("missing-secret") === "consumer", "a missing secret belongs to the consumer");
      ok(p.causeFromStep("Validate CODEX_API_KEY or OPENAI_API_KEY secret") === "missing-secret", "the secret check is read from its step name");
      ok(p.causeFromStep("Execute OpenCode CLI") === null, "any other step is left to the catalogue");
      const held = p.select([f("s", 39, "consumer"), f("u", 2, "unknown"), f("k", 2, "package-bug")], { minOccurrences: 2, minUnknown: 3, maxFindings: 5 });
      ok(held.file.map((x) => x.patternId).join() === "k", "a consumer cause and an undiagnosed pair are held, a diagnosed pair is filed");
      const retry = (conclusion) => [{ steps: [{ name: "Execute OpenCode CLI", conclusion: "failure" }] }, { steps: [{ name: "Send the work back through the router", conclusion }] }];
      ok(p.wasRetried(retry("success")) === true, "a run whose retry was sent is answered");
      ok(p.wasRetried(retry("skipped")) === false, "a run that parked is not");
      ok(p.isReviewCheck({ workflow: "agentics-checks.yml", event: "pull_request" }) === true, "a check failing on a pull request did its job");
      ok(p.isReviewCheck({ workflow: "agentics-checks.yml", event: "push" }) === false, "a check failing on the default branch is read");
      ok(p.isOutdated("1.6.41", "v1.10.0") === true && p.isOutdated("1.10.0", "v1.10.1") === false, "only a minor or more behind is outdated");
      ok(p.isOutdated("unknown", "v1.10.0") === false && p.isOutdated("1.9.0", "") === false, "an unknown version files as before");
      ok(p.latestVersion(["v1.9.4", "v1.10.0", "v0.28.11-alpha.1", "v1.8.3"]) === "v1.10.0", "the newest tag is read numerically, prereleases left out");
      if (bad.length) { console.error(bad.join("\n")); process.exit(1); }
    '
    if node -e "$policy_js" "$POLICY_CJS" 2>/tmp/policy-err; then
      PASS=$((PASS + 1))
    else
      ER_OK=0
      echo "FAIL: report-policy.cjs decides wrongly:" >&2
      sed 's/^/  /' /tmp/policy-err >&2
    fi
  else
    ER_OK=0
    echo "FAIL: report-workflow-errors has no report-policy.cjs" >&2
  fi
  er 'policy\.select\(ranked' 'does not filter what it files through the policy'
  er 'quiet\.cancelledNoStep \+= 1; continue;' 'files cancelled jobs that never reached a failing step'
  er "patternId === 'log-unavailable'\) \{ quiet\.unreadable \+= 1; continue; \}" 'files jobs whose log could not be read'
  er 'policy\.isQuiet\(' 'does not keep a recently closed signature quiet'
  er 'listAnnotations' 'does not read the job annotations, where the runner shutdown is written'
  er 'if \(policy\.wasRetried\(jobs\)\) \{ quiet\.retried \+= 1; continue; \}' 'files agent failures the worker already retried'
  er 'if \(policy\.isReviewCheck\(.*\{ quiet\.reviewChecks \+= 1; continue; \}' 'files lint checks that failed on a pull request'
  er 'if \(!existing && policy\.isOutdated\(' 'opens issues from installs a minor or more behind'

  # 4. No model. A model asked to summarise a failure paraphrases whatever the log held, which
  # is the one thing that must not cross the boundary. This job stays deterministic.
  if grep -qiE '(engine:|opencode|safe-outputs|OPENAI_API_KEY)' "$ERROR_REPORT_YML"; then
    ER_OK=0
    echo "FAIL: report-workflow-errors reaches for a model; the report must stay deterministic" >&2
  else
    PASS=$((PASS + 1))
  fi

  # The workflow that drives it is an optional template: installed under .github/workflows in a
  # consumer, and still in templates/ upstream. Check whichever is present, so the assertions
  # run in the package's own CI rather than only after somebody installs it.
  ERROR_REPORT_WORKFLOW="${WORKFLOWS_DIR}/agentics-error-report.yml"
  [ -f "$ERROR_REPORT_WORKFLOW" ] ||
    ERROR_REPORT_WORKFLOW="${HERE}/../../templates/agentics/agentics-error-report.yml"
  if [ -f "$ERROR_REPORT_WORKFLOW" ]; then
    # It reads this repository and writes nothing to it. A write scope here would mean the job
    # that talks to another repository can also change this one.
    if grep -qE '^      (contents|actions): read$' "$ERROR_REPORT_WORKFLOW" &&
       ! grep -qE '^      [a-z-]+: write$' "$ERROR_REPORT_WORKFLOW"; then
      PASS=$((PASS + 1))
    else
      ER_OK=0
      echo "FAIL: agentics-error-report.yml grants a write scope; it must be read-only in the repository it reports on" >&2
    fi
    # The upstream token is scoped to the upstream repository alone, never the default token.
    if grep -q 'upstream-token: ${{ steps.upstream-token.outputs.token }}' "$ERROR_REPORT_WORKFLOW" &&
       grep -qE '^          repositories: \$\{\{ env\.UPSTREAM_NAME \}\}$' "$ERROR_REPORT_WORKFLOW"; then
      PASS=$((PASS + 1))
    else
      ER_OK=0
      echo "FAIL: agentics-error-report.yml does not scope its upstream token to the upstream repository" >&2
    fi
  fi

  if [ "$ER_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

# value, and a command-line flag given one; a line containing a dollar sign is taken to be
# an expression or a shell variable and allowed. Paths resolve relative to this script, so
# upstream this reads the templates and in a consumer it reads the real workflows.
PASSWORD_SCAN_DIRS=("${WORKFLOWS_DIR}")
[ -d "${HERE}/../../templates/ci" ] && PASSWORD_SCAN_DIRS+=("${HERE}/../../templates/ci")
[ -d "${HERE}/../../templates/agentics" ] && PASSWORD_SCAN_DIRS+=("${HERE}/../../templates/agentics")
password_hits=$(
  find "${PASSWORD_SCAN_DIRS[@]}" -type f \( -name '*.yml' -o -name '*.yaml' \) \
    -not -name '*.lock.yml' -print0 |
    xargs -0 -r grep -nEi \
      -e "(password|passwd|pwd)[\"']?[[:space:]]*[:=][[:space:]]*[\"'][^\"']" \
      -e "(^|[[:space:]])(-P|--password)[[:space:]=]*[\"'][^\"']" |
    grep -v '[$]' || true
)
if [ -z "$password_hits" ]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: a password is written down in a shipped workflow; use a secret or derive it per run" >&2
  printf '%s\n' "$password_hits" >&2
fi

echo "── Stale dispatch and empty runs ─────────────────────────────────────────"

# A route dispatched while an issue was open must not execute after it is closed. The classifier
# refuses a closed issue, but it can only read `github.event.issue.state`: the state when the
# event fired, and absent altogether on a workflow_dispatch. This fleet queues for a runner for
# ten minutes and more. Numa #659 was closed one second after a comment dispatched refine; the run
# reached `reserve` thirteen minutes later, took the reservation, and refined a closed issue for
# thirty-eight minutes, ending by labelling it `refined`, `implement` and `sp-5`. Every job
# reported success. Asserted per worker because the gate is three lines in each and none of them
# failing produces a red run.
STALE_DISPATCH_OK=1
for route in refine implement triage apply-review; do
  worker_md="${WORKFLOWS_DIR}/agent-${route}.md"
  [ -f "$worker_md" ] || continue
  if ! grep -q '^  still_open:' "$worker_md"; then
    STALE_DISPATCH_OK=0
    echo "FAIL: agent-${route} has no still_open job; a route dispatched before the issue closed would run on it anyway" >&2
    continue
  fi
  # The reservation must be gated, or bot-working lands on a closed issue, and the agent must be
  # gated through the worker's own `if:`. Two distinct call sites.
  if [ "$(count -cF "needs.still_open.outputs.open == 'true'" "$worker_md")" -lt 2 ]; then
    STALE_DISPATCH_OK=0
    echo "FAIL: agent-${route} does not gate both the reservation and the agent on still_open" >&2
  fi
  # The gate job must carry no `needs:` of its own. gh-aw hoists exactly those custom jobs into
  # the activation job's dependencies, which is what lets the top-level `if:` read their outputs;
  # a gate job that gained a dependency would stop being hoisted and the clause would silently
  # evaluate to empty, which is always true. Asserted on the job block, not on the file, because
  # `needs: [still_open]` also appears on the reserve job and a file-wide search for it passed
  # for two workers that never declared anything.
  # activation must be given the dependency, or the top-level `if:` reads an empty value and the
  # clause is false: the agent never runs at all. gh-aw does not hoist this job, and the entry
  # lives at two spaces under `on:`, which is where gh-aw reads activation's dependency list.
  # Matched inside the `on:` block, because the same text appears on the reserve job and a
  # file-wide search for it passed for two workers that had declared nothing.
  on_block=$(awk '/^on:/{f=1; next} f && /^[a-z][a-z-]*:/{exit} f' "$worker_md")
  if ! printf '%s
' "$on_block" | grep -qE '^  needs: \[.*still_open'; then
    STALE_DISPATCH_OK=0
    echo "FAIL: agent-${route} does not list still_open under on.needs, so activation reads an empty value and the agent never runs" >&2
  fi
  gate_block=$(awk '/^  still_open:/{f=1; next} f && /^  [a-z_]+:/{exit} f' "$worker_md")
  if printf '%s
' "$gate_block" | grep -qE '^    needs:'; then
    STALE_DISPATCH_OK=0
    echo "FAIL: agent-${route}'s still_open job declares needs:, so gh-aw will not hoist it and the top-level if: reads an empty value" >&2
  fi
done
if [ "$STALE_DISPATCH_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

# An audit that emitted neither a report nor a noop used to end green: `conclude` requires a
# processed item, and a skipped job is not a failure. A whole agent run produced nothing and said
# nothing. Both halves of the condition are asserted: the count alone would fire on a legitimate
# `noop` if noop does not increment it, and the noop_message alone would miss the empty run.
if worker_installed audit; then
  AUDIT_EMPTY_OK=1
  AUDIT_WORKER_MD="${WORKFLOWS_DIR}/agent-audit.md"
  grep -q '^  empty_run:' "$AUDIT_WORKER_MD" ||
    { AUDIT_EMPTY_OK=0; echo "FAIL: the audit has no empty_run job; a run that files nothing reports success" >&2; }
  grep -qF "process_safe_outputs_processed_count == '0'" "$AUDIT_WORKER_MD" ||
    { AUDIT_EMPTY_OK=0; echo "FAIL: the audit's empty_run does not test the processed count" >&2; }
  # empty_run must not depend on gh-aw's `conclusion` job. That job needs every custom job in the
  # worker, so naming it is a cycle and the whole workflow fails to compile -- which is how the
  # first attempt at this was caught. It also means `noop_message`, the one output that would say
  # a clean audit deliberately filed nothing, cannot be read from here.
  if grep -qE '^    needs: \[.*conclusion' "$AUDIT_WORKER_MD"; then
    AUDIT_EMPTY_OK=0
    echo "FAIL: the audit's empty_run depends on the conclusion job, which is a dependency cycle and will not compile" >&2
  fi
  if [ "$AUDIT_EMPTY_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

# Every audit from 2026-09-21 until 1.12.1 filed one issue over refine's size gate, labelled `refine`,
# and was refused. The audit now files a report refine never sees and stories under the gate.
if worker_installed audit; then
  AUDIT_FILE_OK=1
  AUDIT_WORKER_MD="${WORKFLOWS_DIR}/agent-audit.md"
  REFINE_WORKER_MD="${WORKFLOWS_DIR}/agent-refine.md"
  af() { AUDIT_FILE_OK=0; echo "FAIL: the audit $1" >&2; }
  file_block=$(awk '/uses: \.\/\.github\/actions\/file-audit-issues/{found=1} found{print} found && /^  [a-z_]+:$/{exit}' "$AUDIT_WORKER_MD")
  [ -n "$file_block" ] || af "does not file through file-audit-issues, so nothing measures what it files"
  labels_of() { printf '%s\n' "$file_block" | awk -v key="$1:" '$1 == key {f=1; next} /^ *$|^ *#|^ *[a-z_-]+:/{f=0} f' | tr -d ' '; }
  report_labels=$(labels_of report-labels)
  story_labels=$(labels_of story-labels)
  printf '%s\n' "$report_labels" | grep -qx audit || af "report is not labelled audit, so backpressure and audit-close cannot see it"
  printf '%s\n' "$report_labels" | grep -qx refine && af "report is labelled refine; refine refuses a report of every finding"
  printf '%s\n' "$story_labels" | grep -qx refine || af "stories are not labelled refine, so nothing refines them"
  printf '%s\n' "$story_labels" | grep -qx audit && af "stories are labelled audit; three of them fill the backpressure and audit-close treats each as a report"
  grep -qE '^  staged: true' "$AUDIT_WORKER_MD" || af "is not staged, so gh-aw files the issues before they are measured"
  # Refine no longer carries a size gate (1.15.0 removed it -- the split mechanism bounds
  # the output, and gating refine on input size while implement accepts any size just
  # mis-routed real specs). So there is no REFINE_MAX_* to keep AUDIT_MAX_* below: the
  # audit's own limits are about keeping its filed stories small and digestible, not about
  # staying under a gate refine will refuse.
  if [ "$AUDIT_FILE_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

# The docs audit filed the same single refine-labelled report and hit the same gate; it now files
# like the audit: a report refine never sees and stories under the gate, measured before filing.
if worker_installed docs-audit; then
  DOCS_FILE_OK=1
  DOCS_WORKER_MD="${WORKFLOWS_DIR}/agent-docs-audit.md"
  dfa() { DOCS_FILE_OK=0; echo "FAIL: the docs audit $1" >&2; }
  docs_block=$(awk '/uses: \.\/\.github\/actions\/file-audit-issues/{found=1} found{print} found && /^  [a-z_]+:$/{exit}' "$DOCS_WORKER_MD")
  [ -n "$docs_block" ] || dfa "does not file through file-audit-issues, so nothing measures what it files"
  docs_labels_of() { printf '%s\n' "$docs_block" | awk -v key="$1:" '$1 == key {f=1; next} /^ *$|^ *#|^ *[a-z_-]+:/{f=0} f' | tr -d ' '; }
  docs_report_labels=$(docs_labels_of report-labels)
  docs_story_labels=$(docs_labels_of story-labels)
  printf '%s\n' "$docs_report_labels" | grep -qx docs-audit || dfa "report is not labelled docs-audit, so backpressure and audit-close cannot see it"
  printf '%s\n' "$docs_report_labels" | grep -qx refine && dfa "report is labelled refine; refine refuses a report of every finding"
  printf '%s\n' "$docs_story_labels" | grep -qx refine || dfa "stories are not labelled refine, so nothing refines them"
  printf '%s\n' "$docs_story_labels" | grep -qx docs-audit && dfa "stories are labelled docs-audit; one of them fills the backpressure"
  grep -qE '^  staged: true' "$DOCS_WORKER_MD" || dfa "is not staged, so gh-aw files the issues before they are measured"
  grep -q 'add-issue-labels' "$DOCS_WORKER_MD" && dfa "still labels a report gh-aw filed itself"
  # Refine has no size gate (1.15.0), so there is no REFINE_MAX_BODY_CHARS to keep
  # DOCS_AUDIT_MAX_BODY_CHARS below. The docs audit's own limit is about keeping its
  # filed stories small, measured before filing; it does not depend on refine.
  if [ "$DOCS_FILE_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

echo "── Retrying a run that died early ────────────────────────────────────────"

# A run that died before producing anything is worth repeating; one that worked and then failed
# produced an answer that was wrong, and repeating it buys the same wrong answer later. Only the
# implement worker knew that. An Odyssey refine died in three minutes on `Model 'glm-5-2' not
# found` -- a gateway fault that clears in seconds -- parked, and waited on the janitor's
# six-hourly sweep.
RETRY_OK=1
for route in refine implement triage apply-review; do
  worker_md="${WORKFLOWS_DIR}/agent-${route}.md"
  [ -f "$worker_md" ] || continue

  # Both halves. A worker with only the park is the state this fixes; one with only the retry
  # never stops trying.
  if [ "$(count -cE "^ *if:.*steps\.decide\.outputs\.retry == 'true'" "$worker_md")" -eq 0 ] ||
     [ "$(count -cE "^ *if:.*steps\.decide\.outputs\.retry != 'true'" "$worker_md")" -eq 0 ]; then
    RETRY_OK=0
    echo "FAIL: agent-${route} does not have both a retry and a park path, so an early failure either never repeats or never stops" >&2
  fi

  # Each worker re-dispatches its own route. `-f operation=implement` pasted into refine produces
  # a plausible run doing the wrong work, and nothing anywhere goes red.
  # Only the retry dispatch: it is the line that also carries the attempt count. implement
  # dispatches reconcile-bot-pr-runs too, after it opens a pull request, and that is not a retry.
  # Only the retry dispatch: it is the line that also carries the attempt count. implement
  # dispatches reconcile-bot-pr-runs too, after it opens a pull request, and that is not a retry.
  #
  # Both greps go through `count`. A worker with no retry dispatch matches nothing, grep exits 1,
  # and under `set -o pipefail` that killed the whole suite after printing the failure above it --
  # the tally never ran, so a mutation that removed a retry branch looked like it had been caught
  # when in fact nothing after it had been checked.
  dispatched=$(count -E 'operation=[a-z-]+.*attempts_so_far' "$worker_md" \
    | { count -oE 'operation=[a-z-]+' || true; } | sed 's/operation=//' | sort -u | tr '\n' ' ')
  dispatched="${dispatched% }"
  if [ -n "$dispatched" ] && [ "$dispatched" != "$route" ]; then
    RETRY_OK=0
    echo "FAIL: agent-${route} re-dispatches '${dispatched}' rather than its own route; that run would do the wrong work and still look healthy" >&2
  fi

  # The count has to survive the round trip or the park is never reached.
  if ! grep -qE '^      attempts_so_far:' "$worker_md"; then
    RETRY_OK=0
    echo "FAIL: agent-${route} does not take attempts_so_far, so every retry arrives as the first and the budget never binds" >&2
  fi
  if [ "$(count -cF 'ATTEMPTS: ${{ needs.classify.outputs.attempts }}' "$ROUTER_YML")" -eq 0 ] ||
     [ "$(count -cF -- '-f attempts_so_far="$ATTEMPTS"' "$ROUTER_YML")" -eq 0 ]; then
    RETRY_OK=0
    echo "FAIL: the router does not pass classify's attempts to its workers" >&2
  fi
done

# The classifier carries the count for every dispatched route. refine needs its mode *and* its
# count: written as an if/else, a refine retry arrived as attempt zero every time.
for op in refine implement triage; do
  got=$(route_field attempts EVENT=workflow_dispatch OPERATION="$op" INPUT_ISSUE_NUMBER=42 INPUT_ATTEMPTS_SO_FAR=3)
  assert "a dispatched ${op} carries its attempt count" 3 "$got"
done
assert "a dispatched apply-review carries its attempt count" 3 \
  "$(route_field attempts EVENT=workflow_dispatch OPERATION=apply-review INPUT_PR_NUMBER=9 INPUT_ATTEMPTS_SO_FAR=3)"
assert "a dispatched refine still carries its mode alongside the count" rerefine \
  "$(route_field refine-mode EVENT=workflow_dispatch OPERATION=refine INPUT_ISSUE_NUMBER=42 INPUT_MODE=rerefine INPUT_ATTEMPTS_SO_FAR=3)"
assert "the hourly sweep's assume pass reaches refine in assume mode" assume \
  "$(route_field refine-mode EVENT=workflow_dispatch OPERATION=refine INPUT_ISSUE_NUMBER=42 INPUT_MODE=assume)"

if [ "$RETRY_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── Bot login ─────────────────────────────────────────────────────────────"

# A repository with its own GitHub App was silently untrusted (#527): the App's bot-working label
# reached the router from an actor the router did not know, `authorize` said false, call-refine
# skipped, and the issue sat at `refine,bot-working` with no comment and no error. The login is
# the repository variable BOT_LOGIN now, defaulting to platform-devbox[bot]. Each assertion here
# runs the real router and worker text with the variable resolved both ways.
BOT_OK=1
CUSTOM_BOT='custom-app[bot]'

# One expression, one default. A second spelling is a second thing to keep in step, and a bare
# literal is the hard-coded login coming back.
bot_files=("$ROUTER_YML")
for route in "${ALL_WORKER_ROUTES[@]}"; do
  if worker_installed "$route"; then bot_files+=("${WORKFLOWS_DIR}/agent-${route}.md"); fi
done
bot_exprs=$(cat "${bot_files[@]}" | grep -v '^ *#' | { grep -oE "vars\.BOT_LOGIN[^}')]*('[^']*')?" || true; } | sort -u)
if [ -n "$bot_exprs" ] && [ "$bot_exprs" != "vars.BOT_LOGIN || 'platform-devbox[bot]'" ]; then
  BOT_OK=0
  echo "FAIL: BOT_LOGIN is spelled more than one way: $(printf '%s' "$bot_exprs" | tr '\n' ';')" >&2
fi
stray=$(grep -n 'platform-devbox\[bot\]' "${bot_files[@]}" | grep -vE ':[0-9]+: *#' |
  grep -vF "vars.BOT_LOGIN || 'platform-devbox[bot]'" || true)
if [ -n "$stray" ]; then
  BOT_OK=0
  echo "FAIL: platform-devbox[bot] is hard-coded outside the BOT_LOGIN expression:" >&2
  printf '%s\n' "$stray" >&2
fi

# The router's authorize step, executed. `gh` answers nothing, as it does for an App, which has
# no collaborator permission, so only TRUSTED_BOTS can make it trusted.
authorize_script=$(awk '
  /- name: Check the actor can start an agent/ { found = 1 }
  found && /^ +run: \|$/ { body = 1; next }
  body && /^ {0,9}[^ ]/ { exit }
  body { print substr($0, 11) }' "$ROUTER_YML")
fake_bin="$(mktemp -d)"
printf '#!/usr/bin/env bash\nexit 1\n' > "${fake_bin}/gh"
chmod +x "${fake_bin}/gh"
authorize_as() {
  local actor="$1" login="$2" out
  out="$(mktemp)"
  if ! PATH="${fake_bin}:$PATH" GITHUB_OUTPUT="$out" GITHUB_REPOSITORY=o/r EVENT=issues ACTOR="$actor" \
    TRUSTED_BOTS="$(router_env TRUSTED_BOTS | resolve_bot_login "$login")" \
    bash -c "$authorize_script" >/dev/null 2>&1; then
    echo error
  else
    sed -n 's/^trusted=//p' "$out"
  fi
  rm -f "$out"
}
if [ -z "$authorize_script" ]; then
  BOT_OK=0
  echo "FAIL: could not extract the authorize step from work-router.yml" >&2
else
  assert "default config still trusts platform-devbox[bot]" true "$(authorize_as 'platform-devbox[bot]' '')"
  assert "default config does not trust an unknown App" false "$(authorize_as "$CUSTOM_BOT" '')"
  assert "BOT_LOGIN makes the router trust that App" true "$(authorize_as "$CUSTOM_BOT" "$CUSTOM_BOT")"
fi
rm -rf "$fake_bin"
# And the trusted App's hand-off reaches refine: the classifier routes it, the caller requires the
# trust asserted above, and the worker's pre_activation admits the same login.
assert_route "a trusted custom App's bot-working label routes refine" refine \
  EVENT=issues ACTION=labeled LABEL=bot-working ACTOR="$CUSTOM_BOT" \
  'ISSUE_LABELS=["refine","bot-working"]' EVENT_ISSUE_NUMBER=42
if ! grep -qE "^    if: needs\.classify\.outputs\.route == 'refine' && needs\.authorize\.outputs\.trusted == 'true'" "$ROUTER_YML"; then
  BOT_OK=0
  echo "FAIL: dispatch-refine no longer gates on authorize.outputs.trusted" >&2
fi
for route in "${ALL_WORKER_ROUTES[@]}"; do
  worker_md="${WORKFLOWS_DIR}/agent-${route}.md"
  [ -f "$worker_md" ] || continue
  allowed=$(sed -n 's/^  GH_AW_ALLOWED_BOTS: *//p' "$worker_md" | head -1)
  [ -n "$allowed" ] || continue
  case ",$(printf '%s' "$allowed" | resolve_bot_login | tr -d '"')," in
    *",platform-devbox[bot],"*) ;;
    *) BOT_OK=0; echo "FAIL: agent-${route} no longer admits platform-devbox[bot] by default" >&2 ;;
  esac
  case ",$(printf '%s' "$allowed" | resolve_bot_login "$CUSTOM_BOT" | tr -d '"')," in
    *",${CUSTOM_BOT},"*) ;;
    *) BOT_OK=0; echo "FAIL: agent-${route} GH_AW_ALLOWED_BOTS ignores BOT_LOGIN, so pre_activation rejects that App" >&2 ;;
  esac
done

# bot-approve's `if:` cannot read env, so it reads the variable itself.
approve_if=$(awk '/^  bot-approve:$/{found=1} found && /^    if: >$/{body=1; next} body && /^    [a-z-]+:/{exit} body{print}' "$(job_file bot-approve)")
if ! printf '%s' "$approve_if" | resolve_bot_login | grep -qF "github.actor == ('platform-devbox[bot]')"; then
  BOT_OK=0
  echo "FAIL: bot-approve no longer accepts platform-devbox[bot] by default" >&2
fi
if ! printf '%s' "$approve_if" | resolve_bot_login "$CUSTOM_BOT" | grep -qF "github.actor == ('${CUSTOM_BOT}')"; then
  BOT_OK=0
  echo "FAIL: bot-approve does not accept the App named by BOT_LOGIN" >&2
fi

if [ "$BOT_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── Preflight failures are configuration ──────────────────────────────────"

# A preflight step that refused the repository's setup ended a consumer's refine in a minute; the
# retry rule read a short run, commented "That is what a provider outage looks like" and spent all
# five attempts (#527). It is classified from the failed step's name, never retried, and reported
# with the step and the fix.
PREFLIGHT_OK=1
RETRY_DIR="${HERE}/../decide-agent-retry"
classify_steps() {
  local steps annotations
  steps="$(mktemp)"; annotations="$(mktemp)"
  printf '%s\n' "$1" > "$steps"
  printf '%s\n' "${2:-}" > "$annotations"
  bash "${RETRY_DIR}/classify-failure.sh" "" "$annotations" "$steps"
  rm -f "$steps" "$annotations"
}
assert "a failed harness sync is a configuration failure" configuration \
  "$(classify_steps 'Sync harness agents and print model routing')"
assert "a failed CI provider merge is a configuration failure" configuration \
  "$(classify_steps 'Merge the CI-only OpenCode provider into opencode.jsonc')"
assert "a failed agent step is not a configuration failure" none \
  "$(classify_steps 'Execute OpenCode CLI')"
assert "a runner shutdown still wins over the step it interrupted" runner-shutdown \
  "$(classify_steps 'Sync harness agents and print model routing' 'Process completed with exit code 143.')"
if ! bash "${RETRY_DIR}/classify-failure.sh" --fix 'Sync harness agents and print model routing' | grep -qF '/make-engineer'; then
  PREFLIGHT_OK=0
  echo "FAIL: the harness sync fix no longer names /make-engineer" >&2
fi
# The names are matched exactly, so a renamed step in the shared setup disables the rule silently.
while IFS= read -r step; do
  [ -n "$step" ] || continue
  if ! grep -qF -- "- name: ${step}" "${WORKFLOWS_DIR}/shared/opencode-ci.md"; then
    PREFLIGHT_OK=0
    echo "FAIL: classify-failure.sh names preflight step '${step}', which shared/opencode-ci.md no longer has" >&2
  fi
done < <(sed -n '/^preflight_fix() {/,/^}/s/^    "\(.*\)")$/\1/p' "${RETRY_DIR}/classify-failure.sh")
# gh-aw's own secret check runs in the activation job, so the agent job is skipped with no failed
# step: Hermes #15-#20 read as twenty provider outages and spent the janitor's budget too.
assert "a failed engine secret check is a configuration failure" configuration \
  "$(classify_steps 'Validate CODEX_API_KEY or OPENAI_API_KEY secret')"
if ! bash "${RETRY_DIR}/classify-failure.sh" --fix 'Validate CODEX_API_KEY or OPENAI_API_KEY secret' | grep -qF 'FORGE_API_KEY'; then
  PREFLIGHT_OK=0
  echo "FAIL: the missing-secret fix no longer names FORGE_API_KEY" >&2
fi

# The decision itself, executed with a fake `gh`: a one-minute run that died in the harness sync
# is not retried even with every attempt left, and the same minute dying in the agent step is.
decide_script=$(awk '/^      run: \|$/{body=1; next} body{print substr($0, 9)}' "${RETRY_DIR}/action.yml")
decide_with_failed_step() {
  # $1 fails in the agent job; $2, when given, fails in another job of the run (activation).
  local step="$1" other="${2:-}" bin out
  bin="$(mktemp -d)"; out="$(mktemp)"
  {
    echo '#!/usr/bin/env bash'
    echo 'case "$*" in'
    echo "  *\"/runs/\"*\"/jobs\"*\".steps[]?\"*) [ -z \"${other}\" ] || echo \"${other}\" ;;"
    echo '  *"/runs/"*"/jobs"*) echo "7 2026-01-01T00:00:00Z 2026-01-01T00:01:00Z failure" ;;'
    echo "  *\"/actions/jobs/7 \"*) [ -z \"${step}\" ] || echo \"${step}\" ;;"
    echo '  *) exit 0 ;;'
    echo 'esac'
  } > "${bin}/gh"
  chmod +x "${bin}/gh"
  PATH="${bin}:$PATH" GITHUB_OUTPUT="$out" REPO=o/r RUN_ID=1 ACTION_PATH="$RETRY_DIR" \
    ATTEMPTS=0 PARK_AT=5 UNDER_MINUTES=10 bash -c "$decide_script" >/dev/null 2>&1 || echo "error=true" >> "$out"
  tr '\n' ' ' < "$out"
  rm -rf "$bin" "$out"
}
config_decision=$(decide_with_failed_step 'Sync harness agents and print model routing')
case "$config_decision" in
  *"retry=false "*"cause=configuration "*"failed-step=Sync harness agents and print model routing "*"reason=<!-- agent-configuration --> The run stopped in its preflight step"*) PASS=$((PASS + 1)) ;;
  *) FAIL=$((FAIL + 1)); echo "FAIL: a failed harness sync is not reported as configuration without a retry: ${config_decision}" >&2 ;;
esac
# The agent job skipped, the activation job failed on the secret: configuration, not a short run.
secret_decision=$(decide_with_failed_step '' 'Validate CODEX_API_KEY or OPENAI_API_KEY secret')
case "$secret_decision" in
  *"retry=false "*"cause=configuration "*"failed-step=Validate CODEX_API_KEY or OPENAI_API_KEY secret "*) PASS=$((PASS + 1)) ;;
  *) FAIL=$((FAIL + 1)); echo "FAIL: a missing engine secret in activation is retried as an outage: ${secret_decision}" >&2 ;;
esac
outage_decision=$(decide_with_failed_step 'Execute OpenCode CLI')
case "$outage_decision" in
  *"retry=true "*"cause=short-run "*) PASS=$((PASS + 1)) ;;
  *) FAIL=$((FAIL + 1)); echo "FAIL: a short run that died in the agent step is no longer retried: ${outage_decision}" >&2 ;;
esac

# Every worker that uses the rule reports the configuration failure, keeps the outage wording off
# it, and parks it without `stalled`, which the janitor would retry into the same failure.
for route in refine implement triage apply-review; do
  worker_md="${WORKFLOWS_DIR}/agent-${route}.md"
  [ -f "$worker_md" ] || continue
  if ! grep -qF "steps.decide.outputs.cause == 'configuration'" "$worker_md" ||
     ! grep -qF '${{ steps.decide.outputs.reason }}' "$worker_md"; then
    PREFLIGHT_OK=0
    echo "FAIL: agent-${route} does not report a configuration failure with its step and fix" >&2
  fi
  if ! grep -qF "steps.decide.outputs.cause != 'configuration' && env.STALLED_LABEL" "$worker_md"; then
    PREFLIGHT_OK=0
    echo "FAIL: agent-${route} flags a configuration failure as stalled, so the janitor retries it" >&2
  fi
done
if [ "$PREFLIGHT_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── A stop on the sandbox's network is retried, not parked ───────────────"

# Hermes #145 wrote and verified its tests, then stopped on a DNS failure inside the sandbox and was
# parked for a person as if that were a verdict on the story. The pattern is the worker's own.
IMPL_MD="${WORKFLOWS_DIR}/agent-implement.md"
if [ -f "$IMPL_MD" ]; then
  env_pattern=$(sed -n 's/^  ENVIRONMENT_STOP_PATTERN: "\(.*\)"$/\1/p' "$IMPL_MD")
  env_stop() { if [ -n "$env_pattern" ] && grep -qiE "$env_pattern" <<<"$1"; then echo true; else echo false; fi; }
  assert "a DNS failure in the sandbox is an environment stop" true \
    "$(env_stop 'pnpm is unavailable in this sandbox -- corepack is blocked from the network (EAI_AGAIN registry.npmjs.org)')"
  assert "an unreachable host is an environment stop" true "$(env_stop 'curl: (6) Could not resolve host: api.nuget.org')"
  assert "a gate refusing the change is the agent's verdict" false \
    "$(env_stop 'check-diff fails the test on the test-budget: 262 test lines / budget 40')"
  assert "a story that needs a decision is the agent's verdict" false \
    "$(env_stop 'The issue forbids source changes and the acceptance criteria contradict each other')"
  if grep -qF "steps.reported.outputs.environment == 'true' && env.STALLED_LABEL" "$IMPL_MD" &&
    grep -qF "steps.reported.outputs.incomplete == 'true' && steps.reported.outputs.environment != 'true'" "$IMPL_MD"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: an environment stop in implement is not flagged stalled with its implement label kept" >&2
  fi
fi

echo "── Ways a run ends with nothing ──────────────────────────────────────────"

# A run can end without a pull request in five ways and they need different answers. One sentence
# covered all of them, and three issues in two days said "nothing landed": one agent gave up in a
# minute, one did more work than the run that succeeded the same hour and never asked for a pull
# request, one was told there was nothing to do. Nobody could act on any of them, and the retry
# that followed was right for some and wasted on the rest.
#
# Asserted because collapsing two of these back together is a one-line edit that turns every run
# green again while saying less.
if worker_installed implement; then
  ENDINGS_OK=1
  ENDING_MESSAGES="PUSH_CONFLICT_COMMENT OUTPUT_NOT_APPLIED_COMMENT NOOP_COMMENT PATCH_WITHOUT_REQUEST_COMMENT NO_OUTPUT_COMMENT REPORTED_INCOMPLETE_COMMENT"

  for message in $ENDING_MESSAGES; do
    # Defined once in the env block and printed on exactly one path. Two usages means two
    # branches now say the same thing, which is the collapse this guards.
    if [ "$(count -cF "env.${message}" "$IMPLEMENT_WORKER_MD")" -ne 1 ]; then
      ENDINGS_OK=0
      echo "FAIL: implement should print ${message} on exactly one path" >&2
    fi
  done

  # The sentence that used to cover all five. Its text survives as NO_OUTPUT_COMMENT; the name
  # coming back means the branches were merged again.
  if [ "$(count -cF 'NO_PULL_REQUEST_COMMENT' "$IMPLEMENT_WORKER_MD")" -ne 0 ]; then
    ENDINGS_OK=0
    echo "FAIL: implement still carries NO_PULL_REQUEST_COMMENT, which said the same thing about five different endings" >&2
  fi

  # What tells them apart. Both are the agent job's own outputs, and gh-aw gates on the first
  # itself, so losing them means guessing again.
  for signal in 'needs.agent.outputs.output_types' 'needs.agent.outputs.has_patch'; do
    if [ "$(count -cE "^ *if:.*${signal}" "$IMPLEMENT_WORKER_MD")" -eq 0 ]; then
      ENDINGS_OK=0
      echo "FAIL: implement no longer reads ${signal}, so it cannot tell its no-pull-request endings apart" >&2
    fi
  done

  # `!x == 'true'` parses as `(!x) == 'true'` in a GitHub expression, which compares a boolean to
  # a string and is always false. Written wrong here first, and it would have made the
  # produced-nothing branch unreachable while every other branch still looked right.
  if [ "$(count -cF "!needs.agent.outputs.has_patch ==" "$IMPLEMENT_WORKER_MD")" -ne 0 ]; then
    ENDINGS_OK=0
    echo "FAIL: implement negates has_patch as \`!x == 'true'\`, which binds as \`(!x) == 'true'\` and never matches; use != 'true'" >&2
  fi

  # A bot that reported nothing to do made a decision. The janitor retries a stalled issue, and
  # re-running it produces the same answer, so this one path must not be flagged.
  noop_block=$(awk "/name: Say there was nothing to do/{found=1} found{print} found && /View this workflow run/{exit}" "$IMPLEMENT_WORKER_MD")
  if [ -n "$noop_block" ] && printf '%s' "$noop_block" | grep -qF 'STALLED_LABEL'; then
    ENDINGS_OK=0
    echo "FAIL: implement flags a deliberate noop as stalled, so the janitor will retry a decision until it runs out of attempts" >&2
  fi

  # The agent stopping with `report_incomplete` is a verdict with a reason (#517). The reason goes
  # on the issue, the issue is parked for a person without `stalled`, and neither the empty-run
  # retry nor the produced-nothing message fires for it.
  reported_block=$(awk "/name: Say why the agent stopped/{found=1} found{print} found && /View this workflow run/{exit}" "$IMPLEMENT_WORKER_MD")
  # The one exception is a stop on the sandbox's network, which is flagged stalled only through
  # its own condition; the lines that carry it are left out of this check.
  park_block=$(awk "/name: Park an issue the agent stopped on/{found=1; print; next} found && /- name:/{exit} found{print}" "$IMPLEMENT_WORKER_MD" |
    grep -vF "steps.reported.outputs.environment == 'true' && env.STALLED_LABEL")
  if [ -z "$reported_block" ] || ! printf '%s' "$reported_block" | grep -qF 'steps.reported.outputs.reason'; then
    ENDINGS_OK=0
    echo "FAIL: implement does not post the reason the agent gave with report_incomplete" >&2
  fi
  if [ -z "$park_block" ] || printf '%s\n%s' "$park_block" "$reported_block" | grep -qF 'STALLED_LABEL'; then
    ENDINGS_OK=0
    echo "FAIL: implement must park a report_incomplete run for review without flagging it stalled" >&2
  fi
  for step in 'Decide whether an empty run is worth repeating' 'Flag a run that produced nothing' 'Say the run produced nothing'; do
    if ! awk -v s="name: ${step}" 'index($0, s){f=1; next} f && /^ *if:/{print; exit}' "$IMPLEMENT_WORKER_MD" \
      | grep -qF "steps.reported.outputs.incomplete != 'true'"; then
      ENDINGS_OK=0
      echo "FAIL: implement's '${step}' does not exclude a run the agent reported incomplete" >&2
    fi
  done
  # The reason reader itself, run against the shapes it must tell apart.
  reason_script=$(awk '/name: Read the reason the agent gave for stopping/{f=1} f&&/run: \|/{r=1;next} r&&/- name:/{exit} r{sub(/^          /,"");print}' "$IMPLEMENT_WORKER_MD")
  reason_dir=$(mktemp -d)
  printf '%s\n' '{"items":[{"type":"report_incomplete","reason":"Agent planner-sub cannot run as a subagent.\nStopping as the contract says."}]}' > "$reason_dir/incomplete.json"
  printf '%s\n' '{"items":[{"type":"missing_tool","tool":"x"}]}' > "$reason_dir/other.json"
  : > "$reason_dir/out-incomplete"; : > "$reason_dir/out-other"; : > "$reason_dir/out-none"
  GITHUB_OUTPUT="$reason_dir/out-incomplete" OUTPUT_FILE="$reason_dir/incomplete.json" bash -c "$reason_script" >/dev/null 2>&1 || true
  GITHUB_OUTPUT="$reason_dir/out-other" OUTPUT_FILE="$reason_dir/other.json" bash -c "$reason_script" >/dev/null 2>&1 || true
  GITHUB_OUTPUT="$reason_dir/out-none" OUTPUT_FILE="" bash -c "$reason_script" >/dev/null 2>&1 || true
  if ! grep -qx 'incomplete=true' "$reason_dir/out-incomplete" \
    || ! grep -qxF '> Agent planner-sub cannot run as a subagent.' "$reason_dir/out-incomplete" \
    || ! grep -qxF '> Stopping as the contract says.' "$reason_dir/out-incomplete" \
    || ! grep -qx 'incomplete=false' "$reason_dir/out-other" \
    || ! grep -qx 'incomplete=false' "$reason_dir/out-none"; then
    ENDINGS_OK=0
    echo "FAIL: implement's report_incomplete reader does not quote the agent's reason, or fires on a run that did not report incomplete" >&2
  fi
  rm -rf "$reason_dir"

  # The usage artifact carrying the token counts is uploaded by gh-aw's conclusion job, and that
  # job already depends on conclude. Naming it is a cycle and the worker stops compiling.
  if [ "$(count -cE "^ *needs:.*conclusion" "$IMPLEMENT_WORKER_MD")" -ne 0 ]; then
    ENDINGS_OK=0
    echo "FAIL: implement depends on the conclusion job, which depends on conclude; that cycle does not compile" >&2
  fi

  if [ "$ENDINGS_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

echo "── Refine size gate ──────────────────────────────────────────────────────"

# Refine had a size-gate + refusal job that skipped in the happy path, and gh-aw adds every
# custom job to the agent's needs, so a skip-poisoned implicit success() killed the agent
# in 0s (Pliny-Bot #320-322). The size gate was removed at 1.15.0 (the split mechanism
# bounds the output, and gating refine on input size while implement accepts any size
# mis-routed real specs like Bots #1357). Two claims from that era still hold and are
# asserted below:
#
#   1. the agent's top-level gate still carries !failure(): still_open and eligibility skip
#      when refinement should not run (issue closed, parked for review), and without
#      !failure() a skipped need would poison the implicit success() and skip the agent
#   2. the split floor: a split child carries a whole stack's machinery, so a 1- or 2-point
#      slice is a fragment and must be folded into a sibling
if worker_installed refine; then
  REFINE_OK=1
  REFINE_WORKER_MD="${WORKFLOWS_DIR}/agent-refine.md"

  # The top-level if: starts at column 0 -- job-level ifs: are indented -- so anchor on that,
  # not on the prose comment above it. It must end with !failure(): still_open and eligibility
  # skip in the not-eligible case, and an implicit success() would short-circuit the agent.
  top_level_if="$(sed -n 's/^if: //p' "$REFINE_WORKER_MD" | head -1)"
  if [[ "$top_level_if" != *'!failure()' ]]; then
    REFINE_OK=0
    echo "FAIL: refine gates the agent without !failure(); a skipped still_open/eligibility poisons the implicit success() and skips the agent on every closed-or-reviewed issue" >&2
  fi

  # The size gate is gone, so there must be no size_guard job and no refuse_big_issue job
  # left behind (a leftover job compiles into the agent's needs and re-introduces the
  # skip-poison the removal was meant to end).
  if grep -qE '^  (size_guard|refuse_big_issue):' "$REFINE_WORKER_MD"; then
    REFINE_OK=0
    echo "FAIL: refine still carries a size_guard or refuse_big_issue job; the size gate was removed at 1.15.0" >&2
  fi

  # The split floor: a split child carries a whole stack's machinery (issue, feature branch,
  # PR into the branch), so a 1- or 2-point slice is a fragment and must be folded into a
  # sibling instead. The floor must be pinned through the env var the prompt interpolates,
  # so a consumer cannot lower it below 3 without editing the worker.
  if ! grep -qF 'MIN_CHILD_POINTS: "3"' "$REFINE_WORKER_MD" \
    || ! grep -qF 'child estimated below ${{ env.MIN_CHILD_POINTS }}' "$REFINE_WORKER_MD"; then
    REFINE_OK=0
    echo "FAIL: refine allows split children below 3 points; the floor must stay interpolated from MIN_CHILD_POINTS" >&2
  fi

  if [ "$REFINE_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

# The safeoutputs bridge reads its JSON from stdin only for `tool .`. Any --flag on the line makes
# it skip stdin and send just the flags (seen on Odyssey #200: 20 bytes, no body, "success", the
# update_issue allowance spent three times). The refine prompt must therefore show the correct
# calls with every parameter inside the JSON and no flags, and may name a flagged call only as
# the wrong one.
if worker_installed refine; then
  REFINE_WORKER_MD="${WORKFLOWS_DIR}/agent-refine.md"
  correct_calls="$(awk '/Correct:$/{found=1; next} /Wrong \(stdin never read/{found=0} found' "$REFINE_WORKER_MD")"
  if [ -z "$correct_calls" ] \
    || printf '%s' "$correct_calls" | grep -qE 'safeoutputs [a-z_]+ +--'; then
    FAIL=$((FAIL + 1))
    echo "FAIL: refine's correct safeoutputs examples are missing or pass a --flag, which makes the bridge skip stdin and drop the body" >&2
  else
    PASS=$((PASS + 1))
  fi
fi
# The implement prompt used to say the safe-output tools are called as `safeoutputs/<tool>(...)`, an
# MCP function call. The sandbox mounts them as a shell program on PATH instead, and the agent works
# through an `execute` tool whose `tools` object does not hold them, so it searched there, found
# nothing and ended Pliny-Bot #694 after seventy-eight minutes and sixteen commits with no pull
# request. The prompt must show the shell form the refine prompt already uses.
if worker_installed implement; then
  IMPLEMENT_SO_MD="${WORKFLOWS_DIR}/agent-implement.md"
  if grep -qF "safeoutputs create_pull_request ." "$IMPLEMENT_SO_MD"     && grep -qF "safeoutputs report_incomplete ." "$IMPLEMENT_SO_MD"     && ! grep -qF "safeoutputs/create_pull_request(" "$IMPLEMENT_SO_MD"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the implement prompt does not show the safe-output tools as shell commands on PATH; an agent that looks for them in the execute tool ends the run with nothing" >&2
  fi
fi
# The implement run is not interactive, so a turn that ends in text ends the run. Pliny-Bot #750 moved
# `pnpm verify` to the background, said it would be resumed with the result and stopped: eight commits,
# no pull request. The prompt must forbid backgrounding and waiting, and name the remedy.
if worker_installed implement; then
  IMPLEMENT_FG_MD="${WORKFLOWS_DIR}/agent-implement.md"
  if grep -qF "Run every command in the foreground and wait for it in the same turn" "$IMPLEMENT_FG_MD"     && grep -qF "never end a turn to wait for it" "$IMPLEMENT_FG_MD"     && grep -qF "timeout" "$IMPLEMENT_FG_MD"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the implement prompt does not forbid running commands in the background and ending the turn to wait for them" >&2
  fi
fi
# The bash tool moves any command past its timeout to the background and says so. Pliny-Bot #774 took
# that for an end, wrote "I'll wait for the verify command" and stopped after sixty-seven minutes. The
# prompt must say that the message is not the end and to poll with tool calls.
if worker_installed implement; then
  if grep -qF 'answers "moved to the background"' "${WORKFLOWS_DIR}/agent-implement.md"     && grep -qF "sleep 40; tail -n 15" "${WORKFLOWS_DIR}/agent-implement.md"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the implement prompt does not tell the agent to keep polling when bash moves a command to the background" >&2
  fi
fi
# Every worker is told that a turn ending in text ends the run. The Pliny-Bot merge gate said "I'll read
# the required context files first." and exited cleanly after twenty-three seconds, twice on one head.
PLATFORM_DEFAULTS_MD="${WORKFLOWS_DIR}/shared/platform-defaults.md"
if [ -f "$PLATFORM_DEFAULTS_MD" ]; then
  if grep -qF "A turn that ends with text and no tool call ends the whole run" "$PLATFORM_DEFAULTS_MD"     && grep -qF "every message you write carries a tool call" "$PLATFORM_DEFAULTS_MD"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the shared worker defaults do not say that a text-only turn ends the run" >&2
  fi
fi
# A gate agent that produced no output at all quit; it did not write a report the validator refused.
# It gets the machine budget, not the two-strike human-review of an unusable report.
if worker_installed merge-gate; then
  if grep -qF 'OUTPUT_EMPTY: ${{ needs.validate_output.outputs.empty }}' "${WORKFLOWS_DIR}/agent-merge-gate.md"     && grep -qF '[ "${OUTPUT_EMPTY:-false}" != true ]' "${WORKFLOWS_DIR}/agent-merge-gate.md"     && grep -qF 'echo "empty=' "${HERE}/../validate-merge-gate-output/action.yml"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: a gate agent that produced nothing is sent to a person instead of being retried" >&2
  fi
fi
# A cancelled agent job is work taken back, not an outage: no retry, no stalled flag. Pliny-Bot #816 was
# cancelled by hand, re-dispatched as "a provider outage" and parked as stalled.
DECIDE_YML="${HERE}/../decide-agent-retry/action.yml"
if [ -f "$DECIDE_YML" ] && grep -qF 'cause=cancelled' "$DECIDE_YML"   && grep -qF "steps.decide.outputs.cause != 'cancelled'" "${WORKFLOWS_DIR}/agent-refine.md"   && grep -qF "steps.decide.outputs.cause != 'cancelled'" "${WORKFLOWS_DIR}/agent-implement.md"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: a cancelled agent run is retried or parked as stalled" >&2
fi
# No prompt rule stopped the model ending a turn in text; the compiled engine command continues the
# session when no safe output exists. Pliny-Bot #771 passed verify and exited with nothing delivered.
# In a consumer the engine definition sits under .github/workflows/shared/ and the script at
# the repository root. The nudge lives in the definition's harness: after a clean exit with
# no safe output, the same session (`--session <id>`) is continued, twice at most.
ENGINE_MD="${HERE}/../../workflows/shared/opencode.md"
  [ -f "$ENGINE_MD" ] || ENGINE_MD="${HERE}/../../../.github/workflows/shared/opencode.md"
  if [ -f "$ENGINE_MD" ] && grep -qF 'args: [...commandArgs, "--session", sessionID]' "$ENGINE_MD" && grep -qF 'No safe output yet, continuing the session' "$ENGINE_MD" && grep -qF 'const nudgeMessage' "$ENGINE_MD"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the compiled engine command does not continue a session that delivered nothing" >&2
  fi
# A patch the base moved under is rebased and opened as a pull request before anyone is asked: Pliny-Bot
# #787 and #794 sat as issues until rebased by hand. The rescue must run before the pull request steps,
# and the push-failure flags must stay quiet when it worked.
IMPL_MD="${WORKFLOWS_DIR}/agent-implement.md"
if worker_installed implement; then
  if grep -qF 'uses: ./.github/actions/rebase-stale-patch' "$IMPL_MD"     && grep -qF "steps.rescue.outputs.rescued == 'true'" "$IMPL_MD"     && grep -qF "&& steps.rescue.outputs.rescued != 'true'" "$IMPL_MD"     && [ -f "${HERE}/../rebase-stale-patch/rebase-stale-patch.sh" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: implement does not rebase a patch its base moved under before parking it" >&2
  fi
fi
# A run refused only the pull request (Actions may not create pull requests) or whose agent job
# died after publishing still has an outcome: it concludes, the rescue opens the pull request from
# the branch gh-aw pushed, and `incomplete` does not re-run the work. A consumer implemented one
# issue three times and filed a fallback issue each time.
if worker_installed implement; then
  conclude_job=$(sed -n '/^  conclude:$/,/^  incomplete:$/p' "$IMPL_MD")
  incomplete_job=$(sed -n '/^  incomplete:$/,/^  agent:$/p' "$IMPL_MD")
  if grep -qF "contains(needs.agent.outputs.output_types, 'create_pull_request')" <<<"$(sed -n '1,/runs-on/p' <<<"$conclude_job")" \
    && grep -qF "!(" <<<"$incomplete_job" \
    && grep -qF 'refs/heads/${branch}-*' "${HERE}/../rebase-stale-patch/rebase-stale-patch.sh" \
    && grep -qF 'rescue-pushed' "${HERE}/../rebase-stale-patch/rebase-stale-patch.sh"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: implement does not open the pull request a run pushed but was refused, or retries a run that published one" >&2
  fi
fi
# The train asks apply-review once per change request: the dispatched run's title names the pull
# request, and the train looks for it before dispatching again.
if grep -qF "format('Agent: Apply Review - PR #{0}', inputs.pr-number)" "$ROUTER_YML" \
  && grep -qF 'Agent: Apply Review - PR #$pr' "${HERE}/../merge-train/merge-train.sh"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the train can dispatch apply-review again while one for the same pull request waits" >&2
fi
# The comment that carries apply-review's outcome reaches the pull request even without item_number.
if worker_installed apply-review; then
  if grep -qF 'comment-number: ${{ inputs.pr-number }}' "${WORKFLOWS_DIR}/agent-apply-review.md" \
    && grep -qF 'default-number: ${{ inputs.comment-number }}' "${HERE}/../apply-agent-output/action.yml" \
    && grep -qF 'process.env.DEFAULT_NUMBER' "${HERE}/../apply-agent-comments/action.yml"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: apply-review drops an outcome comment that has no item_number" >&2
  fi
fi
# The digest names the two things nobody else repairs or reports: a stack root that conflicts with
# its base (the hand merge the train cannot do), and the pull requests the review timer merged.
if [ -f "${HERE}/../housekeeping/action.yml" ]; then
  if grep -qF "'stack-root-conflict'" "${HERE}/../housekeeping/action.yml" \
    && grep -qF "mergeable_state === 'dirty'" "${HERE}/../housekeeping/action.yml" \
    && grep -qF "Merged on the review timer" "${HERE}/../housekeeping/action.yml"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the digest misses conflicting stack roots or the merges the review timer made" >&2
  fi
fi
# Evidence never commits onto a feature branch: that branch is a stack root's head, and a
# [skip ci] commit there leaves the root without its required check.
if [ -f "${WORKFLOWS_DIR}/evidence.yml" ]; then
  if grep -qF '[ "$BRANCH" != "$DEFAULT_BRANCH" ]' "${WORKFLOWS_DIR}/evidence.yml"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: evidence commits screenshots onto a feature branch, which strands its root pull request" >&2
  fi
fi
# Apply-review and the merge gate apply what the agent published even when its job ended red after
# writing it, as implement does: a consumer lost a reviewer-requested fix to a skipped conclude.
for worker in apply-review merge-gate; do
  if worker_installed "$worker"; then
    md="${WORKFLOWS_DIR}/agent-${worker}.md"
    validate_job=$(sed -n '/^  validate_output:$/,/^    runs-on:/p' "$md")
    if grep -qF "needs.agent.outputs.output_types != ''" <<<"$validate_job" \
      && ! grep -qF "needs.agent.result == 'success' &&" <<<"$(sed -n '/^  conclude:$/,/^    runs-on:/p' "$md")"; then
      PASS=$((PASS + 1))
    else
      FAIL=$((FAIL + 1))
      echo "FAIL: ${worker} drops output the agent published when its job ended red" >&2
    fi
  fi
done
# A gate that handed the pull request back before its agent ran is not a silent gate: the train
# counts only gate runs whose agent job ran, or an approved green pull request waits forever.
if grep -qF 'endswith("/ agent")' "${HERE}/../merge-train/merge-train.sh" \
  && grep -qF 'test("/ (pre_)?activation$")' "${HERE}/../merge-train/merge-train.sh"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the train counts a gate that handed the pull request back as a gate that did nothing, or ignores a gate whose activation failed" >&2
fi
# A stack child the train lands is closed by the train: GitHub only closes on the default branch,
# and an open finished child keeps its root from ever being gated.
if grep -qF 'close_landed_child "$linked_issue"' "${HERE}/../merge-train/merge-train.sh" \
  && grep -qF '"$base_ref" != "$DEFAULT_BRANCH"' "${HERE}/../merge-train/merge-train.sh"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the train lands a stack child without closing its issue, so the root waits forever" >&2
fi
# Housekeeping sends back an implement issue that nothing will ever pick up (no run, no hold, no
# pull request, no open blocker), once a day at most.
if grep -qF "ORPHAN_MARKER = '<!-- housekeeping-orphan -->'" "${HERE}/../housekeeping/action.yml" \
  && grep -qF "liveRunTitles" "${HERE}/../housekeeping/action.yml"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: housekeeping leaves an implement issue nothing will pick up waiting forever" >&2
fi
# The three writing workers count safe_outputs' published items as an outcome too: the agent job's
# output_types can be empty when it dies late, and the published work was then dropped.
for worker in implement apply-review merge-gate; do
  if worker_installed "$worker" && ! grep -qF "needs.safe_outputs.outputs.process_safe_outputs_items_succeeded != '0')" "${WORKFLOWS_DIR}/agent-${worker}.md"; then
    FAIL=$((FAIL + 1))
    echo "FAIL: ${worker} ignores safe_outputs' published items when the agent job ended red" >&2
  else
    PASS=$((PASS + 1))
  fi
done
# Housekeeping never re-implements an issue whose work exists: an open pull request parks it as
# pr-pending, and a pushed branch with no pull request gets one.
if [ -f "${HERE}/../housekeeping/action.yml" ]; then
  if grep -qF "already closes it" "${HERE}/../housekeeping/action.yml" \
    && grep -qF "github.rest.pulls.create" "${HERE}/../housekeeping/action.yml" \
    && grep -qF "neverProposed" "${HERE}/../housekeeping/action.yml"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: housekeeping retries implement for an issue that already has a pull request or a pushed branch" >&2
  fi
fi
# The subagent monitor never sees a CI child finish and denies every spawn after the cap.
if grep -qF 'for plugin in pc-system-reminders pc-subagent-monitor' "${WORKFLOWS_DIR}/shared/opencode-ci.md"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the CI setup must remove pc-subagent-monitor in CI" >&2
fi
# a published pull request is never flagged stalled, whatever the agent job's own result.
if grep -A8 '^  incomplete:' "$IMPLEMENT_WORKER_MD" | grep -qF "needs.safe_outputs.outputs.created_pr_number == ''"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: implement flags an issue stalled next to the pull request it just opened" >&2
fi
# A date the train cannot parse must not read as "main has been red since 1970".
if grep -qF 'Could not read when $base_ref went red' "${HERE}/../merge-train/merge-train.sh"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the merge train treats an unparsable red-since date as an endless red main" >&2
fi
# Every merge gate agent used to share one group, so a merging gate waited behind repairs.
if grep -qF 'gh-aw-opencode-agent-merge-gate-${{ inputs.pr-number }}' "${WORKFLOWS_DIR}/agent-merge-gate.md"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: merge gate agents share one repository-wide concurrency group" >&2
fi
# The gate acts only on the commit it assessed, on a pull request that is still open. Bots #1798,
# #1801 and #1832 and Odyssey #591 got labels and verdicts after their authors pushed or merged.
gate_md="${WORKFLOWS_DIR}/agent-merge-gate.md"
if grep -qF 'head_sha: ${{ steps.subject.outputs.head-sha }}' "$gate_md" \
  && grep -qF 'echo "head-sha=$(jq -r '"'"'.headRefOid'"'"' <<<"$pr")"' "${HERE}/../identify-gate-subject/action.yml" \
  && grep -qE '^  still_current:$' "$gate_md" && grep -qE '^  superseded:$' "$gate_md" \
  && grep -qF 'needs: [activation, subject, protected_changes, agent, safe_outputs, validate_output, still_current]' "$gate_md" \
  && [ "$(grep -cF "needs.still_current.outputs.current != 'false'" "$gate_md")" -ge 2 ] \
  && grep -qF "needs.still_current.outputs.current == 'false'" "$gate_md" \
  && grep -qF 'ASSESSED: ${{ needs.subject.outputs.head_sha }}' "$gate_md"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the merge gate must drop its verdict when the pull request closed or moved, and land only the commit it assessed" >&2
fi
# A run that dropped its verdict is not a silent gate, or the author's next head would be stranded.
if grep -qF '(^|/ )superseded$' "${HERE}/../merge-train/merge-train.sh"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the merge train counts a gate run that dropped its verdict as a silent gate" >&2
fi
# A stranded pull request is listed as stranded, not as a remediation in progress.
if grep -qF "kind: 'pr-stranded'" "${HERE}/../housekeeping/action.yml" \
  && grep -qF '<!-- merge-train-stranded -->' "${HERE}/../merge-train/merge-train.sh"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the digest does not list pull requests the merge train stranded" >&2
fi
# The gate resolves conflicts by taking hunks apart, not by keeping one side or both.
if grep -qF 'A conflict is not always two additions.' "${WORKFLOWS_DIR}/agent-merge-gate.md"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the merge gate prompt must say a conflict is not always two additions" >&2
fi
# a held stack child whose blockers all closed is sent back through the router by the janitor.
if grep -qF 'releasing a held child, every blocker is closed' "${HERE}/../housekeeping/action.yml"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the janitor does not release a held child whose blockers all closed" >&2
fi
# the train reads failing jobs from the Actions API, not from check runs its App cannot read.
if grep -qF 'ci_failed_jobs()' "${HERE}/../merge-train/merge-train.sh" && ! grep -qF 'check-runs?per_page=100' "${HERE}/../merge-train/merge-train.sh"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the merge train compares failures through check runs its App cannot read" >&2
fi
# the gate measures check-diff against the branch the pull request merges into, not the default branch.
if grep -qF "needs.subject.outputs.pr_base || github.event.repository.default_branch" "${WORKFLOWS_DIR}/agent-merge-gate.md"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the gate measures a stack child's comments and tests against the default branch" >&2
fi
# Tiered CI: the train deepens a light green run instead of gating it, and never gates a light run.
if grep -qF 'move=deepen' "${HERE}/../merge-train/merge-train.sh" &&
  grep -qF 'deepen_ci "$pr" "${ci_run_id:-}"' "${HERE}/../merge-train/merge-train.sh" &&
  grep -qF "ci-depth-tiered: \${{ vars.CI_DEPTH_TIERED || 'false' }}" "$BELT_WF_YML"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the merge train does not ask for the full CI before gating a light run" >&2
fi
# The implement agent tests only what it changed; the repository's CI runs the full suite.
if grep -qF 'Test only what you changed; CI tests the rest.' "${WORKFLOWS_DIR}/agent-implement.md"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: implement tests only what it changed is missing from the prompt" >&2
fi
# A conflicting pull request is gated on its carried verdict: CI cannot run on a head with no merge ref.
if grep -qF '[ "$conflicting" != CONFLICTING ]' "${HERE}/../identify-gate-subject/action.yml"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the gate waits for CI on a conflicting pull request, which never gets a run" >&2
fi
# Merge queue: the train hands the queue what it can, repairs what the queue ejects, and the gate lands
# through the queue when the base branch has one.
if grep -qF 'queue_ejection_run' "${HERE}/../merge-train/merge-train.sh" &&
  grep -qF "merge-queue: \${{ vars.MERGE_QUEUE || 'false' }}" "$BELT_WF_YML" &&
  grep -qF 'enqueuePullRequest' "${HERE}/../land-pull-request/land-pull-request.sh" &&
  grep -qF 'uses: ./.github/actions/land-pull-request' "${WORKFLOWS_DIR}/agent-merge-gate.md"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the merge queue path is incomplete" >&2
fi
# An empty AGENT_TIER_MODEL must remove an override a reused runner kept from an earlier job.
if grep -qF 'rm -f .opencode/harness.user.json' "${WORKFLOWS_DIR}/shared/opencode-ci.md"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: a stale harness.user.json on a reused runner keeps every tier pinned" >&2
fi
# A stack whose last child closed outside the router is announced by housekeeping, or its root waits.
if grep -qF "announcing the finished stack" "${HERE}/../housekeeping/action.yml"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: housekeeping does not announce a stack whose children all closed outside the router" >&2
fi
# The router announces a finished stack when the last child lands, not only when the root's CI
# happens to be green at that instant: the landing pushes to the root, so its CI is usually still
# running, and an unannounced root is held by the gate whatever its verdict (Odyssey #332).
if grep -qF 'not green/mergeable yet' "${WORKFLOWS_DIR}/work-router.yml"; then
  FAIL=$((FAIL + 1))
  echo "FAIL: the stack-complete announcement waits for the root's CI, and nothing re-announces it" >&2
else
  PASS=$((PASS + 1))
fi
# Children of one stack build one at a time: every releaser lets one child go per feature, and the
# router holds a child while a sibling's pull request is open on the feature branch (Odyssey
# feat/323 built three children side by side and two landed conflicting).
ONE_AT_A_TIME_OK=1
grep -qF 'The next landing releases the next one."' "$PLUMBING_WF_YML" ||
  { ONE_AT_A_TIME_OK=0; echo "FAIL: land-stack-child releases every free sibling at once" >&2; }
# shellcheck disable=SC2015
grep -qF 'echo "Released #$child of feature #$feature."' "$PLUMBING_WF_YML" &&
  grep -A1 -F 'echo "Released #$child of feature #$feature."' "$PLUMBING_WF_YML" | grep -qE '^\s+break$' ||
  { ONE_AT_A_TIME_OK=0; echo "FAIL: stack-landed releases every free child of the next feature at once" >&2; }
grep -qF -- '--base "$STACK_BRANCH" --limit 100 --json number,body' "${WORKFLOWS_DIR}/work-router.yml" ||
  { ONE_AT_A_TIME_OK=0; echo "FAIL: check-stack-branch dispatches a child while a sibling's pull request is open" >&2; }
grep -qF 'releasedFeatures' "${HERE}/../housekeeping/action.yml" ||
  { ONE_AT_A_TIME_OK=0; echo "FAIL: housekeeping releases several children of one feature in a sweep" >&2; }
if [ "$ONE_AT_A_TIME_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
# A repository variable AGENTIC_WORKFLOWS_DISABLED turns everything off: the router's two root jobs
# (every other job needs one of them) and every workflow with a trigger of its own.
OFF_OK=1
for job in authorize classify; do
  sed -n "/^  ${job}:\$/,/^    runs-on:/p" "${WORKFLOWS_DIR}/work-router.yml" | grep -qF "if: vars.AGENTIC_WORKFLOWS_DISABLED == ''" ||
    { OFF_OK=0; echo "FAIL: the router's ${job} job ignores AGENTIC_WORKFLOWS_DISABLED" >&2; }
done
for f in "${WORKFLOWS_DIR}/authorize-bot-work.yml" "${WORKFLOWS_DIR}/release-tag.yml" "${WORKFLOWS_DIR}/release-to-production.yml"; do
  [ -f "$f" ] || continue
  grep -qF "vars.AGENTIC_WORKFLOWS_DISABLED == ''" "$f" ||
    { OFF_OK=0; echo "FAIL: $(basename "$f") ignores AGENTIC_WORKFLOWS_DISABLED" >&2; }
done
if [ "$OFF_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
# A stack child runs the feature branch's copy of the workflows, so the router brings the default
# branch in before it dispatches one.
if grep -qF 'bring $DEFAULT_BRANCH into $STACK_BRANCH before a child runs' "${WORKFLOWS_DIR}/work-router.yml"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: stack children run the feature branch's stale workflows" >&2
fi
# A stack root merges itself once every child has landed, through the same gate as any pull request.
# The people it still stops are the gate's own: a blast radius over the limit, a protected path, a
# finding. The gate must read the router's completion announcement, and the train must give the root
# one more run after it.
GATE_MD="${WORKFLOWS_DIR}/agent-merge-gate.md"
TRAIN_SH="${HERE}/../merge-train/merge-train.sh"
if worker_installed merge-gate && [ -f "$TRAIN_SH" ]; then
  if grep -qF 'root_complete=$root_complete' "$GATE_MD"     && grep -qF "needs.subject.outputs.root_complete == 'true'" "$GATE_MD"     && grep -qF 'STACK_ROOT_AUTOMERGE:' "$GATE_MD"     && grep -qF 'STACK_ROOT_READY' "$TRAIN_SH"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: a completed stack root is not merged by the gate and re-run by the train" >&2
  fi
fi
# The merge train wakes on a finished CI run only. Pliny-Bot had four green pull requests wait an hour
# because a repair gate dispatched for red CI kept them marked as having a gate, and nothing called the
# train again once it was cancelled. The hourly sweep is now a heartbeat, and a repair gate whose CI has
# turned green is cancelled by the train itself.
HK_YML="${HERE}/../housekeeping/action.yml"
# The slow lane: a configuration park and a spent retry budget used to be permanent (Hermes #15-#20
# sat three weeks after their missing secret was set). The marker the retry rule writes is the one
# housekeeping reads, the try stays outside the budget, and the belt's knobs reach the action.
HK_WF_YML="${WORKFLOWS_DIR}/agentics-housekeeping.yml"
if [ -f "$HK_YML" ] && [ -f "$HK_WF_YML" ]; then
  if grep -qF "CONFIG_MARKER = '<!-- agent-configuration -->'" "$HK_YML" &&
    grep -qF '<!-- agent-configuration -->' "${HERE}/../decide-agent-retry/action.yml" &&
    grep -qF "SLOW_MARKER = '<!-- housekeeping-slow-retry -->'" "$HK_YML" &&
    ! grep -qF 'SLOW_MARKER = '"'"'<!-- housekeeping-retry' "$HK_YML" &&
    grep -qF 'config-retry-hours: ${{ env.HOUSEKEEPING_CONFIG_RETRY_HOURS }}' "$HK_WF_YML" &&
    grep -qF 'slow-retry-days: ${{ env.HOUSEKEEPING_SLOW_RETRY_DAYS }}' "$HK_WF_YML" &&
    grep -qF 'slow-retries-per-sweep: ${{ env.HOUSEKEEPING_SLOW_RETRIES_PER_SWEEP }}' "$HK_WF_YML"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: housekeeping no longer retries configuration parks and spent budgets in the slow lane" >&2
  fi
fi
# Leftovers nobody acts on: a fallback issue whose story closed (Odyssey #646, #653), an unattended
# report kept open for ever, a no-op tracker issue (Numa #887), a refused Azure login reported only
# as a red run (Numa, Bots), and a digest rewritten in place that notifies nobody.
APP_ERRORS_YML="${HERE}/../../templates/agentics/agentics-app-errors.yml"
if [ -f "$HK_YML" ] && [ -f "$HK_WF_YML" ]; then
  LEFT_OK=1
  grep -qF "closing a fallback issue, its story" "$HK_YML" || { LEFT_OK=0; echo "FAIL: housekeeping no longer closes a fallback issue whose story is closed" >&2; }
  if ! grep -qF "<!-- unattended-report:" "$HK_YML" || ! grep -qF 'report-close-days: ${{ env.HOUSEKEEPING_REPORT_CLOSE_DAYS }}' "$HK_WF_YML"; then
    LEFT_OK=0; echo "FAIL: housekeeping no longer closes old unattended reports, or the knob does not reach it" >&2
  fi
  if ! grep -qF 'digest-notify: ${{ env.HOUSEKEEPING_DIGEST_NOTIFY }}' "$HK_WF_YML" || ! grep -qF 'new item(s) need a person' "$HK_YML"; then
    LEFT_OK=0; echo "FAIL: the digest no longer mentions the people in HOUSEKEEPING_DIGEST_NOTIFY when it gains items" >&2
  fi
  if [ "$(sed -n '/^safe-outputs:/,/^---/p' "${WORKFLOWS_DIR}/shared/platform-defaults.md" | grep -c 'report-as-issue: false')" != 1 ]; then
    LEFT_OK=0; echo "FAIL: shared/platform-defaults.md no longer turns off gh-aw's no-op tracker issue" >&2
  fi
  # A worker with a noop block of its own replaces the shared one, so it must restate the opt-out.
  for worker_md in "${WORKFLOWS_DIR}"/agent-*.md; do
    if sed -n '/^safe-outputs:/,/^[a-z]/p' "$worker_md" | grep -qE '^  noop:' &&
      ! sed -n '/^safe-outputs:/,/^[a-z]/p' "$worker_md" | grep -qF 'report-as-issue: false'; then
      LEFT_OK=0; echo "FAIL: $(basename "$worker_md") declares its own noop block without report-as-issue: false" >&2
    fi
  done
  if [ -f "$APP_ERRORS_YML" ]; then
    if ! grep -qF '<!-- app-errors-login -->' "$APP_ERRORS_YML" || ! grep -qF "steps.login.outcome == 'success'" "$APP_ERRORS_YML" ||
      [ "$(awk '/name: Azure login \(OIDC\)/{f=1} f&&/continue-on-error: true/{print "yes"; exit} f&&/uses:/{exit}' "$APP_ERRORS_YML")" != yes ]; then
      LEFT_OK=0; echo "FAIL: a refused Azure login fails App Errors instead of being reported once and skipped" >&2
    fi
  fi
  if [ "$LEFT_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  # The number the loops exist to raise: closed stories that needed nobody after their first hour.
  # A machine's `review` counts as needing a person, and the machine's own records are left out.
  if grep -qF 'autonomySection()' "$HK_YML" && grep -qF "event.label?.name === 'review'" "$HK_YML" &&
    grep -qF "closed.state_reason !== 'completed'" "$HK_YML" && grep -qF 'AUTONOMY_LIMIT' "$HK_YML"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the digest no longer reports how many closed stories needed nobody" >&2
  fi
fi
TRAIN_SH_HB="${HERE}/../merge-train/merge-train.sh"
if [ -f "$HK_YML" ] && [ -f "$TRAIN_SH_HB" ]; then
  if grep -qF "operation: 'merge-train'" "$HK_YML"     && grep -qF "createWorkflowDispatch" "$HK_YML"     && grep -qF "its CI is green" "$TRAIN_SH_HB"     && grep -qF 'live_titles=$(printf' "$TRAIN_SH_HB"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the merge train has no heartbeat from housekeeping, or does not cancel a repair gate whose CI turned green" >&2
  fi
fi
# The implement queue was the issue's key modulo the number of queues, so three independent issues whose
# numbers were multiples of three (Pliny-Bot #726, #750 and #694 under #690) shared queue zero and ran in
# series behind a three-hour run. The queue is now the key's place among the keys of the issues waiting for
# an implement, and the children of one refine still share a key.
if grep -qF "implement-queue-" "$ROUTER_YML" 2>/dev/null; then
  if grep -qF 'place=$index' "$ROUTER_YML"     && grep -qF 'queue=$(( place % queues ))' "$ROUTER_YML"     && ! grep -qF 'queue=$(( key % queues ))' "$ROUTER_YML"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the implement queue is chosen by the issue number modulo the queue count, which puts independent issues in one queue" >&2
  fi
fi
# The runner VM kills any job that outlives RUNNER_JOB_TIMEOUT, whatever the workflow allows. The default
# of 90 minutes killed three Pliny-Bot implements that the workflow had given 180: no log, no pull request.
# The cap in cloud-init has to stay above the longest agent job, or the workflow's own timeout is decoration.
CLOUD_INIT_YML="${HERE}/../../../runners/cloud-init.yaml"
if [ -f "$CLOUD_INIT_YML" ] && [ -f "${WORKFLOWS_DIR}/agent-implement.md" ]; then
  cap="$(sed -n 's/^ *RUNNER_JOB_TIMEOUT=\([0-9][0-9]*\)$/\1/p' "$CLOUD_INIT_YML" | tail -1)"
  longest="$(grep -hoE '^timeout-minutes: [0-9]+' "${WORKFLOWS_DIR}"/agent-*.md | grep -oE '[0-9]+' | sort -n | tail -1)"
  if [ -n "$cap" ] && [ -n "$longest" ] && [ "$cap" -gt $((longest * 60)) ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the runner job cap (${cap:-unset} s in cloud-init.yaml) is not above the longest agent timeout (${longest:-?} min); a long agent job would be killed by the VM" >&2
  fi
fi
# decide-agent-retry reads why an agent job died from the job's annotations, and the annotations API needs
# `checks: read`. Without it the read fails quietly (`2>/dev/null || true`), a runner shut down mid-job
# (exit code 143) reads as no cause, and the issue is parked for a person instead of being run again:
# Pliny-Bot #750 died at 44 minutes with exactly that annotation and was flagged for review.
RETRY_PERM_OK=1
for worker in "${WORKFLOWS_DIR}"/agent-*.md; do
  [ -f "$worker" ] || continue
  grep -q "decide-agent-retry" "$worker" || continue
  missing="$(awk '
    function flush() { if (job != "" && uses && !checks) printf "%s ", job }
    /^  [a-z_]+:$/ { flush(); job = $1; uses = 0; checks = 0; next }
    /decide-agent-retry/ { uses = 1 }
    /^      checks: read$/ { checks = 1 }
    END { flush() }' "$worker")"
  if [ -n "${missing// /}" ]; then
    RETRY_PERM_OK=0
    echo "FAIL: ${worker##*/}: job(s) ${missing}use decide-agent-retry without checks: read, so a runner shutdown reads as no cause" >&2
  fi
done
if [ "$RETRY_PERM_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
# The implement prompt tells the agent it is already on its branch and to skip the pc-plan-goal
# branching phase. That is only true if a step before the agent made the branch, and nothing in the
# sandbox can do it later: no git credentials, and the prompt forbids the commands. Without the
# step the skill is blocked in its first phase and the agent improvises the rest of the pipeline
# (Odyssey #200, run 2334). So the worker must create the branch in a step, from the env prefix,
# and the prompt must name that same branch.
if worker_installed implement; then
  IMPLEMENT_WORKER_MD="${WORKFLOWS_DIR}/agent-implement.md"
  branch_ok=1
  if ! grep -qE '^  IMPLEMENT_BRANCH_PREFIX: ' "$IMPLEMENT_WORKER_MD"; then
    branch_ok=0
    echo "FAIL: implement defines no IMPLEMENT_BRANCH_PREFIX, so the branch name has no single source" >&2
  fi
  branch_step="$(awk '/^  - name: Create the feature branch/{found=1; print; next} found && /^  - name:/{exit} found{print}' "$IMPLEMENT_WORKER_MD")"
  if ! printf '%s' "$branch_step" | grep -qF 'git switch -c'; then
    branch_ok=0
    echo "FAIL: implement has no step that creates the feature branch before the agent; the prompt's claim that the agent is already on its branch is false and pc-plan-goal is blocked in its first phase" >&2
  fi
  if ! grep -qF 'IMPLEMENT_BRANCH_PREFIX }}${{ inputs.issue-number }}' "$IMPLEMENT_WORKER_MD"; then
    branch_ok=0
    echo "FAIL: the implement prompt does not name the branch the step created" >&2
  fi
  if [ "$branch_ok" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi
echo "── Runner pools ──────────────────────────────────────────────────────────"

# Where every job runs, stated once and asserted, because GitHub gives a wrong pool no error: a
# job addressed to a label no runner carries simply queues, and a job addressed to the wrong pool
# runs in the wrong place. The pool was a preserved consumer value until 0.19.0, and that is how
# one repository came to run triage, refine, implement, apply-review and audit on
# RunnerLandingZone while merge-gate and release stayed on agents-arc: the override reached the
# workers installed at the time and never the ones added later. Nothing reported the split.
#
#   agent jobs of every worker                     ->  agents-arc          (the Azure fleet in
#                                                                           agentrunner-pro-rg-01,
#                                                                           runner group `agentic`)
#   GitHub-hosted gate jobs (where a worker keeps them) ->  RunnerLandingZone
#   ubuntu-latest                                  ->  GitHub's own runner, chosen by nobody, left
#                                                      wherever the package already has it
#
# Since 0.28.17 every job runs on agents-arc, release and router included; the rule below
# still accepts RunnerLandingZone for a stray gate job but requires agents-arc to be named.
AGENT_POOL="agents-arc"
PLUMBING_POOL="RunnerLandingZone"
POOL_OK=1

# `|| true` on both greps: a file naming no pool at all, or only ubuntu-latest, makes grep exit 1,
# and under `set -o pipefail` that aborts the whole matrix instead of failing this one assertion.
# A router mutated to ubuntu-latest everywhere did exactly that: the suite died without printing,
# so the mutation looked caught when in fact nothing had been checked.
pools_named() {
  { grep -hoE '^[[:space:]]*runs-on(-slim)?: [^[:space:]]+' "$1" 2>/dev/null || true; } \
    | sed 's/.*: //' | { grep -v '^ubuntu-latest$' || true; } | sort -u
}

for worker_md in "${WORKFLOWS_DIR}"/agent-*.md; do
  [ -f "$worker_md" ] || continue
  worker_name="$(basename "$worker_md" .md)"
  want="$AGENT_POOL"
  got="$(pools_named "$worker_md" | tr '\n' ' ' | sed 's/ $//')"
  # The package owns which pool every job runs on, and since 0.28.17 every job in
  # every worker runs on agents-arc, release included. RunnerLandingZone is still
  # accepted for the occasional GitHub-hosted gate job, but the agent pool must be
  # present so a worker cannot drift onto a pool no runner carries.
  allowed_pools="${AGENT_POOL} ${PLUMBING_POOL}"
  ok=1
  for p in $got; do
    case " $allowed_pools " in *" $p "*) ;; *) ok=0 ;; esac
  done
  if ! echo "$got" | grep -qw "$AGENT_POOL"; then
    ok=0
  fi
  if [ "$ok" -ne 1 ]; then
    POOL_OK=0
    echo "FAIL: ${worker_name} names runner pool(s) '${got}' but must name only '${AGENT_POOL}' and/or '${PLUMBING_POOL}' (with at least ${AGENT_POOL})" >&2
  fi
done

# The router's own jobs run on the agent fleet's per-run lease: `[agents-aw, "affinity-..."]`,
# which pools_named reads as its first token. That is the shape the compile step rewrites every
# worker lock to as well, so it is the router's pool, not a drift from agents-arc.
AFFINITY_POOL="[agents-aw,"
router_pools="$(for f in "$ROUTER_YML" "$BELT_WF_YML" "$HOUSEKEEPING_WF_YML" "$PLUMBING_WF_YML"; do pools_named "$f"; done | tr '\n' ' ' | sed 's/ $//')"
router_ok=1
for p in $router_pools; do
  case " ${AGENT_POOL} ${PLUMBING_POOL} ${AFFINITY_POOL} " in *" $p "*) ;; *) router_ok=0 ;; esac
done
if [ -z "$router_pools" ] || [ "$router_ok" -ne 1 ]; then
  POOL_OK=0
  echo "FAIL: the router names runner pool(s) '${router_pools}' but must name only '${AFFINITY_POOL} affinity]', '${AGENT_POOL}' and/or '${PLUMBING_POOL}'" >&2
fi

# And the pool must not be reintroduced as a per-consumer value: that is the mechanism that let
# the split happen, and it left no trace anywhere.
if [ -d "${HERE}/../../../cli/src" ] && grep -rqE 'preserveRunnerPool|runnerPools' "${HERE}/../../../cli/src" 2>/dev/null; then
  POOL_OK=0
  echo "FAIL: the installer preserves a consumer's runner pool again; the pool is the package's to set" >&2
fi

if [ "$POOL_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── Worker dispatch ───────────────────────────────────────────────────────"

# The router starts every worker with `gh workflow run` and ends, so each worker is a run of its
# own in the Actions tab. What a workflow_call gave for free has to be carried by hand, and each
# check below is one of those things: the inputs reach the worker, the worker holds the queue the
# router's call job used to hold, its run title names the issue the bot-working sweep and the
# janitor look for, and a retry is not mistaken for a duplicate.
WD_OK=1
wd_fail() { WD_OK=0; echo "FAIL: worker dispatch: $1" >&2; }
router_job() {
  awk -v j="  $1:" '$0 == j { found = 1; print; next } found && /^  [a-z][a-z0-9-]*:$/ { exit } found { print }' "$ROUTER_YML"
}
# The declared inputs of one trigger (workflow_call or workflow_dispatch), sorted.
trigger_inputs() {
  awk -v trig="  $2:" '
    /^on:/ { in_on = 1; next }
    in_on && /^[a-z]/ { exit }
    in_on && $0 == trig { in_t = 1; next }
    in_t && /^  [a-z]/ { in_t = 0 }
    in_t && /^    inputs:/ { in_i = 1; next }
    in_i && /^    [a-z]/ { in_i = 0 }
    in_t && in_i && /^      [a-z0-9_-]+:[[:space:]]*$/ { gsub(/[ :]/, ""); print }
  ' "$1" | sort
}
# The top-level value of a key in a worker's frontmatter (run-name), or the group under concurrency.
front_value() { sed -n "s/^$2: *//p" "$1" | head -1 | sed -e 's/^"\(.*\)"$/\1/'; }
front_group() { awk '/^concurrency:/ { c = 1; next } c && /^  group:/ { sub(/^  group: */, ""); print; exit } c && /^[a-z]/ { exit }' "$1"; }
front_queue() { awk '/^concurrency:/ { c = 1; next } c && /^  queue:/ { sub(/^  queue: */, ""); print; exit } c && /^[a-z]/ { exit }' "$1"; }

# No worker is called from the router any more.
if grep -qE '^    uses: \./\.github/workflows/' "$ROUTER_YML"; then
  wd_fail "the router still calls a workflow with uses:; every worker is dispatched"
fi

# route ; worker file ; run title ; concurrency group ; queue
WD_TABLE="refine;agent-refine;Agent: Refine - #\${{ inputs.issue-number }};refine-\${{ inputs.issue-number }};
implement;agent-implement;Agent: Implement - #\${{ inputs.issue-number }};implement-queue-\${{ inputs.queue || '0' }};max
triage;agent-triage;Agent: Triage - #\${{ inputs.issue-number }};triage-\${{ inputs.issue-number }};
apply-review;agent-apply-review;Agent: Apply Review - PR #\${{ inputs.pr-number }};pr-feedback-\${{ inputs.pr-number }};
audit;agent-audit;Agent: Audit - \${{ inputs.trigger-kind }};audit;
docs-audit;agent-docs-audit;Agent: Docs Audit - \${{ inputs.trigger-kind }};docs-audit;
release;agent-release;Agent: Release - \${{ inputs.version-bump }};release;
evidence;evidence;Agentics: Evidence - PR #\${{ inputs.pr-number }};evidence-\${{ inputs.pr-number }};"
while IFS=';' read -r route worker title group queue; do
  [ -n "$route" ] || continue
  if [ "$route" = evidence ]; then src="${WORKFLOWS_DIR}/evidence.yml"; lock="evidence.yml"
  else src="${WORKFLOWS_DIR}/${worker}.md"; lock="${worker}.lock.yml"; fi
  job="$(router_job "dispatch-${route}")"
  if [ "$route" != evidence ] && ! worker_installed "$route"; then
    [ -z "$job" ] || wd_fail "dispatch-${route} is in a router without the ${route} worker"
    continue
  fi
  [ -f "$src" ] || { wd_fail "${src##*/} is missing"; continue; }
  [ -n "$job" ] || { wd_fail "the router has no dispatch-${route} job"; continue; }
  # The router side: one job, gated on the route, that starts the worker on a ref with the App
  # token and needs nothing but actions: write to do it.
  grep -qF "needs.classify.outputs.route == '${route}'" <<<"$job" || wd_fail "dispatch-${route} is not gated on the ${route} route"
  grep -qE "gh workflow run ${lock//./\\.} --repo \"\\\$REPO\" --ref \"\\\$(REF|ref)\"" <<<"$job" ||
    wd_fail "dispatch-${route} does not run 'gh workflow run ${lock} --repo \$REPO --ref ...'"
  grep -qF 'GH_TOKEN: ${{ steps.app-token.outputs.token }}' <<<"$job" || wd_fail "dispatch-${route} does not dispatch with the App token"
  grep -qE '^      actions: write$' <<<"$job" || wd_fail "dispatch-${route} cannot start a workflow run without actions: write"
  if grep -E 'secrets\.' <<<"$job" | grep -vqE 'secrets\.BOT_(APP_ID|PRIVATE_KEY)'; then
    wd_fail "dispatch-${route} passes a secret other than the App's; the worker reads its own"
  fi
  # Every -f the router sends is an input the worker accepts on dispatch, and every required
  # input is sent.
  # Only the flags of the dispatch itself: dispatch-implement also calls the merges API with -f.
  sent="$(sed -n '/gh workflow run /,$p' <<<"$job" | grep -oE -- '-f [a-z0-9_-]+=' | sed -e 's/^-f //' -e 's/=$//' | sort -u)"
  accepted="$(trigger_inputs "$src" workflow_dispatch)"
  for input in $sent; do
    grep -qx "$input" <<<"$accepted" || wd_fail "dispatch-${route} sends '${input}', which ${src##*/} does not accept on workflow_dispatch"
  done
  while IFS= read -r input; do
    [ -n "$input" ] || continue
    grep -qx "$input" <<<"$sent" || wd_fail "dispatch-${route} never sends the required input '${input}'"
  done < <(awk '/^  workflow_dispatch:/ { d = 1; next } d && /^  [a-z]/ { d = 0 } d && /^      [a-z0-9_-]+:[[:space:]]*$/ { n = $1; sub(/:$/, "", n) } d && /^        required: true/ { print n }' "$src")
  # The App starts the worker, so the run's actor is the bot, and gh-aw's membership check refuses a
  # bot the worker does not list. evidence.yml has no model and no such check.
  if [ "$route" != evidence ] &&
     ! grep -qE '^  GH_AW_ALLOWED_BOTS: "[^"]*platform-devbox\[bot\]' "$src"; then
    wd_fail "${src##*/} does not allow platform-devbox[bot], the actor the router dispatches it as"
  fi
  # The worker side: the same inputs on both triggers, the title, and the queue.
  [ "$(trigger_inputs "$src" workflow_call)" = "$accepted" ] ||
    wd_fail "${src##*/} declares different inputs on workflow_call and workflow_dispatch"
  [ "$(front_value "$src" run-name)" = "$title" ] || wd_fail "${src##*/} run-name is '$(front_value "$src" run-name)', expected '${title}'"
  [ "$(front_group "$src")" = "$group" ] || wd_fail "${src##*/} concurrency group is '$(front_group "$src")', expected '${group}'"
  [ "$(front_queue "$src")" = "$queue" ] || wd_fail "${src##*/} concurrency queue is '$(front_queue "$src")', expected '${queue}'"
  # skip-if-match searches issues in pre_activation with the run's own token. A dispatched worker has no
  # caller to inherit permissions from, and on a private repository a token without issues: read is
  # refused ("The listed users and repositories cannot be searched"), so the run fails before it starts.
  if grep -qE '^  skip-if-match:' "$src" &&
     ! awk '/^on:/ { o = 1; next } o && /^[a-z]/ { exit } o && /^  permissions:/ { p = 1; next } p && /^  [a-z]/ { p = 0 } p && /^    issues: read[[:space:]]*$/ { f = 1 } END { exit !f }' "$src"; then
    wd_fail "${src##*/} uses skip-if-match but its on: block gives pre_activation no issues: read"
  fi
done <<<"$WD_TABLE"

# The janitor's stuck-run check groups runs by the title before " - ", and the bot-working sweep
# keeps an issue that a live run names as #N. A worker title has to satisfy both.
wd_kind() { printf '%s' "$1" | awk -F ' - ' '{ print $1 }'; }
[ "$(wd_kind 'Agent: Implement - #12')" = "Agent: Implement" ] || wd_fail "a worker title does not split into its kind"
wd_names() { jq -n --arg t "$1" --arg n "$2" '($t + " ") | test("#" + $n + "[^0-9]")'; }
[ "$(wd_names 'Agent: Implement - #12' 12)" = true ] || wd_fail "the sweep does not see #12 in 'Agent: Implement - #12'"
[ "$(wd_names 'Agent: Implement - #12' 1)" = false ] || wd_fail "the sweep reads #1 into 'Agent: Implement - #12'"
[ "$(wd_names 'Agent: Apply Review - PR #40' 40)" = true ] || wd_fail "the sweep does not see #40 in an apply-review title"
# Every worker's runs are where the janitor looks for stuck ones.
HK_ACTION="${HERE}/../housekeeping/action.yml"
for wf in agent-refine.lock.yml agent-implement.lock.yml agent-triage.lock.yml agent-apply-review.lock.yml \
          agent-audit.lock.yml agent-docs-audit.lock.yml agent-release.lock.yml evidence.yml agentics-merge-belt.yml; do
  sed -n '/const AGENT_WORKFLOWS = \[/,/\];/p' "$HK_ACTION" | grep -qF "'${wf}'" ||
    wd_fail "the janitor does not look for stuck runs of ${wf}"
done

if worker_installed implement; then
  # The flat and the stack implement are one dispatch; the queue check-stack-branch picked travels.
  di="$(router_job dispatch-implement)"
  grep -qF 'QUEUE: ${{ needs.check-stack-branch.outputs.implement-queue' <<<"$di" || wd_fail "dispatch-implement does not pass the implement queue"
  grep -qF -- '-f queue="$QUEUE"' <<<"$di" || wd_fail "dispatch-implement does not send the queue input"
  grep -qF 'ref="$STACK_BRANCH"' <<<"$di" || wd_fail "dispatch-implement does not run a stack child on its feature branch"
  grep -qF "needs.check-stack-branch.outputs.flat-blocked != 'true'" <<<"$di" || wd_fail "dispatch-implement ignores a flat implement held by check-stack-branch"
  grep -qF "needs.check-stack-branch.outputs.stack-blocked != 'true'" <<<"$di" || wd_fail "dispatch-implement ignores a stack child held by check-stack-branch"
  # The dispatching router run has ended before the worker starts, so the duplicate check reads
  # the worker's own live runs, and exempts a retry the worker sends from its own live run.
  cip="$(router_job check-implement-pr)"
  grep -qF 'actions/workflows/agent-implement.lock.yml/runs?status=$st' <<<"$cip" || wd_fail "check-implement-pr does not read live agent-implement runs"
  grep -qF 'select(.display_title == \"Agent: Implement - #${ISSUE_NUMBER}\")' <<<"$cip" || wd_fail "check-implement-pr does not match the worker's run title"
  grep -qF 'if [ "${ATTEMPTS:-0}" = 0 ]; then' <<<"$cip" || wd_fail "check-implement-pr would block a retry the worker sends from its own live run"
  for st in queued pending waiting; do
    grep -qE "for st in [a-z_ ]*\b${st}\b" <<<"$cip" || wd_fail "check-implement-pr does not count a ${st} implement as live"
  done
  # A stack child's worker waits in its implement queue as pending. The in-flight check must see
  # it, or a sibling dispatched meanwhile cuts from the same feature branch.
  csb="$(router_job check-stack-branch)"
  for st in queued pending waiting; do
    grep -qE "for status in [a-z_ ]*\b${st}\b" <<<"$csb" || wd_fail "check-stack-branch does not count a ${st} implement on the feature branch as in flight"
  done
  # A released child reaches the blocker check seconds after its sibling's merge. Search lags
  # that merge, so the check must list the feature branch's merged pull requests, not search them.
  landed_q="$(grep -E 'landed=\$\(gh pr list' <<<"$csb" || true)"
  [ -n "$landed_q" ] || wd_fail "check-stack-branch no longer checks whether a blocker merged into the feature branch"
  if grep -qF -- '--search' <<<"$landed_q"; then
    wd_fail "check-stack-branch searches for a blocker's merged pull request; the search index lags the merge that released the child"
  fi
fi

if worker_installed triage; then
  # One triage job: a trusted actor (not on issue open), or an outside collaborator on any event,
  # both started by the App so the worker sees a trusted actor.
  [ "$(grep -c '^  dispatch-triage:$' "$ROUTER_YML")" -eq 1 ] || wd_fail "the router has more than one dispatch-triage job"
  dt="$(router_job dispatch-triage)"
  grep -qF "needs.authorize.outputs.is_outside_collaborator == 'true'" <<<"$dt" || wd_fail "dispatch-triage no longer serves outside collaborators"
  grep -qF "!(github.event_name == 'issues' && github.event.action == 'opened')" <<<"$dt" || wd_fail "dispatch-triage starts triage when a trusted actor opens an issue"
fi

# A step that lists runs or workflows with GITHUB_TOKEN needs `actions: read` on its job. Without it
# the API answers 403 and a check that counts runs reads the error as no runs: check-implement-pr's
# duplicate guard held nothing back for as long as it existed (Kitchen-Sink router run 42700668556).
# Pull requests are the same: without `pull-requests: read`, `gh pr list` fails, and
# check-stack-branch read the failure as "no blocker merged" and "no sibling PR open". It held a
# released child again with nothing left to release it (Kitchen-Sink router run 42824977662).
for wf in "$ROUTER_YML" "$BELT_WF_YML" "$HOUSEKEEPING_WF_YML" "$PLUMBING_WF_YML"; do
  [ -f "$wf" ] || continue
  while IFS= read -r miss; do
    [ -n "$miss" ] && wd_fail "${wf##*/}: ${miss}"
  done < <(awk '
    function flush_step() { if (step_actions && step_github) bad = bad " " step; if (step_prs && step_github) badpr = badpr " " step }
    function flush_job() {
      flush_step()
      if (bad != "" && !perm) print "job " job " lists runs with GITHUB_TOKEN but has no actions permission (" substr(bad, 2) ")"
      if (badpr != "" && !permpr) print "job " job " reads pull requests with GITHUB_TOKEN but has no pull-requests permission (" substr(badpr, 2) ")"
      bad = ""; badpr = ""
    }
    /^jobs:/ { in_jobs = 1; next }
    in_jobs && /^  [a-z][a-z0-9-]*:$/ { if (job != "") flush_job(); job = $1; sub(/:$/, "", job); perm = 0; permpr = 0; step = ""; step_actions = 0; step_prs = 0; step_github = 0; next }
    in_jobs && /^      actions: (read|write)$/ { perm = 1 }
    in_jobs && /^      pull-requests: (read|write)$/ { permpr = 1 }
    in_jobs && /^      - (name|uses|id):/ { flush_step(); step = $0; sub(/^ *- (name|uses|id): */, "", step); step_actions = 0; step_prs = 0; step_github = 0 }
    in_jobs && /repos\/[^ ]*\/actions\/(workflows|runs)|gh run (list|view)/ { step_actions = 1 }
    in_jobs && /gh pr (list|view|checks|diff)|repos\/[^ ]*\/pulls/ { step_prs = 1 }
    in_jobs && /GH_TOKEN: \$\{\{ (github\.token|secrets\.GITHUB_TOKEN) \}\}/ { step_github = 1 }
    END { if (job != "") flush_job() }
  ' "$wf")
done
if worker_installed implement; then
  cip_perm="$(router_job check-implement-pr | sed -n '/^    permissions:/,/^    [a-z]/p')"
  grep -qE '^      issues: (read|write)$' <<<"$cip_perm" || wd_fail "check-implement-pr cannot read the issue's implement-pr marker without issues: read"
fi

if [ "$WD_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── Worker input wiring ───────────────────────────────────────────────────"

# A worker that declares a workflow_call input and never reads it is the shape of the worst
# outage this pipeline has had. The router resolved the CI run ID, passed it as `ci-run-id`, and
# the merge gate declared the input and then called identify-gate-subject without it -- so
# `RUN_ID` was always empty, the evidence step wrote `failed-jobs.json` as `[]`, and the agent,
# holding no failing job name and no logs, chose `review` every time CI went red. Pliny-Bot #129,
# #130 and #131 all ended up waiting on a human with CI legitimately red and remediable, and the
# housekeeping digest reported it as work needing a person. Nothing went red: every job succeeded
# at doing nothing. This asserts the class, because reading each worker by hand is how it was
# missed for as long as it was.
#
# `agent-audit:trigger-kind` is exempt and stays listed rather than deleted: it is a
# workflow_dispatch choice a person picks on the router, threaded through for symmetry, with no
# behaviour attached at the far end. Removing it would take a dispatch option away from people,
# so it is recorded as known-inert instead. Any *other* unread input fails.
DEAD_INPUT_EXEMPT="agent-audit:trigger-kind"
INPUT_WIRING_OK=1
for worker_md in "${WORKFLOWS_DIR}"/agent-*.md; do
  [ -f "$worker_md" ] || continue
  worker_name="$(basename "$worker_md" .md)"
  # The declared inputs: the `inputs:` mapping under `on: workflow_call:`, whose keys sit at six
  # spaces. Stop at the first line indented less than that which is not blank.
  declared=$(awk '
    /^on:/           { in_on = 1; next }
    in_on && /^[a-z#]/ { exit }
    in_on && /^  workflow_call:/ { in_wc = 1; next }
    in_wc && /^    inputs:/ { in_inputs = 1; next }
    in_inputs && /^    [a-z]/ { in_inputs = 0 }
    in_inputs && /^      [a-z0-9_-]+:[[:space:]]*$/ {
      gsub(/[ :]/, "", $0); print $0
    }
  ' "$worker_md")
  for input_name in $declared; do
    case "${worker_name}:${input_name}" in
      "$DEAD_INPUT_EXEMPT") continue ;;
    esac
    if [ "$(count -cE "inputs\.${input_name}([^a-zA-Z0-9_-]|\$)" "$worker_md")" -eq 0 ]; then
      INPUT_WIRING_OK=0
      echo "FAIL: ${worker_name} declares the input '${input_name}' and never reads it; the router's value is discarded and the job succeeds at doing nothing" >&2
    fi
  done
done
if [ "$INPUT_WIRING_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

# The train dispatches one gate at a time, but a person, a merge-gate label and an old consumer CI
# can still dispatch one beside it. Without `queue: max` GitHub keeps one pending run in the group and cancels the
# rest with no comment and no recorded attempt; every dispatch still returns 204.
BELT_QUEUE_OK=1
belt_caller=$(awk '/^  call-merge-gate:/ { found = 1; print; next } found && /^  [a-z]/ { exit } found { print }' "$BELT_WF_YML")
printf '%s
' "$belt_caller" | grep -qE "^ *group: .*'merge-belt'" ||
  { BELT_QUEUE_OK=0; echo "FAIL: the merge gate is no longer serialised on the merge-belt concurrency group" >&2; }
printf '%s
' "$belt_caller" | grep -qE '^ *queue: max *$' ||
  { BELT_QUEUE_OK=0; echo "FAIL: call-merge-gate must queue its waiting gates (queue: max); a single-slot group cancels every gate but the last" >&2; }
if [ "$BELT_QUEUE_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

# The specific wiring that broke, asserted end to end: the router resolves the run ID, the gate
# forwards it, and the action seeds from it rather than only from its own lookup.
if worker_installed merge-gate; then
  GATE_RUN_ID_OK=1
  grep -Fq 'ci-run-id: ${{ needs.classify.outputs.ci-run-id }}' "$BELT_WF_YML" ||
    { GATE_RUN_ID_OK=0; echo "FAIL: the merge belt no longer passes ci-run-id to the merge gate" >&2; }
  grep -Fq 'ci-run-id: ${{ inputs.ci-run-id }}' "$MERGE_GATE_WORKER_MD" ||
    { GATE_RUN_ID_OK=0; echo "FAIL: the merge gate does not forward ci-run-id to identify-gate-subject, so it has no CI failure evidence" >&2; }
  GATE_SUBJECT_ACTION="${HERE}/../identify-gate-subject/action.yml"
  if [ -f "$GATE_SUBJECT_ACTION" ]; then
    grep -Fq 'ci_run_id="$CI_RUN_ID"' "$GATE_SUBJECT_ACTION" ||
      { GATE_RUN_ID_OK=0; echo "FAIL: identify-gate-subject does not seed the run ID from its input, so a caller that knows it is ignored" >&2; }
    # The regression: resolving the ID only when the conclusion is missing.
    # Anchored to the start of the line: the repaired code keeps an `elif [ -z "$ci_conclusion" ]`
    # branch for the caller that genuinely has no verdict, and a fixed-string search matched that
    # `elif` as a substring -- the same way this file's own explanatory comments have tripped
    # three earlier assertions.
    if [ "$(count -cE '^ *if \[ -z "\$ci_conclusion" \]; then' "$GATE_SUBJECT_ACTION")" -ne 0 ]; then
      GATE_RUN_ID_OK=0
      echo "FAIL: identify-gate-subject resolves the CI run only when the conclusion is unknown; a router that passes both gets an empty run ID" >&2
    fi
    # A verdict from a run that judged an older head is not a verdict on this one (Pliny-Bot #729).
    grep -Fq '"$run_sha" != "$current_sha"' "$GATE_SUBJECT_ACTION" ||
      { GATE_RUN_ID_OK=0; echo "FAIL: identify-gate-subject trusts the carried CI run even when it judged an older head" >&2; }
    grep -Fq 'select(.status == "completed")' "$GATE_SUBJECT_ACTION" ||
      { GATE_RUN_ID_OK=0; echo "FAIL: identify-gate-subject re-reads a stale verdict without requiring a finished run on the head" >&2; }
  fi
# Repeating a report the validator refused reproduces it, and every repeat is a fresh agent run
# holding the repo-wide merge-belt slot. The worker gives that failure a smaller budget than a
# crash, and -- the part that actually saves the slot -- records it as a verdict, because the belt
# bounds its own retries by counting attempt comments and would otherwise dispatch to the cap
# whatever the worker decided.
if worker_installed merge-gate; then
  UNUSABLE_OK=1
  unusable_cap="$(sed -n 's/^  PARK_AT_UNUSABLE_OUTPUT: "\([0-9]*\)"$/\1/p' "$MERGE_GATE_WORKER_MD" | head -1)"
  machine_cap="$(sed -n 's/^  PARK_AT_ATTEMPT: "\([0-9]*\)"$/\1/p' "$MERGE_GATE_WORKER_MD" | head -1)"
  if [ -z "$unusable_cap" ] || [ -z "$machine_cap" ] || [ "$unusable_cap" -ge "$machine_cap" ]; then
    UNUSABLE_OK=0
    echo "FAIL: an unusable report must get a smaller budget than a crash (unusable='${unusable_cap:-unset}', machine='${machine_cap:-unset}')" >&2
  fi
  # The budget is decided once, not restated per step. Four `if:` expressions repeating the same
  # pair of conditions is the shape the protected-files hold already got wrong.
  if [ "$(count -cE "^        if: steps\.budget\.outputs\.park" "$MERGE_GATE_WORKER_MD")" -lt 3 ]; then
    UNUSABLE_OK=0
    echo "FAIL: the incomplete job must read one computed budget decision, not re-derive it" >&2
  fi
  # The park has to be a verdict or the belt keeps dispatching: a comment carrying the gate
  # marker AND a Verdict line is what the merge train parks on.
  if ! grep -A 16 "Record an unusable report as a decision" "$MERGE_GATE_WORKER_MD" |
       grep -q '\${{ env.GATE_MARKER }}' ||
     ! grep -A 16 "Record an unusable report as a decision" "$MERGE_GATE_WORKER_MD" |
       grep -q '\*\*Verdict:\*\* human-review'; then
    UNUSABLE_OK=0
    echo "FAIL: the unusable-report park must carry the gate marker and a Verdict line, or the belt dispatches it again" >&2
  fi
  # And it must not also count as an attempt, or one park is recorded twice.
  if grep -A 16 "Record an unusable report as a decision" "$MERGE_GATE_WORKER_MD" |
     grep -q '\${{ env.ATTEMPT_MARKER }}'; then
    UNUSABLE_OK=0
    echo "FAIL: the unusable-report park carries the attempt marker as well; it is a decision, not an attempt" >&2
  fi
  if [ "$UNUSABLE_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

  if [ "$GATE_RUN_ID_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

echo "── Release to production ──────────────────────────────────────────────────"

# One button ships a release: release-to-production.yml runs the release worker with deploy=true
# (the router's workflow_dispatch is at GitHub's ten-input limit), the release pull request carries
# a marker, and release-tag.yml deploys the tag only when it finds it. A release without the marker
# must keep not deploying.
RTP_YML="${WORKFLOWS_DIR}/release-to-production.yml"
RT_YML="${WORKFLOWS_DIR}/release-tag.yml"
if [ -f "$RTP_YML" ] && worker_installed release; then
  RTP_OK=1
  rtp() { grep -qE "$1" "$2" || { RTP_OK=0; echo "FAIL: release to production: $3" >&2; }; }
  rtp 'uses: \./\.github/workflows/agent-release\.lock\.yml' "$RTP_YML" 'the button must run the release worker'
  rtp '^      deploy: true$' "$RTP_YML" 'the button must ask the release worker for a deploy'
  # A boolean on both sides: a quoted "true" passed to a string input is a bool to actionlint, and
  # every consumer's workflow lint failed on it, a check this repository cannot run without the lock.
  if ! awk '/^      deploy:$/{f=1;next} f&&/^      [a-z-]+:$/{exit} f&&/type: boolean/{ok=1} END{exit !ok}' "${WORKFLOWS_DIR}/agent-release.md"; then
    RTP_OK=0; echo "FAIL: release to production: the release worker's deploy input must be a boolean, as the button passes it" >&2
  fi
  rtp 'default: minor' "$RTP_YML" 'the button must default to a minor bump'
  rtp '^    permissions: write-all$' "$RTP_YML" 'the button must grant the worker write-all, or the run never starts'
  if grep -qE '^      deploy:' "$ROUTER_YML"; then RTP_OK=0; echo "FAIL: release to production: the router's workflow_dispatch is at the ten-input limit; deploy belongs to the button" >&2; fi
  rtp '<!-- release-deploy -->' "${WORKFLOWS_DIR}/agent-release.md" 'the release worker never writes the deploy marker'
  rtp 'if \[ "\$DEPLOY" = "true" \]' "${WORKFLOWS_DIR}/agent-release.md" 'the deploy marker must depend on the deploy input'
  rtp "if: steps.release.outputs.deploy == 'true'" "$RT_YML" 'release-tag.yml must deploy only when the release asked for it'
  rtp 'gh workflow run "\$DEPLOY_WORKFLOW" --repo "\$REPO" --ref "\$TAG"' "$RT_YML" 'release-tag.yml must start the deploy on the tag'
  rtp '^  DEPLOY_WORKFLOW: ' "$RT_YML" 'release-tag.yml does not declare DEPLOY_WORKFLOW'
  if [ "$RTP_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

echo "── Apply-review reads a review's summary ─────────────────────────────────"

# "Request changes" from the review box puts its whole list in the review's summary body: no
# thread, no inline comment. The worker told the agent the whole conversation was on disk but wrote
# only threads, inline comments and conversation comments, so such a review read as "no feedback"
# and nothing was ever applied. The summaries must be fetched and the prompt must name the file.
APPLY_REVIEW_MD="${WORKFLOWS_DIR}/agent-apply-review.md"
if [ -f "$APPLY_REVIEW_MD" ]; then
  AR_OK=1
  ar() { grep -qF -- "$1" "$APPLY_REVIEW_MD" || { AR_OK=0; echo "FAIL: apply-review: $2" >&2; }; }
  ar 'pulls/$PR/reviews' 'the review summaries must be fetched (a request-changes review has no thread)'
  ar '/tmp/gh-aw/agent/reviews.json' 'the agent must be told where the review summaries are'
  ar 'is actionable even when there is no' 'a human change request in a review summary must count as feedback'
  if [ "$AR_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

echo "── Required checks and side workflows ────────────────────────────────────"

# The main ruleset requires one check, Full CI, so Full CI must need every blocking job, and the
# side workflows no ruleset can require (Agentics checks runs only on its paths) must be checked
# by both merge points and held by the train. Dropping any one of these lets a red job merge.
RC_OK=1
# rc <pattern> <file> <message>: no file means the assertion's subject is not installed in this
# repository (a consumer outside the platform CI family has no app-ci.yml, no template sync),
# and skipping is correct: the contract only binds where its subject exists.
rc() { [ -n "$2" ] || return 0; grep -qE "$1" "$2" || { RC_OK=0; echo "FAIL: required checks: $3" >&2; }; }
CI_DOTNET="${HERE}/../../templates/ci/app-ci-dotnet-next.yml"
CI_NODE="${HERE}/../../templates/ci/app-ci-node-monorepo.yml"
RULESET="${HERE}/../../templates/rulesets/main-required-checks.json"
CONFORMANCE_MJS="${HERE}/../../templates/platform-template/scripts/check-platform-conformance.mjs"
SYNC_YML="${HERE}/../../templates/platform-template/.github/workflows/platform-template-sync.yml"
# In a consumer the templates are installed, not checked out beside the action. Resolve the
# installed equivalents: the CI file that app-ci.yml's ownership header names (a node-only
# repository has no .NET assertions and the other way round), the template sync and the
# conformance script the update installed, and the repository's live rulesets, which are the
# thing the ruleset assertions actually describe where no template copy exists.
if [ ! -d "${HERE}/../../templates" ]; then
  root="${HERE}/../../../"
  installed_ci="${root}.github/workflows/app-ci.yml"
  if [ -f "$installed_ci" ]; then
    case "$(sed -n '1,3p' "$installed_ci")" in
      *app-ci-dotnet-next.yml*) CI_DOTNET="$installed_ci"; CI_NODE="" ;;
      *app-ci-node-monorepo.yml*) CI_NODE="$installed_ci"; CI_DOTNET="" ;;
      # A consumer CI older than the family templates carries no ownership header: its own
      # pipeline, not a drifted family file. It takes the familyless path (family contracts
      # skip, the merge plumbing still binds) rather than a hard failure on a header it never
      # had; the drift, if any, is the consumer's own to fix in its own file.
      *) RULESET="" CI_DOTNET="" CI_NODE="" SYNC_YML="" CONFORMANCE_MJS=""
         [ -f "$installed_ci" ] && echo "note: app-ci.yml carries no template ownership header; family contracts skipped" >&2 ;;
    esac
  else
    # A consumer with its own CI family (no app-ci.yml) produces no Full CI context, so the
    # Full CI ruleset cannot bind there: its branch protection is its own. The ruleset,
    # CI-family and platform-template assertions are family contracts and all skip; the
    # merge-side workflows still bind.
    RULESET="" CI_DOTNET="" CI_NODE="" SYNC_YML="" CONFORMANCE_MJS=""
  fi
  ci_family=0
  [ -n "$CI_DOTNET$CI_NODE" ] && ci_family=1
  [ -f "${root}.github/workflows/platform-template-sync.yml" ] && SYNC_YML="${root}.github/workflows/platform-template-sync.yml"
  [ -f "${root}scripts/check-platform-conformance.mjs" ] && CONFORMANCE_MJS="${root}scripts/check-platform-conformance.mjs"
  if [ "$ci_family" = 1 ] && [ -n "${GITHUB_REPOSITORY:-}" ] && command -v gh > /dev/null 2>&1; then
    live="$(mktemp)"
    if gh api "repos/${GITHUB_REPOSITORY}/rulesets" --jq '.[].id' 2>/dev/null | while read -r id; do
      gh api "repos/${GITHUB_REPOSITORY}/rulesets/${id}" 2>/dev/null || true
    done >> "$live" && [ -s "$live" ]; then
      RULESET="$live"
    fi
  fi
fi
for job in sast-scan secret-scan deps-and-iac-scan platform-conformance engineering-excellence markdown api web; do
  [ -n "$CI_DOTNET" ] || break
  awk '/^  full-ci:$/{f=1} f&&/needs:/{print; exit}' "$CI_DOTNET" | grep -qE "[[ ]${job}[],]" || { RC_OK=0; echo "FAIL: required checks: the .NET template's Full CI does not need ${job}" >&2; }
done
for job in lint markdown sast-scan secret-scan deps-and-iac-scan web; do
  [ -n "$CI_NODE" ] || break
  awk '/^  full-ci:$/{f=1} f&&/needs:/{print; exit}' "$CI_NODE" | grep -qE "[[ ]${job}[],]" || { RC_OK=0; echo "FAIL: required checks: the node template's Full CI does not need ${job}" >&2; }
done
rc '"context": *"Full CI"' "$RULESET" 'the ruleset must require Full CI'
rc '"include": *\["~DEFAULT_BRANCH"\]' "$RULESET" 'the ruleset must target the default branch'
rc 'side-checks\.sh' "${HERE}/../land-pull-request/land-pull-request.sh" 'land-pull-request must check the side workflows'
rc 'side-checks\.sh' "${HERE}/../merge-agent-pr/action.yml" 'merge-agent-pr must check the side workflows'
rc 'land-pull-request/side-checks\.sh' "${HERE}/../merge-train/merge-train.sh" 'the merge train must hold a pull request whose side workflow is red'
rc 'test-timings\.mjs' "$CI_DOTNET" 'the .NET template must summarise the test timings'
# The architecture tests name their trx (architecture.trx) so the architecture facet can find it.
[ -z "$CI_DOTNET" ] || { [ "$(grep -cE -- '--logger (trx|"trx;LogFileName=[a-z-]+\.trx")' "$CI_DOTNET" 2>/dev/null)" -ge 5 ] || { RC_OK=0; echo "FAIL: required checks: every .NET test step must write a trx report" >&2; }; }
# The template sync installs copier on a runner whose Python cannot make a venv: the pinned uv it
# falls back to must stay checked against its SHA-256, or the sync never runs (it never had).
rc '^  UV_SHA256: [0-9a-f]{64}$' "$SYNC_YML" 'the template sync must pin uv by SHA-256'
rc 'sha256sum --check --strict' "$SYNC_YML" 'the template sync must check the uv download'
# A conformance run that could not read the template must not pass as a comparison.
rc 'compare\+=\(--require-source\)' "$CI_DOTNET" 'the conformance job must require the template when it has a token'
rc 'create-github-app-token@[0-9a-f]{40}' "$CI_DOTNET" 'the conformance job must mint a token that reads the template'
rc "requireSource \\? \\{ failures: \\[message\\]" "$CONFORMANCE_MJS" 'check-platform-conformance must fail on an unread template with --require-source'
rc "python3 -c 'import ensurepip'" "$SYNC_YML" 'the template sync must not try a venv where ensurepip is missing'
if [ "$RC_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

echo "── App error privacy ─────────────────────────────────────────────────────"

# The application error report files into the private repository rather than out of it, so
# its danger is the opposite one: not that a name escapes, but that an identifier joining a
# stack trace back to one person's conversation gets written down beside it.
#
# Four properties hold that line and each is a line an edit could drop with nothing going red.
# Asserted the way the error report's are: call sites and set equality, never a bare symbol,
# because a grep for a name passes against a guard that has been renamed rather than removed.
APP_ERRORS_MJS="${HERE}/../collect-app-errors/group-and-redact.mjs"
APP_ERRORS_SH="${HERE}/../collect-app-errors/query-app-errors.sh"
APP_ERRORS_YML="${HERE}/../collect-app-errors/action.yml"

if [ -f "$APP_ERRORS_MJS" ]; then
  AE_OK=1
  ae() {
    grep -qE "$1" "$2" || { AE_OK=0; echo "FAIL: collect-app-errors ${3}" >&2; }
  }

  # 1. The query reads the two tables the application's own telemetry goes to, and no others.
  # AppServiceConsoleLogs and ContainerAppConsoleLogs live in the same workspace and carry raw
  # engine stdout, which the no-content rule does not govern. A union across them is an
  # incident rather than a wider query.
  #
  # AppTraces is deliberate and was added after the first dry run against a real workspace
  # returned nought exceptions on a service that had been failing all morning: nothing in
  # these applications calls RecordException, so every failure they care about is caught in
  # code, logged through ILogger, and lands in AppTraces alone.
  ae '^    AppExceptions$' "$APP_ERRORS_SH" 'does not query AppExceptions by name'
  ae '^    AppTraces$' "$APP_ERRORS_SH" 'does not query AppTraces, where caught failures land'
  # The heredoc alone. The comment above it names the console tables in order to say they are
  # never read, and a grep over the whole file cannot tell the warning from the offence.
  query_body="$(sed -n '/^read -r -d .. QUERY <<KQL/,/^KQL$/p' "$APP_ERRORS_SH")"
  if printf '%s' "$query_body" | grep -qE 'ConsoleLogs|AppRequests|AppDependencies|union \*|search '; then
    AE_OK=0
    echo "FAIL: collect-app-errors reads a table it has no business reading" >&2
  fi

  # 2. Counts are scaled for sampling. A pre environment samples at 0.3, so count() reads a
  # problem that happened two hundred times as sixty, and it falls under a floor set to catch
  # it. This is a correctness guard that looks like a style one.
  ae 'sum\(ItemCount\)' "$APP_ERRORS_SH" 'counts rows instead of summing ItemCount'

  # 3. The field allowlist is what actually holds the line, because a redaction rule filters
  # values and cannot see a field somebody adds next year. Compared as a set, so reordering is
  # fine and an addition is not. run_id is the one that matters: it is unhashed on this
  # telemetry and joins to a conversation and to a person. category, fingerprint, message and
  # topFrames joined in v0.28.7 to enrich the filed issues (a84928a); they are set-side
  # fields, never engine telemetry, so the allowlist grows with them.
  expected_fields="category exceptionType fingerprint firstSeen frames lastSeen message occurrences operationName operations problemId roleName topFrames"
  actual_fields="$(sed -n '/export const FINDING_FIELDS = \[/,/\];/p' "$APP_ERRORS_MJS" |
    grep -oE '"[a-zA-Z]+"' | tr -d '"' | sort | tr '\n' ' ' | sed 's/ $//')"
  if [ "$actual_fields" = "$(echo "$expected_fields" | tr ' ' '\n' | sort | tr '\n' ' ' | sed 's/ $//')" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: collect-app-errors reportable fields changed: ${actual_fields}" >&2
  fi
  # Plain grep, not the count() helper: that is `grep || true`, so an `if count -q` is true
  # whatever it finds and the guard never fires. Three of these were written that way first
  # and all three failed open, which is the same shape of bug this file exists to catch.
  if sed -n '/export const FINDING_FIELDS = \[/,/\];/p' "$APP_ERRORS_MJS" | grep -qiE 'run_?id'; then
    AE_OK=0
    echo "FAIL: collect-app-errors lists a run id as reportable; it joins telemetry to a person" >&2
  fi

  # 4. Scrub, then scan, then refuse. Scrubbing masks what is common and safely replaceable so
  # one unlucky operation name does not leave the job red and filing nothing forever; the
  # scanner is the backstop for whatever that missed; and a withheld report still turns the
  # run red so the field that carried it gets fixed.
  ae 'export const SCRUBS = \[' "$APP_ERRORS_MJS" 'declares no scrubbing'
  ae 'export const LEAK_CHECKS = \[' "$APP_ERRORS_MJS" 'declares no leak scanner'
  ae 'core\.setFailed.*withheld by the leak scanner' "$APP_ERRORS_YML" 'does not go red on a withheld report'
  ae 'not in the reportable field list' "$APP_ERRORS_MJS" 'does not refuse an unlisted field'
  ae 'core\.setFailed\(`Nothing was filed' "$APP_ERRORS_YML" 'does not stop when the module refuses'

  # A GUID must be masked on the way in, not merely detected on the way out. Both, in fact:
  # the scrub is what keeps the job alive and the check is what keeps it honest.
  ae '\{guid\}' "$APP_ERRORS_MJS" 'does not mask GUIDs'

  # 5. No model. This is the same assertion the error report carries, for the same reason: a
  # model summarising a stack trace paraphrases it, and a paraphrase is a wrong issue.
  if grep -qiE '(engine:|opencode|safe-outputs|OPENAI_API_KEY)' "$APP_ERRORS_YML"; then
    AE_OK=0
    echo "FAIL: collect-app-errors has grown a model" >&2
  fi

  if [ "$AE_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
fi

echo "── Stacked features ──────────────────────────────────────────────────────"

# Stacks are delivered by marker, not by label: every flat-mode rule still has to hold on a
# repository that has never seen a marker. The assertions here are grouped as the two halves
# of that contract. The first says the stack machinery exists and fails closed: an unreadable
# or missing marker must route a child down the flat path, never dispatch at a branch nobody
# resolved. The second says the flat path never learned about stacks: the default-path jobs
# and prompts carry no stack condition that could fire on an issue without markers.
STACK_OK=1
st() {
  grep -qE "$1" "$2" || { STACK_OK=0; echo "FAIL: stacked features ${3}" >&2; }
}
# The router's stack job is a block of a derived file, not a file of its own, so its
# assertions take the block on stdin: handing a multi-line string to grep as a filename
# fails with "File name too long" and reads as a wiring failure that is not one.
st_str() {
  # A here-string, not a pipe: grep -q exits on the first match, and under pipefail the writer's
  # SIGPIPE failed this check at random.
  grep -qE "$1" <<<"$2" || { STACK_OK=0; echo "FAIL: stacked features ${3}" >&2; }
}

# 1. The resolver. check-stack-branch reads the child's own marker first, then the
# split-parent chain; both are `|| true` so a flat body (no match) cannot fail the job --
# call-implement names this job in its needs, so a hard failure would block flat implements.
CHECK_STACK_JOB=$(sed -n '/^  check-stack-branch:$/,/^  [a-z0-9_-]*:$/p' "$ROUTER_YML")
if [ -n "$CHECK_STACK_JOB" ]; then
  st "stack-root-branch: \[\\^ \]\+" "$ROUTER_YML" 'has no marker regex for the feature branch'
  st_str 'exit 0' "$CHECK_STACK_JOB" 'resolver hard-fails instead of taking the flat path'
  st_str 'sed .s\|/\|%2F\|g.' "$CHECK_STACK_JOB" 'does not URL-escape the stack branch before the existence check'
  st_str 'sed -E .s/<!-- stack-root-branch: \(\[\^ \]\+\) -->/\\1/.' "$CHECK_STACK_JOB" 'does not strip the marker syntax off the branch'
  # The dupe guard: only stack implements run with head_branch = feat/N, so a flat implement,
  # dispatched on the default branch, can never match it.
  st_str 'head_branch == ..\$\{STACK_BRANCH\}..' "$CHECK_STACK_JOB" 'does not detect an in-flight implement on the feature branch'
  # Dispatch happens on the resolved ref, never on the event SHA. The `gh workflow run`
  # lives in dispatch-implement, which check-stack-branch gates: the two jobs verify the
  # branch exists, then hand off. The run needs a fresh App token -- GITHUB_TOKEN can
  # start no workflow -- and it reads repo-level secrets because a dispatch cannot forward
  # workflow-call ones, which is the activation prerequisite ownership.md documents.
  DISPATCH_JOB=$(sed -n '/^  dispatch-implement:$/,/^  [a-z0-9_-]*:$/p' "$ROUTER_YML")
  if [ -n "$DISPATCH_JOB" ]; then
    st_str 'ref="\$STACK_BRANCH"' "$DISPATCH_JOB" 'does not run a stack child on its feature branch'
    st_str 'gh workflow run agent-implement\.lock\.yml .* --ref "\$ref"' "$DISPATCH_JOB" 'does not dispatch the stack implement at all'
    st_str 'create-github-app-token' "$DISPATCH_JOB" 'dispatches with GITHUB_TOKEN, which can start no run'
    # A child blocked by an open sibling is held, and the sibling's landing releases it. Without
    # both halves a dependent child cuts from a feature branch that lacks its dependency (Lyceum
    # #112, dispatched alongside #111), or is held forever.
    st_str "stack-blocked != 'true'" "$DISPATCH_JOB" 'dispatches a child whose blockers have not landed'
    st 'name: Hold a child whose blockers have not landed' "$ROUTER_YML" 'never holds a child behind the siblings it is blocked by'
    st 'state merged --base "\$STACK_BRANCH"' "$ROUTER_YML" 'holds a child behind a blocker whose pull request already landed, which nothing releases again'
    st 'Released #\$child: everything it was blocked by has landed' "$PLUMBING_WF_YML" 'holds blocked children but never releases them'
  fi
  # The child's pull request targets the ref the run was dispatched on, taken from the run.
  # Asking the agent for it failed in practice (Lyceum #72, run 38694942046): it emitted no
  # base, the handler fell back to the default branch, and a bundle cut from the feature
  # branch would not replay there. Both halves are checked, because a prompt that asks again
  # would invite an explicit base that disagrees with the ref.
  st 'base-branch: \$\{\{ github\.ref_name \}\}' "$IMPLEMENT_WORKER_MD" 'leaves the pull request base to the agent instead of the dispatched ref'
  if grep -qE 'base="feat/N"|pass `base: "feat/N"`' "$IMPLEMENT_WORKER_MD"; then
    STACK_OK=0
    echo "FAIL: stacked features prompt asks the agent for the base again; the run already sets it" >&2
  fi
else
  # check-stack-branch serves only the implement route, so the CLI drops it from a router
  # that did not install implement. Nothing to assert then, and the section above must not
  # claim a pass for a job that is legitimately absent.
  :
fi

# 2. Completion. The merge of a child PR into a feature branch (base != default branch) is
# the only event that can mean "one fewer open child". land-stack-child, in
# agentics-pr-plumbing.yml, must be idempotent:
# the announcement carries <!-- stack-complete --> and a re-run that finds it stays silent.
st 'stack-complete' "$PLUMBING_WF_YML" 'has no idempotent completion marker on the root pull request'
st 'closingIssuesReferences\[0\]\.number // empty' "$PLUMBING_WF_YML" 'does not read the child PR to find the closed issue'
st 'split-parent: \[0-9\]+' "$PLUMBING_WF_YML" 'does not walk from the child to its feature issue'
st 'stack-root-pr: \[0-9\]+' "$PLUMBING_WF_YML" 'does not read the root pull request number off the feature issue'
# gh pr view and gh issue view answer OPEN, not open. An exact lowercase match on their state
# never matches, which left every root closed and every child done as far as completion knew.
# The child whose pull request just landed is done even if the gate has not closed its issue yet.
st '# Landed, though the gate may not have closed its issue yet' "$PLUMBING_WF_YML" 'counts the child that just landed as still open, so the stack never reads complete'
if grep -nE "(gh pr view|gh issue view)[^|]*--json state[^|]*\| *grep -q?x open" "$ROUTER_YML" "$PLUMBING_WF_YML" >/dev/null; then
  STACK_OK=0
  echo "FAIL: stacked features compares a GraphQL state (OPEN) to lowercase open; the root and children never read as open" >&2
fi

# 3. The gate. A child PR that lands on a feature branch closes exactly its own child issue
# there (GitHub's closing keywords do not fire off the default branch); the root is held
# for a person with the App token, so anybody reading the timeline can replace it. The
# marker test on the issue body is what makes both stack-specific and invisible flat.
if worker_installed merge-gate; then
  st 'stack-root-pr: \$PR -->' "$MERGE_GATE_WORKER_MD" 'does not test the feature issue for the root marker'
  st 'needs\.subject\.outputs\.stack_root == .true.' "$MERGE_GATE_WORKER_MD" 'has no root-hold branch before the merge step'
  # The stack step reads the subject's PR; with no subject it fails on an empty number.
  gate_stack_step=$(sed -n '/- name: Detect the pull request.s base and its role in a stack/,/run: |/p' "$MERGE_GATE_WORKER_MD")
  st_str "if: steps.subject.outputs.found == 'true'" "$gate_stack_step" 'runs the stack step without a subject, so a gate dispatched for a held root fails'
  st '\*\*Stack root held\.\*\*' "$MERGE_GATE_WORKER_MD" 'posts no human-readable hold explanation on the root'
  st 'gh issue close "\$ISSUE" --repo "\$REPO" --reason completed \|\| true' "$MERGE_GATE_WORKER_MD" 'does not close the child issue when its PR lands off the default branch'
  st 'needs\.subject\.outputs\.pr_base != .. \&\& needs\.subject\.outputs\.pr_base != github\.event\.repository\.default_branch' "$MERGE_GATE_WORKER_MD" 'gates the child-issue close on the base not being the default branch'
fi

# 4. The split. Refine creates the feature branch and the held root PR together with the
# children, then stamps markers on parent and children before any hand-over: the markers are
# what the resolver, the gate and the janitor read, so no new label exists to move. The root
# PR body must close the feature issue -- that is what ends the feature when the human merges.
if worker_installed refine; then
  REFINE_WORKER_MD="${WORKFLOWS_DIR}/agent-refine.md"
  st 'allowed-branches: \["feat/\*"\]' "$REFINE_WORKER_MD" 'does not constrain the feature branch name'
  st 'allowed-base-branches: \["main"\]' "$REFINE_WORKER_MD" 'lets the root target a branch other than the default'
  st 'preserve-branch-name: true' "$REFINE_WORKER_MD" 'does not preserve the feature branch name on root PR creation'
  # Refine stages its outputs and applies them itself, and gh-aw opens no pull request while a
  # worker is staged, not even one marked `staged: false`. The root has to be opened by the
  # workflow, and the stamp and the hand-over have to read that number, or every child goes flat.
  st '^  staged: true$' "$REFINE_WORKER_MD" 'no longer stages the body and children for validation before they are applied'
  st 'name: Open the stack root pull request' "$REFINE_WORKER_MD" 'never opens the root pull request; the staged handler only previews it'
  st 'PR_NUMBER: \$\{\{ steps\.root\.outputs\.pr_number' "$REFINE_WORKER_MD" 'stamps the stack markers without the root the workflow opened'
  st 'ROOT_PR: \$\{\{ steps\.root\.outputs\.pr_number' "$REFINE_WORKER_MD" 'hands the children over without the root the workflow opened'
  st 'stack-root-branch: %s' "$REFINE_WORKER_MD" 'does not stamp the feature branch on the parent issue'
  st 'Fixes #\$\{\{ inputs\.issue-number \}\}' "$REFINE_WORKER_MD" 'does not make the root PR close the feature issue'
  # The hand-over stamp: a child handed to implement carries the feature branch marker, so
  # the resolver reads it off the child body without chasing the chain first.
  st 'stack-root-branch: %s' "$REFINE_WORKER_MD" 'does not stamp the feature branch on each child at hand-over'
  # The children have to be found. gh-aw's sanitizer strips HTML comments from agent_output.json,
  # so the split-parent marker the agent writes never arrives, and staged, nothing links the
  # children as sub-issues either (Lyceum #45, run 38747143251: three children, none handed over).
  # The workflow tells the apply which issue the children belong to, and the apply stamps the
  # marker and links the sub-issue itself.
  CREATE_ISSUES_ACTION="${HERE}/../create-agent-issues/action.yml"
  # Dependencies travel as `Blocked by #aw_<id>` lines the apply resolves, never as the
  # blocked_by field: a value naming two siblings failed the staged preview and threw away a
  # finished refinement (Lyceum #45, run 38770811334).
  st 'never set the .blocked_by. field' "$REFINE_WORKER_MD" 'lets the agent express dependencies through blocked_by, which one bad value turns into a lost run'
  st 'Blocked by #aw_<id>' "$REFINE_WORKER_MD" 'asks for sibling numbers the agent cannot know yet'
  st 'parent-issue: \$\{\{ needs\.validate_output\.outputs\.outcome == .split.' "$REFINE_WORKER_MD" 'does not tell the apply which issue the split children belong to'
  st 'issues/\{issue_number\}/sub_issues' "$CREATE_ISSUES_ACTION" 'does not link split children as sub-issues of their parent'
  st 'split-parent: \$\{parent\}' "$CREATE_ISSUES_ACTION" 'does not stamp the split-parent marker that the sanitizer strips from the agent'
  # The guard against re-handing a child already handed over: it carries the refined label,
  # and handing it again would start a second implement on work in flight.
  st 'grep -qx "\$REFINED_LABEL"' "${WORKFLOWS_DIR}/agent-refine.md" 'does not skip an already-handed-over child'
fi

# 5. Housekeeping. The janitor's stack section is the backstop for every event the router can
# miss, and it ran unattended for months before stacks existed. Three of its guardrails are
# asserted here the way section 3's are. The marker test fails first on a repository without
# stacks, so the flat cost is one regex per open issue.
if [ -f "$HOUSEKEEPING_YML" ]; then
  st 'stack-root-pr: \(\\d\+\)' "$HOUSEKEEPING_YML" 'does not find the feature issues to sweep'
  st 'implement-pr: \(\\d\+\)' "$HOUSEKEEPING_YML" 'does not read each child pull request number'
  st "merged_at" "$HOUSEKEEPING_YML" 'does not test whether the child pull request actually landed'
  # The orphan close: a child whose named PR merged but whose issue never closed is closed
  # here. Both its closes state a reason, like every other close in the file.
  if ! grep -qE "github\.rest\.issues\.update\(\{ \.\.\.context\.repo, issue_number: child\.number, state: 'closed', state_reason: 'completed' \}\)" "$HOUSEKEEPING_YML"; then
    STACK_OK=0
    echo "FAIL: housekeeping no longer closes an orphaned child whose pull request landed" >&2
  fi
  # The flat guarantees. Section 3 must still refuse to close a stack parent (the root PR
  # closing the feature issue is what ends it, not the sweep), and section 4 must still not
  # delete a branch whose pull request is open -- an open root PR protects feat/N. The skip
  # is asserted on its real shape: the marker test inside the issues.some() predicate.
  st 'stack-root-branch: \\S\+ -->/\.test\(i\.body' "$HOUSEKEEPING_YML" 'no longer skips stack parents in the split-parent close'
  st "p\.state === 'open'\)\) continue" "$HOUSEKEEPING_YML" 'can delete a feature branch whose root pull request is still open'
fi

# 6. The compat guarantee, stated as absence. A repository without markers sees none of
# this: the default path carries no stack condition that could fire. The implement worker's
# prompt lines that name the markers are conditional on them being present on the issue.
if worker_installed implement; then
  # The instruction naming the marker exists (the marker-gated base instruction), and the
  # flat instruction ("propose against main") is still in place alongside it.
  st 'stack-root-branch: feat/N -->' "$IMPLEMENT_WORKER_MD" 'does not tell stack children to base their PR on the feature branch'
  st 'allowed-base-branches:' "$IMPLEMENT_WORKER_MD" 'does not declare the base-branch allowlist for create-pull-request'
  # The base allowlist denies everything the marker test did not name. main stays first and
  # unconditional; the feature pattern is additive, never a replacement.
  if [ "$(count -c '^    allowed-base-branches:' "$IMPLEMENT_WORKER_MD")" -ne 1 ]; then
    STACK_OK=0
    echo "FAIL: agent-implement.md declares allowed-base-branches more than once or not at all" >&2
  fi
  # `grep -q` would exit on the first match and SIGPIPE the sed still writing, which pipefail
  # reports as a failure: the check passed or failed on timing. Read the whole block instead.
  if ! sed -n '/allowed-base-branches:/,/^  [a-z]/p' "$IMPLEMENT_WORKER_MD" | grep '"main"' >/dev/null; then
    STACK_OK=0
    echo "FAIL: agent-implement.md allowed-base-branches dropped the default branch" >&2
  fi
  # The dispatch trigger must stay optional and marker-gated: a flat implement is a
  # workflow_call, never a dispatch, so the checkout ternary keys off workflow_dispatch.
  st 'workflow_dispatch' "$IMPLEMENT_WORKER_MD" 'no longer accepts workflow_dispatch'
fi

# 7. No stack label anywhere. Stack semantics live in markers on issues and pull requests;
# a label would have to be moved by the App token to raise events, and every new label is a
# new consumer-visible surface. Assert the absence of any stack-named label action.
if grep -nE "add-label .*$|add-labels$" "$ROUTER_YML" "$PLUMBING_WF_YML" "$MERGE_GATE_WORKER_MD" "${WORKFLOWS_DIR}/agent-refine.md" "$IMPLEMENT_WORKER_MD" 2>/dev/null |
   grep -qiE 'stack'; then
  STACK_OK=0
  echo "FAIL: a workflow adds a stack-named label; stack semantics belong to markers" >&2
fi

if [ "$STACK_OK" -eq 1 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi

# Scoped bot tokens (1.26.0) carry only what each job asks for. A job that dispatches a workflow
# needs actions: write and one that reads or edits a pull request needs pull-requests: otherwise
# the call fails ("Resource not accessible by integration") and, on a consumer, every gate stopped
# landing. Each job's app token must cover the calls made with it.
# shellcheck disable=SC2016 # the JavaScript is node's, not the shell's
token_js='
const fs = require("fs");
let bad = [];
for (const file of process.argv.slice(1)) {
  const lines = fs.readFileSync(file, "utf8").split("\n");
  let job = null, start = 0;
  const jobs = [];
  lines.forEach((l, i) => { const m = /^  ([a-z_]+):\s*$/.exec(l); if (m) { if (job) jobs.push([job, start, i]); job = m[1]; start = i; } });
  if (job) jobs.push([job, start, lines.length]);
  for (const [name, a, b] of jobs) {
    const body = lines.slice(a, b).join("\n");
    if (!body.includes("create-github-app-token")) continue;
    const perm = (k) => (new RegExp("permission-" + k + ": (read|write)").exec(body) || [])[1];
    const usesApp = body.includes("steps.app-token.outputs.token");
    if (!usesApp) continue;
    const short = file.split("/").pop() + " " + name;
    if (/gh workflow run|\/dispatches/.test(body) && perm("actions") !== "write") bad.push(short + ": dispatches without actions: write");
    if (/gh pr (view|edit|create|list|merge)|land-pull-request|link-pr-to-issue|rebase-stale-patch/.test(body) && !perm("pull-requests")) bad.push(short + ": reads pull requests without pull-requests");
    if (/gh run (view|download)|decide-agent-retry|land-pull-request|rebase-stale-patch/.test(body) && !perm("actions")) bad.push(short + ": reads runs without actions");
  }
}
if (bad.length) { console.error(bad.join("\n")); process.exit(1); }
'
if node -e "$token_js" "${WORKFLOWS_DIR}"/agent-*.md; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: a scoped bot token lacks a permission its job uses" >&2
fi

# The E2E API ignores the app's launch profile, whose applicationUrl overrides the job's URLs.
if grep -qF -- '--no-build --no-launch-profile > api.log' "${HERE}/../../templates/ci/app-ci-dotnet-next.yml"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: the E2E API starts with the app's launch profile, which overrides ASPNETCORE_URLS" >&2
fi
# Vendored skill scripts stay out of SAST, and the raw size-limit report reaches the artifact.
if grep -qxF '.agents/skills/*/scripts/' "${HERE}/../../templates/quality-gates/.semgrepignore" \
  && grep -qF 'WEB_DIRECTORY }}/size-limit.json' <(sed -n '/name: web-quality/,/retention-days/p' "${HERE}/../../templates/ci/app-ci-dotnet-next.yml"); then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: .semgrepignore misses the vendored skill scripts, or the web-quality artifact misses size-limit.json" >&2
fi

# The architecture facet: the boundary step keeps the app's lint:fsd verdict and also writes Steiger's
# JSON into web-quality, the architecture tests write their own TRX and upload it pass or fail, and
# the engineering-excellence job builds the facet and uploads it from main like the others.
ARCH_CI="${HERE}/../../templates/ci/app-ci-dotnet-next.yml"
arch_problems=""
fsd_step=$(sed -n '/name: FSD boundary check (Steiger)/,/- name: Architecture warnings (Steiger)/p' "$ARCH_CI")
grep -qF 'pnpm --filter "$WEB_PACKAGE" run lint:fsd || status=$?' <<<"$fsd_step" \
  && grep -qF 'exit "$status"' <<<"$fsd_step" \
  && grep -qF 'steiger ./src --reporter json > steiger-report.json' <<<"$fsd_step" \
  || arch_problems="$arch_problems the boundary step does not keep lint:fsd's verdict while writing Steiger's JSON;"
grep -qF 'node scripts/check-architecture.mjs --report "$WEB_DIRECTORY/steiger-report.json"' "$ARCH_CI" \
  || arch_problems="$arch_problems the web job does not run check-architecture.mjs;"
web_quality=$(sed -n '/name: web-quality/,/retention-days/p' "$ARCH_CI")
grep -qF 'WEB_DIRECTORY }}/steiger-report.json' <<<"$web_quality" && grep -qF 'WEB_DIRECTORY }}/steiger-version.txt' <<<"$web_quality" \
  || arch_problems="$arch_problems the web-quality artifact misses Steiger's report or version;"
grep -qF -- '--logger "trx;LogFileName=architecture.trx"' "$ARCH_CI" \
  && grep -qF 'name: architecture-tests' "$ARCH_CI" \
  || arch_problems="$arch_problems the architecture tests do not upload their own TRX;"
grep -qF 'node scripts/engineering-excellence.mjs architecture --out ee/architecture.json' "$ARCH_CI" \
  && grep -qF 'name: engineering-excellence-architecture' "$ARCH_CI" \
  || arch_problems="$arch_problems the engineering-excellence job does not build or upload the architecture facet;"
if [ -z "$arch_problems" ]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: architecture facet wiring:$arch_problems" >&2
fi

# The patterns facet: the api build writes each project's SARIF error log (escaped so MSBuild does not
# split it into a `version` property) and uploads it pass or fail, and the engineering-excellence job
# runs the report-then-ratchet check, builds the facet with the Semgrep part and uploads it from main.
patterns_problems=""
grep -qF -- '"-p:ErrorLog=dotnet-analyzers.sarif%2Cversion%3D2.1"' "$ARCH_CI" \
  || patterns_problems="$patterns_problems the api build does not write the escaped SARIF error log;"
analyzers_upload=$(sed -n '/name: Upload analyzer SARIF/,/retention-days/p' "$ARCH_CI")
grep -qF 'name: dotnet-analyzers' <<<"$analyzers_upload" && grep -qF '**/dotnet-analyzers.sarif' <<<"$analyzers_upload" \
  && grep -qF '!cancelled()' <<<"$analyzers_upload" \
  || patterns_problems="$patterns_problems the api job does not upload every project's SARIF as dotnet-analyzers;"
grep -qF 'node scripts/check-patterns.mjs --sarif ee/dotnet-analyzers' "$ARCH_CI" \
  || patterns_problems="$patterns_problems the engineering-excellence job does not run check-patterns.mjs;"
grep -qF 'node scripts/engineering-excellence.mjs patterns --out ee/patterns.json' "$ARCH_CI" \
  && grep -qF -- '--semgrep-rules .semgrep' "$ARCH_CI" \
  && grep -qF 'name: engineering-excellence-patterns' "$ARCH_CI" \
  || patterns_problems="$patterns_problems the engineering-excellence job does not build or upload the patterns facet;"
if [ -z "$patterns_problems" ]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: patterns facet wiring:$patterns_problems" >&2
fi

# The audit worklist (issue #582, phase 1): the engineering-excellence job builds ee/worklist.json after
# the facets from them and the raw reports, in a step that cannot fail the job (a consumer without the
# script skips it, a failed build is a warning), and uploads it from main for 90 days like the facets.
# Trivy's JSON reaches the job as a need that does not skip it.
worklist_problems=""
worklist_step=$(sed -n '/- name: Build audit worklist/,/- name: Complexity gate/p' "$ARCH_CI")
grep -qF 'node scripts/engineering-excellence.mjs worklist --out ee/worklist.json --facets ee' <<<"$worklist_step" \
  || worklist_problems="$worklist_problems the engineering-excellence job does not build the worklist after the facets;"
grep -qF "hashFiles('scripts/lib/worklist.mjs') != ''" <<<"$worklist_step" && grep -qF '!cancelled()' <<<"$worklist_step" \
  && grep -qF 'set -uo pipefail' <<<"$worklist_step" && ! grep -qF 'set -euo pipefail' <<<"$worklist_step" \
  && grep -qF '::warning::The audit worklist was not built' <<<"$worklist_step" \
  || worklist_problems="$worklist_problems the worklist step can fail the job;"
for input in '--api "$API"' '--web "$WEB_COBERTURA"' '--trivy "$TRIVY"' '--semgrep "$SEMGREP"' '--knip "$KNIP"' \
  '--jscpd jscpd-report/jscpd-report.json' '--steiger "$STEIGER"' '--trx "$TRX"' '--sarif ee/dotnet-analyzers' \
  '--bundle-report "$BUNDLE"' '--size-limit "$SIZE_LIMIT"'; do
  grep -qF -- "$input" <<<"$worklist_step" || worklist_problems="$worklist_problems the worklist step does not pass $input;"
done
grep -qF 'needs: [depth, api, web, sast-scan, deps-and-iac-report]' "$ARCH_CI" \
  && grep -qF 'with: { pattern: trivy-json, path: ee/trivy }' <(sed -n '/^  engineering-excellence:/,/^  engineering-excellence-security:/p' "$ARCH_CI") \
  || worklist_problems="$worklist_problems the engineering-excellence job does not wait for or download Trivy's JSON;"
worklist_upload=$(sed -n '/- name: Upload audit worklist/,/retention-days/p' "$ARCH_CI")
grep -qF 'name: engineering-excellence-worklist' <<<"$worklist_upload" && grep -qF 'path: ee/worklist.json' <<<"$worklist_upload" \
  && grep -qF 'retention-days: 90' <<<"$worklist_upload" && grep -qF "steps.worklist.outputs.built == 'true'" <<<"$worklist_upload" \
  && grep -qF "github.ref == 'refs/heads/main' && github.event_name != 'pull_request'" <<<"$worklist_upload" \
  || worklist_problems="$worklist_problems the worklist is not uploaded from main as engineering-excellence-worklist for 90 days;"
WORKLIST_SCRIPTS="${HERE}/../../templates/quality-gates/scripts"
[ -f "$WORKLIST_SCRIPTS/lib/worklist.mjs" ] && [ -f "$WORKLIST_SCRIPTS/engineering-excellence-worklist.schema.json" ] \
  && grep -qF "./engineering-excellence-worklist.schema.json" "$WORKLIST_SCRIPTS/engineering-excellence.mjs" \
  || worklist_problems="$worklist_problems the quality-gates template misses the worklist producer or its schema;"
if [ -z "$worklist_problems" ]; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: audit worklist wiring:$worklist_problems" >&2
fi

# The data-led audit (issue #582, phase 2). The `select` job picks the week's work from the health
# data before any model starts, and every way this can be wrong is quiet: an agent that runs on a
# clean repository, an audit that never runs because the selection could not be computed, a
# selection the agent cannot read, or a prompt that still explores the whole repository.
# shellcheck disable=SC2015
if worker_installed audit; then
  AUDIT_WORKER_MD="${WORKFLOWS_DIR}/agent-audit.md"
  select_problems=""
  sp() { select_problems="$select_problems $1;"; }
  audit_fm_end=$(awk 'NR>1 && /^---[[:space:]]*$/{print NR; exit}' "$AUDIT_WORKER_MD")
  audit_front=$(head -n "$audit_fm_end" "$AUDIT_WORKER_MD")
  audit_prompt=$(tail -n "+$((audit_fm_end + 1))" "$AUDIT_WORKER_MD")
  select_job=$(awk '/^  select:$/{f=1; print; next} f && /^  [a-z_]+:$/{exit} f' <<<"$audit_front")
  agent_steps=$(awk '/^steps:$/{f=1; next} f && /^[a-z-]+:/{exit} f' <<<"$audit_front")

  # The clean exit: the top-level if: reads the job's verdict, and activation waits for the job.
  [ -n "$select_job" ] || sp "has no select job"
  grep -qxF "if: needs.select.outputs.run_agent == 'true'" <<<"$audit_front" \
    || sp "does not gate the agent on the selection, so it runs on a clean repository"
  audit_on=$(awk '/^on:$/{f=1; next} f && /^[a-z-]+:/{exit} f' <<<"$audit_front")
  grep -qxF '  needs: [select]' <<<"$audit_on" \
    || sp "does not list select under on.needs, so activation reads an empty verdict and never runs"
  grep -qE '^    needs:' <<<"$select_job" && sp "gives select a needs: of its own; it runs before activation and may not depend on it"
  grep -qF 'run_agent: ${{ steps.select.outputs.run_agent }}' <<<"$select_job" \
    && grep -qF 'data_led: ${{ steps.select.outputs.data_led }}' <<<"$select_job" \
    || sp "select does not hand over run_agent and data_led"
  for permission in 'contents: read' 'actions: read' 'issues: read'; do
    grep -qF "      ${permission}" <<<"$select_job" || sp "select lacks ${permission}"
  done
  grep -qE '(contents|actions|issues|pull-requests): write' <<<"$select_job" && sp "select has a write permission; it only reads"

  # A selection that cannot be computed falls back to exploring; it never skips the audit.
  grep -qF 'set -uo pipefail' <<<"$select_job" && ! grep -qF 'set -euo pipefail' <<<"$select_job" \
    && grep -qF 'if [ -f scripts/audit-select.mjs ]; then' <<<"$select_job" \
    && grep -qF 'echo "run_agent=true"' <<<"$select_job" && grep -qF 'echo "source=none"' <<<"$select_job" \
    || sp "select can fail or skip the audit when the script is missing or crashes"
  grep -qF -- '--max-stories "$MAX_STORIES"' <<<"$select_job" && grep -qF 'MAX_STORIES: ${{ env.AUDIT_MAX_STORIES }}' <<<"$select_job" \
    || sp "select does not cap the selection at AUDIT_MAX_STORIES"
  grep -qF 'fetch-depth: 0' <<<"$select_job" && grep -qF 'filter: blob:none' <<<"$select_job" \
    || sp "select checks out no history, so the risk map cannot tell what changed"

  # One artifact name on both sides, and the janitor keeps it for next week's comparison.
  grep -qF 'name: audit-selection' <<<"$select_job" && grep -qF 'retention-days: 90' <<<"$select_job" \
    && grep -qF 'name: audit-selection' <<<"$agent_steps" && grep -qF 'path: /tmp/gh-aw/agent' <<<"$agent_steps" \
    || sp "the selection select uploads is not the one the agent job downloads to /tmp/gh-aw/agent"
  grep -qF 'audit-selection' "${HERE}/../cleanup-artifacts/action.yml" && grep -qF 'engineering-excellence-' "${HERE}/../cleanup-artifacts/action.yml" \
    || sp "cleanup-artifacts deletes the last selection and the worklist before the next audit reads them"

  # The backpressure and the filing jobs are as they were: a skipped agent skips both.
  conclude_job=$(awk '/^  conclude:$/{f=1; next} f && /^  [a-z_]+:$/{exit} f' <<<"$audit_front")
  empty_run_job=$(awk '/^  empty_run:$/{f=1; next} f && /^  [a-z_]+:$/{exit} f' <<<"$audit_front")
  grep -qF "needs.agent.result == 'success'" <<<"$conclude_job" \
    || sp "conclude no longer requires the agent to have succeeded"
  grep -qF "needs.agent.result == 'success'" <<<"$empty_run_job" \
    || sp "empty_run would fire on a clean exit, where the agent never started"
  grep -qE '^ *query: ' <<<"$select_job" && sp "select carries a query: line, which the backpressure assertion would read instead of skip-if-match"

  # Two prompts, one per source, and exactly one reaches the model.
  led_open="{{#if needs.select.outputs.data_led == 'true' }}"
  fallback_open="{{#if needs.select.outputs.data_led != 'true' }}"
  [ "$(grep -cF "$led_open" <<<"$audit_prompt")" = 1 ] && [ "$(grep -cF "$fallback_open" <<<"$audit_prompt")" = 1 ] \
    && [ "$(grep -c '^{{#if ' <<<"$audit_prompt")" = 2 ] && [ "$(grep -cx '{{/if}}' <<<"$audit_prompt")" = 2 ] \
    || sp "prompt does not hold exactly one data-led and one exploratory branch"
  led_prompt=$(awk -v open="$led_open" '$0 == open {f=1; next} f && $0 == "{{/if}}" {exit} f' <<<"$audit_prompt")
  fallback_prompt=$(awk -v open="$fallback_open" '$0 == open {f=1; next} f && $0 == "{{/if}}" {exit} f' <<<"$audit_prompt")
  grep -qF 'skill("pc-repo-audit")' <<<"$led_prompt" && sp "data-led prompt still runs the repository-wide audit skill"
  grep -qF '/tmp/gh-aw/agent/audit-selection.json' <<<"$led_prompt" || sp "data-led prompt does not read the selection"
  grep -qF 'skill("pc-plan-story")' <<<"$led_prompt" && grep -qF '`marker`' <<<"$led_prompt" \
    || sp "data-led prompt does not write stories with the item marker"
  grep -qF '`riskMap`' <<<"$led_prompt" && grep -qF '`judgement.slots`' <<<"$led_prompt" && grep -qF '${{ env.AUDIT_FOCUS }}' <<<"$led_prompt" \
    || sp "data-led prompt lost the judgement pass, its slots or the repository's focus"
  grep -qF '## Not yet enforced' <<<"$led_prompt" || sp "data-led report lost its Not yet enforced section"
  grep -qF "Never paste a scanner's message" <<<"$led_prompt" || sp "data-led prompt may paste a scanner's message into a public issue"
  grep -qF 'memory_smart_search' <<<"$led_prompt" && grep -qF 'memory_save' <<<"$led_prompt" && grep -qF 'open-issues.json' <<<"$led_prompt" \
    || sp "data-led prompt lost the memory or open-issue rules"
  grep -qF 'skill("pc-repo-audit")' <<<"$fallback_prompt" && grep -qF '${{ env.AUDIT_FOCUS }}' <<<"$fallback_prompt" && grep -qF '5 to 7 problems' <<<"$fallback_prompt" \
    || sp "exploratory fallback is no longer the audit it was"
  for fallback_step in 1 2 3 4 5 6 7; do
    grep -qE "^${fallback_step}\. " <<<"$fallback_prompt" || sp "exploratory fallback lost step ${fallback_step}"
  done

  # The item marker is one format in three places: the selection writes it, the prompt copies it,
  # and the filing step finds it again. A story trimmed from the end must keep it.
  AUDIT_ISSUES_CJS="${HERE}/../file-audit-issues/audit-issues.cjs"
  grep -qF 'audit-item:' "$AUDIT_ISSUES_CJS" && grep -qF 'audit.itemIds(issue.body)' "${HERE}/../file-audit-issues/action.yml" \
    && grep -qF 'audit.renderStory(story.body, report.number, story.markers)' "${HERE}/../file-audit-issues/action.yml" \
    || sp "filing step drops the item marker or files an item an open issue already tracks"

  # The script itself, run as the job runs it, without the network: nothing over a bar is a clean
  # exit, something is an agent run, and no data at all is the exploratory audit.
  AUDIT_SELECT_JS=""
  for candidate in "${HERE}/../../templates/quality-gates/scripts/audit-select.mjs" "${HERE}/../../../scripts/audit-select.mjs"; do
    [ -f "$candidate" ] && { AUDIT_SELECT_JS="$candidate"; break; }
  done
  if [ -n "$AUDIT_SELECT_JS" ] && command -v node > /dev/null; then
    select_tmp=$(mktemp -d)
    select_run() { # <name> <worklist json | ''> -> the outputs file
      : > "$select_tmp/$1.out"
      [ -z "$2" ] || printf '%s' "$2" > "$select_tmp/$1.worklist.json"
      GITHUB_REPOSITORY='' GITHUB_STEP_SUMMARY="$select_tmp/$1.md" GITHUB_OUTPUT="$select_tmp/$1.out" \
        node "$AUDIT_SELECT_JS" --offline --out "$select_tmp/$1.json" --max-stories 3 --changes "$select_tmp/changes.json" \
        ${2:+--worklist "$select_tmp/$1.worklist.json"} > /dev/null 2>&1 || echo "crashed=true" >> "$select_tmp/$1.out"
    }
    echo '{}' > "$select_tmp/changes.json"
    empty_checks='"complexity":null,"coverage":null,"mutation":null,"security":null,"deadCode":null,"duplication":null,"architecture":null,"patterns":null,"bundle":null'
    finding='{"id":"0123456789abcdef","check":"semgrep","kind":"finding","rule":"rule-a","path":"src/a.ts","line":3,"symbol":null,"value":1,"threshold":0,"baseline":null,"mode":"ratchet","message":null}'
    doc() { printf '{"schemaVersion":1,"facet":"worklist","generatedAt":"%s","data":{"limit":20,"unreadable":[],"checks":{%s,"semgrep":{"mode":"ratchet","total":%s,"truncated":false,"sources":["semgrep"],"items":[%s]}}}}' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$empty_checks" "$1" "$2"; }
    select_run clean "$(doc 0 '')"
    select_run work "$(doc 1 "$finding")"
    select_run none ''
    grep -qx 'run_agent=false' "$select_tmp/clean.out" && grep -qx 'clean=true' "$select_tmp/clean.out" && grep -qx 'data_led=true' "$select_tmp/clean.out" \
      && grep -qF 'The repository is clean' "$select_tmp/clean.md" \
      || sp "audit-select.mjs starts the agent on a repository with nothing over a bar, or does not say it is clean"
    grep -qx 'run_agent=true' "$select_tmp/work.out" && grep -qx 'selected=1' "$select_tmp/work.out" && grep -qx 'data_led=true' "$select_tmp/work.out" \
      && grep -qF '<!-- audit-item: ' "$select_tmp/work.json" \
      || sp "audit-select.mjs does not select a finding over its bar, or gives it no marker"
    grep -qx 'run_agent=true' "$select_tmp/none.out" && grep -qx 'data_led=false' "$select_tmp/none.out" && grep -qx 'source=none' "$select_tmp/none.out" \
      || sp "audit-select.mjs does not fall back to the exploratory audit when there is no health data"
    grep -q 'crashed=true' "$select_tmp"/*.out && sp "audit-select.mjs exits non-zero on an ordinary input"
    grep -qx 'story_slots=3' "$select_tmp/work.out" && grep -qx 'follow_up=false' "$select_tmp/work.out" \
      || sp "audit-select.mjs does not hand over story_slots and follow_up"
    # An open story for the selected unit holds its slot: the next run files one story fewer.
    work_marker=$(jq -r '.selected[0].marker' "$select_tmp/work.json" 2>/dev/null)
    jq -n --arg body "$work_marker" '[{number: 7, title: "Story", state: "open", stateReason: null, closedAt: null, body: $body, pulls: []}]' > "$select_tmp/issues.json" 2>/dev/null
    : > "$select_tmp/held.out"
    printf '%s' "$(doc 1 "$finding")" > "$select_tmp/held.worklist.json"
    GITHUB_REPOSITORY='' GITHUB_STEP_SUMMARY="$select_tmp/held.md" GITHUB_OUTPUT="$select_tmp/held.out" \
      node "$AUDIT_SELECT_JS" --offline --out "$select_tmp/held.json" --max-stories 3 --changes "$select_tmp/changes.json" \
      --worklist "$select_tmp/held.worklist.json" --issues "$select_tmp/issues.json" > /dev/null 2>&1 || echo "crashed=true" >> "$select_tmp/held.out"
    grep -qx 'story_slots=2' "$select_tmp/held.out" && grep -qx 'selected=0' "$select_tmp/held.out" \
      || sp "audit-select.mjs does not let an open audit story hold its slot"
    rm -rf "$select_tmp"
  fi

  # Closing the loop (issue #582, phase 3). The follow-up runs on the selection with no model and
  # whether or not the agent starts; it writes with the App token, never the run's own token; the
  # report's Since last audit section and the story cap come from the selection; and a graduation
  # pull request carries the merge train's hold label, so nothing but a person merges it.
  follow_up_job=$(awk '/^  follow_up:$/{f=1; print; next} f && /^  [a-z_]+:$/{exit} f' <<<"$audit_front")
  [ -n "$follow_up_job" ] || sp "has no follow_up job, so stories never close or reopen on the numbers"
  # gh-aw makes the agent need every custom job that does not need the agent: a follow-up that
  # needed only select would skip the audit whenever it was skipped or failed. So it needs the
  # agent, and runs whatever the agent did.
  grep -qxF '    needs: [select, agent]' <<<"$follow_up_job" \
    && grep -qxF "    if: \${{ !cancelled() && needs.select.outputs.follow_up == 'true' }}" <<<"$follow_up_job" \
    || sp "follow_up either becomes a dependency of the agent (a quiet week skips the audit) or does not run when the agent is skipped"
  grep -qF "needs.agent.result" <<<"$follow_up_job" && sp "follow_up depends on the agent's result; a clean week never starts the agent"
  grep -qF 'uses: ./.github/actions/audit-follow-up' <<<"$follow_up_job" && grep -qF 'token: ${{ steps.app-token.outputs.token }}' <<<"$follow_up_job" \
    && grep -qF 'permission-pull-requests: write' <<<"$follow_up_job" && grep -qF 'permission-contents: write' <<<"$follow_up_job" \
    || sp "follow_up does not write with the App token, so a graduation pull request would start no CI"
  grep -qE '^      (contents|issues|pull-requests): write' <<<"$follow_up_job" && sp "follow_up gives the run's own token a write permission; the App token writes"
  grep -qF 'follow_up: ${{ steps.select.outputs.follow_up }}' <<<"$select_job" && grep -qF 'story_slots: ${{ steps.select.outputs.story_slots }}' <<<"$select_job" \
    && grep -qF 'echo "follow_up=false"' <<<"$select_job" \
    || sp "select does not hand over follow_up and story_slots, or its fallback leaves them unset"
  grep -qF 'max-stories: ${{ needs.select.outputs.story_slots || env.AUDIT_MAX_STORIES }}' <<<"$conclude_job" \
    && grep -qF 'selection-file: ${{ runner.temp }}/audit-selection/audit-selection.json' <<<"$conclude_job" \
    && grep -qE '^    needs: \[select, ' <<<"$conclude_job" \
    || sp "conclude files more stories than open ones leave room for, or drops the Since last audit section"
  FOLLOW_UP_YML="${HERE}/../audit-follow-up/action.yml"
  FOLLOW_UP_CJS="${HERE}/../audit-follow-up/audit-follow-up.cjs"
  grep -qF 'lib.holdLabelFrom(routerText)' "$FOLLOW_UP_YML" && grep -qF 'MERGE_TRAIN_HOLD_LABEL' "$FOLLOW_UP_CJS" \
    && grep -qF 'lib.pullRequestDecision(pulls' "$FOLLOW_UP_YML" && grep -qF 'lib.reopenedBefore(comments)' "$FOLLOW_UP_YML" \
    || sp "audit-follow-up may open a graduation pull request without the hold label, reopen one a person closed, or reopen a story twice"
  grep -qiE 'merge(Pull|_pull|\.merge)|enablePullRequestAutoMerge|automerge' "$FOLLOW_UP_YML" && sp "audit-follow-up merges a pull request; graduation is a person's decision"
  grep -qF "audit.selectionAppendix(process.env.SELECTION_FILE)" "${HERE}/../file-audit-issues/action.yml" \
    || sp "file-audit-issues does not append the selection's Since last audit section"
  grep -qF 'audit-follow-up/audit-follow-up.cjs' "${HERE}/../audit-close/action.yml" && grep -qF 'numbers.beforeAfterLines(measured)' "${HERE}/../audit-close/action.yml" \
    || sp "audit-close closes a data-led report without its before and after numbers"
  grep -qF 'audit-follow-up:' "$FOLLOW_UP_CJS" && [ -n "$AUDIT_SELECT_JS" ] && grep -qF "FOLLOW_UP_MARKER = 'audit-follow-up'" "$(dirname "$AUDIT_SELECT_JS")/lib/audit-select.mjs" \
    || sp "the selection's follow-up comments and the parser audit-close reads disagree on the marker"

  if [ -z "$select_problems" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    echo "FAIL: the data-led audit:$select_problems" >&2
  fi
fi

# The lockfile check installs gh-aw into a folder of its own: a shared self-hosted runner keeps
# another repository's gh-aw version, and the pinned install then ran the wrong one.
if grep -qF 'XDG_DATA_HOME: /tmp/gh-aw-checks-' "${HERE}/../../templates/agentics/agentics-checks.yml"; then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
  echo "FAIL: agentics-checks installs gh-aw into the runner's shared extension folder" >&2
fi

echo
if [ "$FAIL" -eq 0 ]; then
  TcMsg="Route matrix: ${PASS} passed"
  echo "$TcMsg"
else
  echo "Route matrix: ${PASS} passed, ${FAIL} FAILED" >&2
fi

exit $((FAIL > 0))

---
# Managed by @plainconceptsplatform/workflows. Source: loops/workflows/shared/platform-defaults.md. Update with `workflows update --force`; consumer edits may be overwritten.
description: Shared network and safe-output defaults for catalog agent workflows, plus the verification rules every worker that builds or pushes has to follow. The body below is runtime-imported into each worker's prompt ahead of its own steps.

network:
  allowed:
    - defaults
    - forge.plainconcepts.com
    # opencode fetches its model registry from models.opencode.ai at startup; without
    # this host on the allowlist the fetch blocks bootstrap and the run stalls after
    # "init" until the runner kills it. The apex "opencode.ai" is not enough.
    - models.opencode.ai
    - node
    - github
    - dotnet
    - fonts
    - login.microsoftonline.com
    # centralised AgentMemory (App Service); the MCP shim needs it through the egress proxy
    - agentmemory-pro-01.azurewebsites.net

safe-outputs:
  threat-detection: false
  # A run that decides there is nothing to do says so in its own run. gh-aw otherwise files every
  # such run in an "[aw] No-Op Runs" issue that a person has to read and nobody acts on (Numa #887).
  noop:
    report-as-issue: false
---

## These runs are not interactive

- Nothing resumes you. A turn that ends with text and no tool call ends the whole run, and the work
  is discarded, whatever the text promised. "I'll read the context files first." as a last message
  is a finished run: the Pliny-Bot merge gate did exactly that on #801, ended in twenty-three
  seconds with exit code 0 and no outcome, and was retried twice before the pull request was handed
  to a person for nothing.
- So every message you write carries a tool call until the last one, which is the safe-output call
  the task names. Say what you are about to do and do it in the same message. Never announce a step
  and stop, never wait for a command, a reviewer or a "next turn".
- A command the bash tool reports as moved to the background is still running: poll its output file
  with tool calls (`sleep 40; tail -n 15 <file>`) until it shows an exit status, then go on.

## Verification, for every worker that builds or pushes

- Scope every check to the files you changed. This is the runner, not a preference: a
  whole-repository lint, build or test run exhausts its memory and gets killed mid-run, which
  fails the job with no useful output. Pass the changed paths to the linter (`pnpm exec biome
  check <files>`), build only the projects containing them, and run only the test project that
  covers them. Escalate to the full suite only after the scoped run passes and only when the
  change crosses a project boundary.
- Run nothing at all for a change that touches only documentation. A cold Release build on a
  shared runner is minutes the run does not get back.
- Never make a check pass by weakening it: not a deleted test, not a lowered threshold, not a
  skipped step. Fix the cause and run it again.
- Once the checks pass, run the project's lint fix command over the files you changed
  (`pnpm lint:fix`, `pnpm exec biome check --write <changed-files>`, or its equivalent), or
  correct what lint reports where no fix command exists. A branch that arrives with lint errors
  gets sent back for them.

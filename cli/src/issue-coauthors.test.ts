import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join, resolve } from "node:path";

import { describe, expect, it } from "vitest";
import { parse } from "yaml";

// load-issue-context names the issue's people as commit co-authors (PC_COMMIT_COAUTHORS, read by
// agent-harness's pc-commit-coauthor plugin). The resolver runs against an in-memory repository.
// Every fixture is synthetic.
const loops = resolve(import.meta.dirname, "../../loops");
const requireCjs = createRequire(import.meta.url);
/* eslint-disable @typescript-eslint/no-explicit-any */
const lib: any = requireCjs(join(loops, "actions/load-issue-context/coauthors.cjs"));

const human = (login: string, id: number, name: string | null = null) => ({ login, id, name, type: "User" });
const bot = (login: string) => ({ login, id: 99, name: null, type: "Bot" });
const labeled = (label: string, actor: object) => ({ event: "labeled", label: { name: label }, actor });

function fakeGithub(issues: Record<number, any>, events: Record<number, any[]>, users: any[]) {
  const listEvents = Symbol("listEvents");
  return {
    paginate: async (method: symbol, { issue_number }: { issue_number: number }) => {
      expect(method).toBe(listEvents);
      return events[issue_number] ?? [];
    },
    rest: {
      issues: {
        listEvents,
        get: async ({ issue_number }: { issue_number: number }) => ({ data: issues[issue_number] }),
      },
      users: {
        getByUsername: async ({ username }: { username: string }) => {
          const user = users.find((candidate) => candidate.login.toLowerCase() === username.toLowerCase());
          if (!user) throw new Error(`no user ${username}`);
          return { data: user };
        },
      },
    },
  };
}

const ADA = human("ada", 1, "Ada Lovelace");
const GRACE = human("grace", 2, "Grace Hopper");
const LINUS = human("linus", 3);
const USERS = [ADA, GRACE, LINUS, bot("platform-devbox[bot]")];

describe("issue co-author helpers", () => {
  it("reads Co-authored-by lines from the body and ignores anything else", () => {
    const body = "Story\n\nCo-authored-by: @ada\n- co-authored-by: @grace \nCo-authored-by: Linus <l@example.com>\nsee Co-authored-by: @nope inline\nCo-authored-by: @bad--login";
    expect(lib.explicitLogins(body)).toEqual(["ada", "grace"]);
    expect(lib.explicitLogins(null)).toEqual([]);
  });

  it("finds a split child's parent", () => {
    expect(lib.parentNumber("**Estimate:** 5 points\n\nParent feature branch: feat/1911\nBlocked by #1912")).toBe(1911);
    expect(lib.parentNumber("no parent")).toBeNull();
  });

  it("builds an entry the commit plugin accepts, with the noreply address", () => {
    expect(lib.entryFor(ADA)).toBe("Ada Lovelace <1+ada@users.noreply.github.com>");
    expect(lib.entryFor(LINUS)).toBe("linus <3+linus@users.noreply.github.com>");
    expect(lib.entryFor(human("ana", 4, 'Ana "Ani" $(Ruiz) `x` <a>'))).toBe("Ana Ani (Ruiz) x a <4+ana@users.noreply.github.com>");
  });
});

describe("resolveCoAuthors", () => {
  const repo = { owner: "acme", repo: "app" };

  it("names a human author, the human who added the work label and the assignees", async () => {
    const issue = { number: 10, user: ADA, body: "", assignees: [LINUS, bot("platform-devbox[bot]")] };
    const events = { 10: [labeled("implement", GRACE), labeled("implement", bot("platform-devbox[bot]")), labeled("bug", LINUS)] };

    const entries = await lib.resolveCoAuthors({ github: fakeGithub({}, events, USERS), ...repo, issue });

    expect(entries).toEqual([
      "Ada Lovelace <1+ada@users.noreply.github.com>",
      "Grace Hopper <2+grace@users.noreply.github.com>",
      "linus <3+linus@users.noreply.github.com>",
    ]);
  });

  it("credits a bot-opened split child's parent people", async () => {
    const parent = { number: 1911, user: ADA, body: "Co-authored-by: @linus", assignees: [] };
    const child = { number: 1913, user: bot("platform-devbox[bot]"), body: "Parent feature branch: feat/1911", assignees: [] };
    const events = { 1913: [labeled("implement", bot("platform-devbox[bot]"))], 1911: [labeled("refine", GRACE)] };

    const entries = await lib.resolveCoAuthors({ github: fakeGithub({ 1911: parent }, events, USERS), ...repo, issue: child });

    expect(entries).toEqual([
      "linus <3+linus@users.noreply.github.com>",
      "Ada Lovelace <1+ada@users.noreply.github.com>",
      "Grace Hopper <2+grace@users.noreply.github.com>",
    ]);
  });

  it("names nobody on a bot issue no person touched, and stops at the cap", async () => {
    const lonely = { number: 5, user: bot("github-actions[bot]"), body: "Nightly E2E is failing", assignees: [] };
    expect(await lib.resolveCoAuthors({ github: fakeGithub({}, {}, USERS), ...repo, issue: lonely })).toEqual([]);

    const busy = { number: 6, user: ADA, body: "", assignees: [GRACE, LINUS] };
    expect(await lib.resolveCoAuthors({ github: fakeGithub({}, {}, USERS), ...repo, issue: busy, max: 2 })).toHaveLength(2);
  });
});

describe("load-issue-context action", () => {
  it("exports the co-authors to the agent and keeps them in the context file", () => {
    const action = parse(readFileSync(join(loops, "actions/load-issue-context/action.yml"), "utf8"));
    const step = action.runs.steps[0];
    expect(step.env.COAUTHORS_LIB).toBe("${{ github.action_path }}/coauthors.cjs");
    expect(step.with.script).toContain("core.exportVariable('PC_COMMIT_COAUTHORS', coAuthors.join(';'))");
    expect(step.with.script).toContain("coAuthors,");
  });
});

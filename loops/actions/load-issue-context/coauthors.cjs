// Managed by @plainconceptsplatform/workflows. Source: loops/actions/load-issue-context/coauthors.cjs. Update with `workflows update --force`; consumer edits may be overwritten.
'use strict';

// The people an issue's work is for, as `Name <id+login@users.noreply.github.com>` entries the
// agent-harness `pc-commit-coauthor` plugin adds to every agent commit (PC_COMMIT_COAUTHORS).
// A bot opens many issues (a refine split, an audit), so the author alone loses the person: the
// human who added the work label approved the work (authorize-bot-work only takes it from a
// human), and a split child inherits its parent's people. The noreply address links the commit to
// the account even when the email is private.

const LOGIN = /^[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}$/;

const isBot = (user) => !user || user.type === 'Bot' || String(user.login ?? '').endsWith('[bot]');

// `Co-authored-by: @login` lines in the issue body: the place a person names someone the other
// signals miss. Only the body, which only its author and the repository's writers can edit.
function explicitLogins(body) {
  const logins = [];
  for (const match of String(body ?? '').matchAll(/^[ \t>*-]*co-authored-by:[ \t]*@([A-Za-z0-9-]+)[ \t]*$/gim)) {
    if (LOGIN.test(match[1])) logins.push(match[1]);
  }
  return logins;
}

// A refine split child names its parent's feature branch.
function parentNumber(body) {
  const match = /Parent feature branch:\s*`?feat\/(\d+)/i.exec(String(body ?? ''));
  return match ? Number(match[1]) : null;
}

function labelers(events, workLabels) {
  return (events ?? [])
    .filter((event) => event.event === 'labeled' && workLabels.includes(event.label?.name) && !isBot(event.actor))
    .map((event) => event.actor.login);
}

function peopleOf(issue, events, workLabels) {
  return [
    ...(isBot(issue.user) ? [] : [issue.user.login]),
    ...labelers(events, workLabels),
    ...(issue.assignees ?? []).filter((user) => !isBot(user)).map((user) => user.login),
  ];
}

// The shell receives the entry inside double quotes, so the plugin refuses anything it would
// expand; drop those characters here so a display name like `Ana "Ani" Ruiz` still credits her.
function trailerName(user) {
  const name = String(user.name ?? '').replace(/[<>"`$\\\p{Cc}]/gu, '').replace(/\s+/g, ' ').trim();
  return name || user.login;
}

const entryFor = (user) => `${trailerName(user)} <${user.id}+${user.login}@users.noreply.github.com>`;

function unique(logins) {
  const seen = new Set();
  return logins.filter((login) => {
    const key = login.toLowerCase();
    if (seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

async function resolveCoAuthors({ github, owner, repo, issue, workLabels = ['implement', 'refine'], max = 5 }) {
  const eventsOf = (issueNumber) =>
    github.paginate(github.rest.issues.listEvents, { owner, repo, issue_number: issueNumber, per_page: 100 });

  const logins = [...explicitLogins(issue.body), ...peopleOf(issue, await eventsOf(issue.number), workLabels)];
  const parent = isBot(issue.user) ? parentNumber(issue.body) : null;
  if (parent && parent !== issue.number) {
    const { data } = await github.rest.issues.get({ owner, repo, issue_number: parent });
    logins.push(...explicitLogins(data.body), ...peopleOf(data, await eventsOf(parent), workLabels));
  }

  const entries = [];
  for (const login of unique(logins)) {
    if (entries.length >= max) break;
    const { data: user } = await github.rest.users.getByUsername({ username: login });
    if (!isBot(user)) entries.push(entryFor(user));
  }
  return entries;
}

module.exports = { entryFor, explicitLogins, isBot, labelers, parentNumber, peopleOf, resolveCoAuthors, trailerName };

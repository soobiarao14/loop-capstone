# Loop Engineering Capstone — Your One Daily Loop

**"Your One Daily Loop — an unattended documentation-freshness loop."**

A small, boring, safe, unattended loop that keeps a tiny set of project
documentation in agreement with the actual repository — once a day, forever,
until you stop it.

> **Honest status:** this system is built and its acceptance tests pass. The
> one-week unattended observation period has **not** been run yet. The real
> start date/time is recorded in `progress.md` when it begins. Nothing in this
> repository claims the week is complete.

---

## WHAT

A daily unattended loop that:

1. Wakes up (Windows Task Scheduler).
2. Reads its persistent memory (`progress.md`) **first**.
3. Scans `docs/` for **concrete, verifiable** stale documentation.
4. Fixes the smallest stale line in an **isolated git worktree**.
5. Has an **independent checker** verify the fix against the actual diff.
6. Creates a **GitHub PR only when the checker passes**.
7. Records everything in `progress.md` and the logs.

It never edits `main` directly, never auto-merges, and stops and asks a human
when it cannot proceed safely.

## WHY

A boring recurring chore is safer than an arbitrary autonomous agent. The loop
does one small, reversible, verifiable thing. Every change ships as a PR under
a human's eye. There is no prompt-in-the-loop at runtime: the maker and checker
are deterministic scripts constrained by a written skill, so a week of
unattended runs is auditable line by line.

## HEARTBEAT

- `loop/run-heartbeat.cmd` is the production entry point used by the scheduled
  task. It forces the **real GitHub connector** (`gh`).
- `loop/run-loop.ps1` is the engine. It refuses to overlap a running instance
  (exclusive lock), logs every heartbeat, uses absolute paths, and starts in
  the repository directory.
- `loop/setup-task-scheduler.ps1 -Enable` registers the daily task;
  `loop/disable-loop.cmd` stops it immediately (`loop/.disabled` + disabled
  task). If a scheduled run is missed, the next run simply picks up from the
  spine — nothing depends on the clock catching up.
- `loop/run-loop.cmd` is the manual launcher for testing.

## SPINE

`progress.md` is the loop's only persistent memory: last heartbeat, run ID,
processed candidates, PASS/FAIL/PR history, consecutive failures, budget usage,
NEEDS HUMAN state, and the next planned action. It is read FIRST on every run,
so a new run is **never** treated as empty state, and no documentation issue is
reprocessed once handled. It is intentionally **not tracked in git** — it is
runtime state on this machine (`progress.md.example` shows the shape).

## SKILL

`skill/docs-freshness.md` is the authoritative procedure the maker follows:
read the spine, inspect the docs, identify only concrete verifiable staleness,
reproduce it, make the smallest change, run checks, compare against repo
state, report exactly what changed, and never touch unrelated files. It
explicitly **prohibits speculative documentation changes**. Every run hashes
the skill into its evidence so a drift between maker and checker is caught.

## WORKTREE

Every maker runs in its own `git worktree` at
`loop/worktrees/<run-id>/<candidate>` on a branch `loop/<run-id>/<candidate>`.
The maker is structurally unable to touch `main`. Abandoned worktrees are
cleaned up after 72 hours.

## MAKER

`loop/lib/maker.ps1` implements the maker. Given a candidate it reproduces the
exact claim on the exact line, replaces only the stale token with the
ground-truth value, validates (self-check, `git diff --check`,
`python app/src/server.py --check`), commits a single documented change, and
reports the commit SHA. It refuses to run in the primary tree.

## CHECKER

`loop/lib/checker.ps1` is the independent reviewer. It recomputes the expected
value itself from the ground truth, inspects the **actual git diff** (one file,
one line, one token, pure `found -> expected` substitution), re-runs the
verification, checks scope, and returns exactly **PASS** or **FAIL** with
numbered reasons. A checker that approves everything is a failure of this
project.

## CONNECTOR

`loop/lib/connector.ps1` creates PRs with the **GitHub CLI** (`gh`) after (and
only after) a PASS: it pushes the candidate branch and runs
`gh pr create --base main --head <branch>`, recording the number/URL. It never
auto-merges and refuses to run on a FAIL verdict. A **local test-double mode**
(clearly labeled) exercises the identical gating logic against a throwaway
bare repository for tests and the demo — it never fabricates a GitHub event.
Credentials are never written to files or logs.

Setup (Day 0, one time): install the GitHub CLI, `gh auth login`, set the
origin remote, then `gh repo view` must succeed.

## BUDGET

`loop/config.json` sets hard limits: candidates per heartbeat, maker/reviewer
attempts per candidate, total work per run, max consecutive failures, and a
max run time. When a budget is exceeded the loop stops, logs
`BUDGET`, updates the spine, and raises **NEEDS HUMAN** when appropriate. It
never retries indefinitely.

## OBSERVABILITY

Every run writes `loop/logs/<run-id>.log` and appends to `loop/logs/loop.log`:
timestamp, run ID, heartbeat result, candidates found, maker result, reviewer
result, PR result, budget usage, failure reason, and **NEEDS HUMAN**. A human
can diagnose an overnight failure from the logs + `progress.md` without
replaying the run. `loop/verify-setup.ps1` prints a baseline checklist and
writes `loop/setup-status.json`.

## HUMAN

The loop enters an explicit **NEEDS HUMAN** state (recorded in `progress.md`,
logs, and exit code 2) when: consecutive failures reach the limit, the reviewer
repeatedly rejects candidates, the connector is unavailable, a budget is
exceeded, or the repository state is unsafe. While the flag is set, the loop
**halts** on the next heartbeat instead of continuing. It never silently
recovers.

## CONCEPT 15

Humans must keep reading what the loop ships. `weekly-review.md` is the review
template for that: what changed, how many PRs, did you read every change, did
anything surprise you, does your understanding keep up, should the loop slow
down, what changes before continuing.

---

## Quick start

```text
loop\verify-setup.ps1                  # baseline environment check
loop\run-loop.cmd                      # manual heartbeat (safe, no daily clock)
loop\run-heartbeat.cmd                 # production-style run (forces gh mode)
loop\tests\run-acceptance-tests.ps1    # deterministic tests A-F
loop\demo\run-demo.ps1                 # controlled local demonstration
loop\setup-task-scheduler.ps1 -Enable  # register the once-daily heartbeat
loop\disable-loop.cmd                  # stop it
```

See `RUNBOOK.md` for the Day-0 -> Days-1-7 -> end-of-week procedure.

## Repository layout

```text
progress.md            persistent spine (runtime state, git-ignored)
skill/docs-freshness.md  the constant procedure
docs/                    the documentation the loop keeps fresh
app/                     small ground-truth app the docs describe
loop/
  run-loop.ps1           heartbeat orchestrator
  run-loop.cmd           manual launcher
  run-heartbeat.cmd      scheduled-task entry
  setup-task-scheduler.ps1  enables/disables the daily task
  disable-loop.cmd       emergency stop
  verify-setup.ps1       day-0 baseline checks
  lib/                   engine (config, spine, freshness, worktree,
                         maker, checker, connector, budget, logs)
  agents/                maker/checker rules
  tests/                 acceptance tests + fixture code
  demo/                  controlled local demo
  config.json            loop configuration and budgets
RUNBOOK.md               the seven-day operating procedure
weekly-review.md         the human review template
```
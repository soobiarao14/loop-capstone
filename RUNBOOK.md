# RUNBOOK — seven days of the documentation-freshness loop

This runbook is for a human operator running the loop **unattended for seven
real days**. Do not fabricate any of it. The one-week period is real: it has a
recorded start and an end, and success is judged by what the logs and
`progress.md` actually show.

## DAY 0 — setup

1. **Install the GitHub Connector (one time).**
   - Install the GitHub CLI (`gh`) if missing.
   - `gh auth login` and confirm it works: `gh auth status`.
   - Create the GitHub repository and set the remote:
     `git remote add origin https://github.com/<you>/loop-capstone.git`
     `git push -u origin main`
   - Confirm `gh repo view` succeeds.
2. **Baseline verification.**
   - `loop\verify-setup.ps1`
   - Every hard check must print PASS. `gh auth` must print PASS before the
     heartbeat is enabled (the loop raises NEEDS HUMAN if the connector is
     unavailable).
3. **Run the acceptance tests** (do not skip):
   - `loop\tests\run-acceptance-tests.ps1` -> all A–F PASS.
4. **Run the controlled demo once:**
   - `loop\demo\run-demo.ps1` -> good fix PASS->PR; bad fix FAIL->no PR.
5. **Enable the heartbeat.**
   - `loop\setup-task-scheduler.ps1 -Enable -Time 04:00`
   - Record the **actual start date/time** in `progress.md`
     (`start_of_week_run` field / header) — the spine already records
     `last_heartbeat`, so the first enabled run is the recorded start.
   - Confirm one manual production run works:
     `loop\run-heartbeat.cmd` -> review `loop\logs\<run-id>.log` and
     `progress.md`.

## DAYS 1–7 — let it run

- Let the scheduled heartbeat run. Do not drive it by hand.
- **Daily (5 minutes):**
  - View the newest run log: `loop\logs\loop.log` (tail).
  - Read `progress.md`: state, consecutive failures, PRs created.
  - **Review every PR the loop created.** Read the actual diff. Merge it if and
    only if you are satisfied. The loop never merges.
- Do **not** "help" the loop fix docs by hand — that is what it is for.
- If a PR is genuinely wrong, close it and note it in `weekly-review.md` and
  `progress.md`; that is exactly the feedback the human review step exists for.

## FAILURE — diagnose before changing anything

1. Read `progress.md` first: state, `needs_human_reason`, consecutive failures,
   the failed candidates.
2. Read the most recent `loop\logs\<run-id>.log` and `loop\logs\loop.log`.
3. Diagnose BEFORE touching anything:
   - `NEEDS HUMAN: connector unavailable` -> `gh auth status`; fix auth.
   - `NEEDS HUMAN: consecutive / reviewer rejected` -> look at the candidate
     and the checker's numbered reasons in the log.
   - `budget exceeded` -> check the config budget numbers.
4. Only after the diagnosis: fix the cause, then either
   `progress.md` can be edited (set `needs_human=false`) or run once with the
   reviewer's blessing. The loop refuses to continue while the flag is set.

## END OF WEEK — honest accounting

After seven real days, do not guess. Count from `progress.md` and the logs:

- runs performed (total_runs)
- candidates found (total_candidates)
- PASS (total_passes)
- FAIL (total_failures)
- PRs created (total_prs)
- human handoffs (total_human_handoffs)
- **Review all shipped changes**: open every PR and read every diff.

Then fill in `weekly-review.md` truthfully and stop or reconfigure the loop.

## Safety rules that never bend

- main is only ever touched by humans. The loop works in worktrees.
- a PR is created only after an independent PASS.
- FAIL never produces a PR.
- The loop stops and asks a human rather than guessing.
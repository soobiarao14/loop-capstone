# Skill: docs-freshness

Authoritative procedure for the loop-capstone documentation-freshness chore.
Every maker and checker run MUST read this file first (its content hash is
recorded in each run's evidence). Nothing in this skill permits changing how
the loop decides a fix; it constrains how a fix is made and reviewed.

## Purpose

Keep a small set of project documentation in agreement with the actual,
verifiable state of the repository. This is a boring recurring chore, not a
creative writing exercise.

## Ground truth (read these, never edit them in a maker run)

- `app/version.json` -> current shipped `version` (e.g. "2.3.0")
- `app/routes.json` -> the real HTTP routes
- `app/config.example.yml` -> the real dashboard port (`server.port`)
- `app/src/*.py` -> the real code; env vars it actually reads
  (`os.environ.get`, `os.getenv`) and the real entrypoints

## The exact procedure (mandatory order)

1. **Read the spine.** Read `progress.md` FIRST. Never start from an assumed
   empty state. Learn what was already processed, fixed, blocked, or deferred.
   Never re-process a claim that is already recorded as handled.
2. **Inspect documentation.** Scan only files under `docs/`. Read the ground
   truth files. Never inspect unrelated areas of the repository.
3. **Identify only concrete, verifiable stale information.** A claim is a
   candidate ONLY when it fails verification against ground truth:
   - version text differs from `app/version.json` `version`
   - port number differs from `app/config.example.yml` `server.port`
   - a referenced file path does not exist in the repository
   - a command references a Python entrypoint that does not exist while the
     ground-truth entrypoint (`app/src/server.py`) does
   - a `/api/...` route in docs is not present in `app/routes.json`
   - an env var named in docs is not read by `app/src/*.py`
   Anything else (opinions, "should", "soon", TODOs) is NOT a candidate.
4. **Reproduce/verify the issue.** Re-check the claim against ground truth on
   the exact line. If it cannot be reproduced exactly, stop and report FAIL.
5. **Make the smallest safe documentation change.** Change ONLY the value on
   the exact claimed line. One line, one token. Never reword, reflow,
   reorder, or "improve" the prose.
6. **Run relevant checks.** Run `python app/src/server.py --check`, plus
   `git diff --check`. If the change touched a Python file (never allowed for
   this maker), compile-check it.
7. **Compare the change against the actual repository state.** Confirm the new
   value now matches ground truth and that no other file or line changed.
8. **Report exactly what changed.** Report file, line, before and after
   values, the worktree commit SHA, and the resulting diff.
9. **Never modify unrelated files.** The diff must touch exactly one line of
   exactly one `docs/` file.

## Hard prohibitions (violating any of these is grounds for a FAIL verdict)

- NO speculative documentation changes. No guesses, no style edits, no
  "freshening up". If the ground truth cannot determine the fix, do not fix.
- NO changes to code, config, version.json, routes.json, or any file outside
  `docs/`. The maker only ever edits documentation.
- NO multi-line changes, NO rewording, NO moving content.
- NO changes to the exact claim token's neighbors.
- NEVER edit `progress.md` or create a PR from the maker or checker. Only the
  orchestrator touches the spine and the connector.
- NEVER change a value to anything other than the verified ground-truth value.
- NEVER "fix" a doc by deleting a whole section. Deletion of a single removed
  route token is permitted only when ground truth proves the route is gone.

## Definition of done (PASS)

- The claim now verifies as fresh against ground truth.
- The diff is exactly one line in one `docs/` file.
- `git diff --check` is clean.
- `python app/src/server.py --check` exits 0.
- No unrelated file is touched.
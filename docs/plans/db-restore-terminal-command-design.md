# Design: one terminal command to refresh the local DB from production (+ live top-bar pills)

Status: draft for approval (2026-12-13). Size: small change (short design, no separate review round).

## Intent

When DB sync turns amber, the operator refreshes the local DB with a fresh production dump. Today that is a manual
routine run from two projects:

1. `cap production db:dump` + `cap production db:dump[get]` in goggles_main (downloads `db/dump/production.sql.bz2`);
2. rename it `production-<NNNN>-backup.sql.bz2`, NNNN guessed by hand ("the latest update pushed to production");
3. copy it as `development.sql.bz2`;
4. `bin/rails db:rebuild` in goggles_main;
5. in admin2: sign in again, Acknowledge the old remote writes on `/db_sync`, refresh DB sync.

A bare `db:rebuild` skips the restore wizard's post-steps, so steps 5 (and a few silent ones: `ar_internal_metadata`
left as `production`, Data-Fix generation not bumped) are needed. Goal: **one admin2 command for steps 1-5**, with the
index computed instead of guessed. Side request: the top-bar status pills must update as soon as a forced check (DB
sync "Check now", FIN page "Check now") finishes, without a manual page reload.

## Goals

- `bin/rails db_restore:rebuild` (run in goggles_admin2):
  1. **Checks first**, before contacting production: the wizard's preconditions (`DbRestore::Preconditions`: target
     guards, ops DB, no other open run, Outbox queue empty, no live push run, no blocking job, Data-Fix reviews only
     with `discard_reviews=1`). Refused = exit with the reasons, nothing fetched, nothing touched.
  2. **Fetch**: runs `bundle exec cap production db:dump`, then `bundle exec cap production 'db:dump[get]'` in the
     goggles_main root (unbundled env, the operator's terminal attached: SSH prompts work). A failing command aborts
     with nothing touched locally.
  3. **Name**: renames `goggles_main/db/dump/production.sql.bz2` to `production-<NNNN>-backup.sql.bz2`, where NNNN
     (`%04d`) is the highest `Ops::SqlScript#seq` in state `applied` / `executed_unreported` (with the queue empty,
     that is the last script pushed). If the name is taken: `production-<NNNN>-backup-2.sql.bz2`, `-3`, ... (never
     overwrite a numbered dump). Then copies it as `development.sql.bz2` (overwritten, as today), so a bare
     `db:rebuild` in goggles_main keeps working as a fallback.
  4. **Inspect**: `DbRestore::DumpInspector` (production header, core tables, schema not newer than local, dump time);
     errors abort before the prompt.
  5. **Confirm**: prints dump file + dump time, target DB, the checks; `Proceed? [y/N]` (`yes=1` skips it).
  6. **Load + post-steps**: the wizard's own path, inline in the rake process: lock, pause queues, wait for running
     jobs, capture (API URL + token of the background admin user, `Ops::BackgroundCredentials.user`), load
     (`DbRestore::Loader`), `DbRestore::PostSteps` (environment back to development, API URL + token re-applied,
     staging purged, Data-Fix generation bumped, remote writes older than the dump time covered, lock released,
     queues resumed, DB sync check). Prints each step and the final DB sync verdict with its reasons.
- `from=<basename or path>`: skip steps 2-3 and load an existing dump (same checks, inspection, prompt, load).
- `snapshot=1`: take the wizard's safety snapshot before the load (off by default, see calls below).
- The run is an `Ops::RestoreRun` like the wizard's, so it shows in the restore history and its events
  (`db_restore.*`) say it came from the terminal command.
- **Live pills**: `shell_controller.js` reloads `turbo-frame#shell-status` (debounced, ~1 s) on every
  `app-notification` document event (DB sync check stored → `Drift::Notifier.ping`; FIN watcher change / manual-check
  feedback; Season board pings). The 5-minute timer stays as the fallback when Solid Cable is not available.

## Non-goals

- Catching up automatically after a bare `db:rebuild` run from goggles_main (option 1 below); the bare command keeps
  working as before (with the manual Acknowledge).
- Changes to goggles_db (`db:rebuild`, `db:dump`) or goggles_main (cap tasks).
- Archiving old dumps into `goggles_main/db/dump/prod/`; pruning dumps.
- Replacing the web wizard (it stays, with its own terminal fallback).

## Anti-goals (a failure even if it "works")

- Contacting production (or renaming files) when the restore would be refused anyway.
- Overwriting an existing numbered dump.
- Running with Outbox scripts not yet applied on the server (local changes lost, index wrong).
- Leaving the restore lock held after a failure that happened before MySQL was touched (the wizard's rule: before the
  drop a failure releases the lock and resumes the queues; after it the run is `interrupted` and the lock stays).

## Approaches considered

1. **Admin2 catches up after a bare `db:rebuild`**: detect the rebuild (`ar_internal_metadata` says `production`),
   identify the loaded dump, run the post-steps that need nothing captured before the load. Keeps the routine as is,
   but the token is already lost (sign-in still needed) and the dump identification is a guess.
2. **One admin2 command that fetches, names, loads and runs the post-steps** (chosen by Steve, 2026-12-11): reuses the
   wizard's code, removes the sign-in and the Acknowledge, computes the index.
3. **goggles_db `db:rebuild` writes a marker row** (dump name + time) read by admin2: needs an engine release and still
   leaves the post-steps to admin2; nothing gained over 1. Dropped.

## Decided in the conversation

- Option 2; the fetch is part of the command (Steve, 2026-12-13); the index comes from admin2: the last script applied
  on production at dump time; the routine's `development.sql.bz2` copy stays.

## Calls made here (to check)

- Task name `db_restore:rebuild` (namespace of the existing terminal helpers `db_restore:status` / `abandon`).
- Fetch is the default; `from=` is the way to skip it.
- No safety snapshot by default: the Outbox queue must be empty, so nothing local can be lost, and a failed load is
  fixed by loading again; `snapshot=1` keeps the option.
- One `y/N` prompt (the existing rake convention of `Maintenance::RakeRunner`), `yes=1` to skip; no typed DB name.
- Name clash suffix `-2`, `-3` (before `.sql.bz2`).
- No background admin user (or no token): the load goes on, the summary says to sign in again.

## Left to the builder

- How the run is told apart in the history (e.g. a third `Ops::RestoreRun::MODES` value or a field in
  `confirmations`), and how the `Restorer` is driven inline (a confirmed run + `Restorer#call` in mode `load`, no job
  id) without changing the wizard's behaviour.
- Ctrl-C / crash during the load: same outcome as a failed job (run `interrupted`, lock kept), plus the printed
  recovery: the progress page or `db_restore:abandon`, then `db_restore:rebuild from=<the renamed dump>`.
- Collaborators injected for specs (cap runner, file mover, `DbRestore::Commands`): specs never start `cap`, SSH or a
  MySQL client, and never touch the real `goggles_main/db/dump`.
- Docs: `docs/db_restore.md` (new "Terminal command" section next to the fallback), `docs/operator_guide.md` (the
  routine), `docs/db_sync.md` (one line), CLAUDE.md (one line under the guided restore), CHANGELOG + version 0.20.14.

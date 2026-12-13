# DB sync: fetch a production dump from the page — short design

Approved by Steve on 2026-12-13 (option (a)).

## Intent

When DB sync is amber the next step isn't obvious: the page offers Check now, Acknowledge and "Restore local DB", but
the restore wizard only lists dumps already on disk, so fetching a fresh one means leaving for the terminal. Steve
wants every action that keeps the local DB in sync on the DB sync page: a button that creates and downloads a fresh
production dump whatever the verdict, then a one-click way into the restore with it.

## Goals

- A **Fetch production dump** button in the DB sync page header, available whatever the verdict (green, amber, red).
- The fetch runs as a background job, reusing `DbRestore::DumpFetcher` (cap `db:dump` + `db:dump[get]` in
  goggles_main, the `production-NNNN-backup` name from the last applied Outbox script, the `development.sql.bz2`
  copy), so a page fetch and a terminal fetch name dumps the same way.
- A card on the page shows the fetch: running ("Fetching from production since 10:32…", refreshed on its own),
  done (dump name, size, time + **Restore from this dump**), failed (the failing command and the last lines of
  cap's output, plus a pointer to `bin/rails db_restore:rebuild`).
- **Restore from this dump** goes straight to the wizard's inspection of that dump (the wizard's own create:
  preconditions re-checked, confirmation still required).
- The top-bar pills and the page refresh when the fetch ends (the `db-sync-ping` broadcast).
- In amber because of remote writes, one hint under the reasons: "These writes were made on production after your
  last sync: fetch a fresh dump and restore it, or Acknowledge them if you don't need them locally."

## Non-goals

- No automatic restore after a fetch (b was rejected): fetching can be just for a fresh copy, even when green.
- No cancel button for a running fetch; no fetch from the dashboard or the wizard pages.
- No change to the wizard's checks or steps.

## Anti-goals (a failure even if it works)

- A fetch touching the local MySQL DB.
- A numbered dump overwritten.
- Two fetches at once (two clicks, or the page and the terminal command together) racing on
  `goggles_main/db/dump/production.sql.bz2`.
- A card stuck on "Fetching…" forever after a server restart or a job dropped by a DB restore.
- A job waiting forever on an SSH prompt.

## Constraints

- cap connects over SSH with Steve's key (`goggles_main/config/deploy/production.rb`): from a job inside the web
  server it works only if that key needs no prompt (ssh-agent loaded when the server was started). The job's
  commands get no terminal (stdin closed), so a prompt fails instead of hanging; the card shows cap's output.
- The job inherits `ApplicationJob` (skipped while `DbRestore::Lock` is held). Specs never run cap, never SSH, and
  never touch the real `goggles_main/db/dump`.

## Approaches

1. **Fetch, then "Restore from this dump"** (picked, a): two separate clicks; the fetch is useful on its own.
2. **Fetch and go straight into the inspection** (b): one click fewer, but every fetch becomes a restore.
3. **Fetch inside the request**: not viable, the fetch takes minutes.

## My calls (Steve can override)

- Queue `maintenance` (same single slot as the restore jobs): an inspection started right after a fetch waits for it.
- The fetch state lives in the ops snapshot `db_restore.fetch` (status, started/finished times, dump path and size,
  error, output tail); the page and the job read and write only that.
- (Steve, 2026-12-13) Each cap command of a page fetch is killed after 20 minutes; a running fetch with no activity
  for 30 minutes counts as lost: the card says so and the button works again. Activity = a cap output line or the
  start of the next command, so a long but healthy fetch (two commands, up to 40 minutes) is never taken as lost.
  The terminal fetch reports activity at each command start; its commands stay watched by the operator (Ctrl-C),
  without a timeout.
- One fetch at a time, page or terminal: `bin/rails db_restore:rebuild` records its fetch in the same state, so the
  card also shows a terminal fetch; each refuses to start while the other runs (`from=` still works). A Ctrl-C or a
  failure of the terminal fetch marks the state failed.
- cap's output shown on the card goes through `DbRestore.scrub` first.
- Events `db_restore.fetched` / `db_restore.fetch_failed` in the activity log.
- Shipped inside the still-uncommitted 0.20.14 (same CHANGELOG entry).

## Left to the builder

The card's exact layout and copy, how the command output is captured, the output-tail length.

# DB sync

Does the local development DB (a production copy) still mirror production? The **DB sync** check answers with a verdict (green / amber / red / unknown) and its reasons. Page: `/db_sync` (sidebar **Data quality > DB sync**); pill: **DB sync** in the top bar and in the dashboard System zone; inbox: a red verdict is a "blocked" item, an amber one a notice.

Everything shown comes from the stored checks (ops DB table `db_fingerprints`, `Ops::DbFingerprint`): the page, the pill and the inbox never call the API, so they render in an API-offline session too.

## What is compared

For the 21 whitelisted tables of the API endpoint `tools/db_fingerprint` (`Drift::Tables`: the meeting hierarchy, laps, swimmers, teams, badges, calendars, pools, cities, managed affiliations, standard timings, category types, users):

- **count** and **max id** on both sides (never timestamps for equality: the pushed scripts write `NOW()` on the server);
- the remote **max updated_at** of the import-owned tables, only against the time of the last script seen applied on the server;
- the schema versions (max of `schema_migrations`), the failed SQL batches on the server, and the local facts: Outbox scripts still to apply on the server, failed or deleted on the server, admin2's own remote-only writes (`Ops::RemoteWrite`, the `/remote_writes` log; the Outbox queue actions are not counted, and neither are the calls whose answer was copied to the local DB, see below).

A **full** check (count + max id + max updated_at) runs every 30 minutes (`DriftCheckJob`, recurring `drift_check`, queue `default`), after each push run and on **Check now**. A **light** check (max ids only, a primary-key lookup) is taken by the gates when the last check is older than 10 minutes. The server caches each answer for 60 s. Only the last 200 checks are kept.

## Verdicts

| Verdict | When |
|---|---|
| green | same count and max id everywhere; or the local DB is ahead while scripts are still to apply on the server ("local ahead by N scripts") |
| amber | same max id, different count; remote-only writes since the last green check (or acknowledgement); an import-owned table updated on the server after the last applied script; local ahead with nothing left to push; a remote max id above the local one on a table the commits never insert into (e.g. `users`); a script deleted on the server; a green check older than 2 hours |
| red | a remote max id above the local one on a table the Phase 6 commit inserts into (e.g. laps added by users: the next commit would collide); a script failed on the server (or one that was not a single transaction: it may be partially applied); failed SQL batches on the server; different schema versions |
| unknown | no comparison: API unreachable, no or expired background JWT (sign in again), an API without the `db_fingerprint` capability (older than goggles_api 0.10.82), ops DB not ready |

The remote UPDATEs are invisible to counts and max ids: that is why admin2's own remote writes turn the verdict amber until you **Acknowledge** them (here or on `/remote_writes`), and why a red verdict is solved by restoring a fresh production dump (phase 14), not by a quick fix.

**Writes copied to the local DB (0.41.0).** The GoggleCup calls (save, compute, recompute, clear ranking, publish, unpublish) answer with the cup row, its team affiliation and every badge of that affiliation, and admin2 writes those rows to the local DB (`SyncCupToLocal`; a publish also unpublishes the other cups of the same team and year, which the local copy repeats). When the copy is clean (`SyncCupToLocal#clean?`), the call is marked **copied locally** in the remote-write log (`Ops::RemoteWrite#mirrored!`, column `mirrored_at`) and is no remote-only write: the check does not count it (`Ops::RemoteWrite.remote_only_since`) and it does not turn the verdict amber. A clean copy means:

- the local cup, affiliation and badges equal the answer on every column but the timestamps, the lock version and the generated columns;
- no local row had to change id to match the server.

The call stays counted, as any other remote write, in these cases:

- **The copy failed.** The page shows the error. **Resync** on the cup page copies the row again, but does not mark the earlier call: **Acknowledge** it once the local row is right.
- **A local row changed id.** The same swimmer and affiliation (or team and season) existed locally under another id, as after a local commit not pushed yet. The row takes the server's id and the page shows a red warning with the ids: local rows of unpushed commits may still use the old id.
- **An id is used on both sides for different rows** (`SyncCupToLocal::IdCollision`): a local badge or affiliation holds the id of an answer row for another swimmer, team or season. Nothing is copied, so the local row is not overwritten. This also means a commit not pushed yet would fail on the server: fix the ids, or restore, before pushing.
- **A restore loads a dump older than the call.** The restored DB does not hold the copy: the restore marks those calls **local copy lost** (`Ops::RemoteWrite.void_mirrors_after!`, column `mirror_lost_at`) and they count from the time of the restore, whatever green check came in between. A local DB replaced from the terminal without `bin/rails db_restore:rebuild` skips this step, like the other post-restore steps.

The two id cases come from a cup save made while local commits were not pushed yet. Since 0.41.0 the save is refused in that state (`GoggleCups::SaveGuard`: any Outbox script that changed the local DB and is pending, held, pushing, in doubt, sent or failed; the cup page lists them and turns **Save** off), so they can only show up after a save made from elsewhere, or for scripts the Outbox does not know.

## Gates

`Drift::Gate.check(scope:, acknowledged: false, force: false, tables: nil)` returns `level` (`:ok`, `:warn`, `:block`), `allowed?`, `verdict` (the `Ops::DbFingerprint` used) and `reasons` (`{ code:, table:, local:, remote: }`, texts `db_sync.reasons.<code>`):

| Scope | Used by | red | amber / unknown |
|---|---|---|---|
| `:commit` | Phase 6 commit (phase 09, through `DataFix::Guards`) | block | warn |
| `:prepare` | phase 10 prepare job | block | warn |
| `:operation` | phase 11/13 maintenance apply (never a dry run) | block | warn |
| `:push` | Outbox push confirmation, `OutboxController#push`, `Outbox::Pusher` | warn | warn |
| `:board_write` | Season board **Link to meeting...** | warn | warn |
| `:rake` | `rake season_board:backfill simulate=0` (and 13's rake callers) | block, unless `force=1` | warn (printed) |

A warning needs the operator's tick (the push confirmation, the board link confirmation page); `allowed?` is `ok`, or `warn` with the tick, or `force` (rake only).

## The page

- the verdict with its reasons, the check time, trigger and mode, the environment and version reported by the API, the schema versions, the scripts not applied on the server yet;
- the per-table comparison (local / remote rows and max ids, max id difference, remote last update; red and amber rows highlighted);
- admin2's remote-only writes since the last green check;
- the last 20 checks (each opens as `?id=`).

**Check now** queues a full check; the page updates when it is stored.

When the verdict is amber because of remote writes or remote updates, a line under the reasons says what to do: fetch a fresh dump and restore it, or **Acknowledge** them if they are not needed locally.

**Fetch production dump** (0.20.14), whatever the verdict: `DbRestore::FetchJob` (`maintenance` queue) runs `bundle exec cap production db:dump` and `db:dump[get]` in goggles_main through `DbRestore::DumpFetcher` (the same names as `bin/rails db_restore:rebuild`: `production-<NNNN>-backup.sql.bz2`, NNNN = the last Outbox script applied on production, plus the `development.sql.bz2` copy). It never touches the local DB. The card at the top of the page (`DbRestore::FetchState`, ops snapshot `db_restore.fetch`) shows it running (the frame keeps polling), done (dump, size, time, and **Restore from this dump**: the wizard's inspection of that dump, its checks and confirmation still apply) or failed (the command, cap's last output lines, scrubbed, and the terminal command). Each cap command gets no terminal input (an SSH passphrase prompt fails instead of waiting: the web server must be able to use the SSH key on its own, e.g. started from a desktop terminal with the ssh-agent loaded) and is stopped after 20 minutes; a fetch with no sign of life (no output line, no next command) for 30 minutes counts as lost and the button works again. Each fetch has its own id: a job only acts on its own fetch, and a job run again after a server restart marks the fetch failed ("wait a few minutes, then fetch again": the first dump may still be running on the server) instead of starting cap twice. One fetch at a time, page or terminal: `db_restore:rebuild` records its fetch in the same place, and each refuses to start while the other runs. The end of a fetch pings the open pages (the card and the top-bar pills update); events `db_restore.fetched` / `db_restore.fetch_failed`.

**Restore local DB...** (0.10.91) opens the guided restore wizard: when the verdict stays red, replace the local DB with a production dump (see `docs/db_restore.md`); the restore ends with a check (trigger `post_restore`). From a terminal, `bin/rails db_restore:rebuild` (0.20.14) fetches a fresh production dump and restores it the same way, acknowledging the remote-only writes older than the dump.

The top-bar **DB sync** pill reloads as soon as a check is stored (`Drift::Notifier.ping` → `shell_controller.js`).

## After an API upgrade

The verdict stays **unknown** until the API answers its `status` with the `db_fingerprint` capability (goggles_api 0.10.82): the status refresh (every 5 minutes) stores it, then the next check compares.

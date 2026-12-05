---
name: testing-datafix-v2
description: How to log into goggles_admin2 without the API and stage spec fixture files to drive the DataFix v2 phased wizard (review_sessions → review_results) end-to-end in a browser.
---

# Testing the DataFix v2 wizard in goggles_admin2

## Admin login without goggles_api

Admin auth = Devise `GogglesDb::User` + `AdminGrant` row + a **valid** JWT stored on `users.jwt` (decoded with `Rails.application.credentials.api_static_key`). The API is only needed when the stored JWT is expired — mint a valid one locally instead:

```ruby
# RAILS_ENV=development bin/rails runner
u = GogglesDb::User.find_or_initialize_by(email: "devin.test@example.com")
u.assign_attributes(first_name: "Devin", last_name: "Test", name: "devin.test",
                    password: "Password123!", password_confirmation: "Password123!",
                    confirmed_at: (u.confirmed_at || Time.zone.now))
u.save!
u.update_columns(jwt: GogglesDb::JWTManager.encode({ user_id: u.id }, Rails.application.credentials.api_static_key))
GogglesDb::AdminGrant.find_or_create_by!(user: u, entity: nil)
```

Then log in via `/users/sign_in` in the browser.

**Caveat:** admin2 now supports an “API-offline” localhost sign-in in limited areas (Settings/Home) so the API URL can be fixed. Other API-backed pages may still fail or show unavailable state. For file-based DataFix testing, navigate directly to `/sources/results` or `/data_fix/*`.

## Current-flow note

This file preserves hard-won fixture and browser details, but routing/phase behavior evolves quickly. Treat `CLAUDE.md`, `AGENTS.md`, and current controllers as authoritative; verify any instruction that mentions compatibility flags or legacy redirects before relying on it.

## Staging meeting + phase files

- Source files live in `crawler/data/results.new/<season_id>/`; the **parent dir name must be a real season id** (`detect_season_from_pathname`).
- Phase files are siblings named `<source-base>-phaseN.json` (N=1..5).
- `spec/fixtures/import/sample-200RA-l4.json` (LT4 source) + `sample-200RA-l4-phase{1..4}.json` pair for season **242** ("Circuito italiano supermaster FIN 2024/2025" — exists in the test dump). The source's sha256 matches the phase `_meta.parent_checksum`, so phases aren't treated as stale.
- Rewrite `_meta.source_path` in each copied phase file to the absolute staged path (only needed if a `-phaseN.json` path is ever passed directly).
- Verify every `result['category']` in the LT4 source resolves to a `category_types` row for that season — otherwise `normalize_lt4_result_categories` runs `CategoryRecomputer` and deletes phase3/4/5 + all `data_import_*` rows for the file.
- To make the phase-5 step exercise `Phase5Populator.populate!` and `DataFix::ResultVerifier`, do **not** stage a `-phase5.json`: the first `review_results` visit auto-builds + auto-populates. Current Phase 5 no longer runs the old `ResultSolver` path. `&rescan=1` (or the step-tab refresh icon) rebuilds; `&populate_db=1` re-runs only the populator.

## Reaching the wizard in the UI

`/pull/result_files` is a legacy redirect to `/sources/results`. Use the Sources Results tab to locate files under `crawler/data/results.new/<dir>`. DataFix V2 is the only flow; current links still often carry optional compatibility params (`phase_v2`, `phase2_v2`…`phase5_v2`), but the routes themselves go directly to the per-phase V2 controllers.

## Useful verifications

- Phase-1 session edit: expand a session card → edit Description → "Save Session" (confirm dialog) → exercises `PhaseFileManager` read→mutate→write!.
- `review_results` needs populated `data_import_meeting_individual_results` rows (`phase_file_path = <source abs path>`) for issue detection; check `import_key`/`swimmer_id`/`team_id`/`badge_id`/`meeting_program_id` columns in SQL.
- A/B no-regression check for `Phase5Populator`: snapshot MIR/lap rows (`SELECT CONCAT(import_key,'|',...)`), then in a runner `load` the pre-change file (`git show HEAD~1:app/strategies/import/phase5_populator.rb > /tmp/old.rb`) to redefine methods in-process, delete rows, re-run `populate!`, diff.
- Test-dump meetings for season 242 are fake names, so `meeting_program_id`/`meeting_individual_result_id` stay NULL (all results = NEW) — expected, not a bug.

## Pitfalls when hand-writing URLs

- Current step links still tend to carry their own optional compatibility param (`phase2_v2`, `phase3_v2`, `phase4_v2`, `phase5_v2`); preserve query params when navigating manually. Bare review URLs now route to the V2 controllers rather than a legacy DataFix controller. Do not rely on legacy-flow notes from older branches unless investigating those branches specifically.
- `review_teams`/`review_swimmers` have a safety rebuild: they rebuild + redirect only when the phase file's `teams`/`swimmers` key is **missing** — an **empty array is valid** (meeting-only/structure-only LT4 sources walk the wizard fine; see `spec/requests/data_fix_controller_structure_commit_spec.rb` "end-to-end walk"). First visit to each step always rebuilds when the phase file is absent and redirects back once — that is normal, not a loop; a loop only happens if the rebuilt file still lacks the key.

## Driving `Committers::Main` end-to-end on the fixtures

`commit_all` inside `ActiveRecord::Base.transaction { …; raise ActiveRecord::Rollback }` gives clean A/B; snapshot/restore `information_schema` AUTO_INCREMENT before **each** run or the rolled-back AI drift makes `sql_log_content` differ.

Fixture gaps to sanitize in /tmp copies (all in unchanged code — payload ids point at rows that don't exist in the test DB):

- phase2 `team_affiliations[].team_id`: null the dangling ones (committer resolves by `team_key` then).
- phase3 `badges[]`: fill `number` (all blank); null `team_id`/`swimmer_id` where the payload id doesn't exist.
- phase4: needs `data.sessions[].events[]` with `key`; the event's **internal `session_order` must equal the parent session's** — the phase-5 program lookup is `@event_id_by_key["{session_order}-{key}"]` while MIR import_keys are `"{order}-{event}-…"`. Relay program keys carry the gender fused to the event code (`1-M4X50SL-100-119-X` → event key `M4X50SL`, event_type ids 32/33 in the dump).
- phase1 must be the **current** flat schema (`data.meeting_session[]` with nested `swimming_pool.city`); old-schema fixture phase1 (`data.meeting`/`meeting_sessions`) isn't readable by the committer — synthesize by cloning a known-good file.
- MIR preflight requires `swimmer_id`/`badge_id`/`team_id` on the staging row (badge must match swimmer+team, `team_affiliation` for (team,season) must exist). To get real MIR+lap commits, prefill inside the same transaction: create dangling `Team`s by explicit id, `find_or_create_by!` swimmers from the `G|LAST|First|YOB|Team` swimmer_key, create `TeamAffiliation` + `Badge` (needs `team_affiliation_id`, `category_type_id`, `entry_time_type_id`) and `row.update!(swimmer_id:, badge_id:)`. GenderType ids in the dump: M=1, F=2.
- Relay commit needs `team_affiliations` to exist for its teams @ season — synthesize them in the phase2 copy (`team_key`,`team_id`,`season_id`,`team_affiliation_id:null`) and the committer creates them.

## Browser quirks in Devin Chrome

- **Login CSRF race**: if `POST /users/sign_in` returns 401/"Not an Admin!" despite valid credentials, the session cookie from the GET response was not stored before submit. Fix: `ctrl+shift+r` on the sign-in page, then fill email+password and submit immediately.
- **Omnibox drops characters** when typing long URLs. Prefer `location.href = '...'` via `browser_console`, or click in-page step-tab links instead of typing URLs.
- **Click coordinates can land ~50px below** where screenshots suggest — zoom into a region to verify a control's real position before clicking.

## Team edit form fuzzy_matches gate — FIXED (PR21+)

Pre-PR21, `app/views/data_fix/_team_form_card.html.haml` wrapped the ENTIRE edit form in `- if fuzzy_matches.present?`, so matched teams rendered an EMPTY expandable panel. The gate is removed now: only the fuzzy-select row stays conditional and every card renders fields + save button. If you still see an empty panel, check which branch you're on. `_swimmer_form_card` never had this gate — only its fuzzy-select dropdown row is conditional.

## Commit: Step 5 button, server-side gates, background job

On `review_results` (Step 5), "Start SQL batch creation" renders with `disabled: @issue_count.to_i.positive?` (`@issue_count` = programs with issues). That count is checked only in the view. Next to it, the **Commit summary** link (`#btn-commit-summary-link`, `GET /data_fix/commit_summary?file_path=...`) shows what the commit will do, a fresh preflight and one Commit button (`#btn-commit-summary`) that posts to the same route.

`POST /data_fix/commit_phase6` (`DataFix::CommitsController#commit_phase6`) no longer commits inside the request. It runs its own checks, in this order, and refuses with a flash or by re-rendering the commit summary with a 422:

1. the purge acknowledgement (`purge_ack=1`), when purge mode is on and results are marked for deletion;
2. `DataFix::CommitRunner#precheck`: phase files 1-5 present (only phase 1 for a result-free source) and something staged in `data_import_*`;
3. the ops DB available (otherwise: run `bin/rails ops:prepare`);
4. `DataFix::Guards.check(:commit)`: the DB sync gate (a red verdict blocks; amber or unknown needs `drift_ack=1`) and the DB restore lock;
5. `Import::CommitPreflight`. Errors block: a program without its event, an unresolvable category or gender, a stale overwrite snapshot, a FIN event id linked to another meeting, a new team or swimmer whose exact name already exists (unless `create_anyway=1`), a stale badge team-change choice, staging rows from an older `Phase5Populator::BINDING_VERSION`.

Then it creates an `Ops::CommitReport` (`queued`), enqueues `DataFixCommitJob` (queue `pipeline`) and redirects to `/data_fix/commit_reports/:id`, which polls the status: `queued` → `running` → `committed` | `committed_archive_failed` | `failed` | `refused`. The job runs the guards and the preflight again before `DataFix::CommitRunner#call`. In development the job runs in the Solid Queue supervisor inside Puma; with `SOLID_QUEUE_IN_PUMA=false` start `bin/jobs`, or the report stays `queued`.

On a test-DB dump most fixture links won't resolve, so the Step 5 button is always disabled. To exercise the real route, enable it in the console (`btn.disabled = false`) and click, or go through the Commit summary page. Expect a refusal by the preflight, or a commit that fails partway (e.g. `TeamAffiliation ... team: deve esistere`) when a phase2 `fuzzy_matches` entry references a `team_id` absent from the test DB: the report page renders the error cleanly. Commit IS atomic: `commit_all` wraps all entity phases in one transaction and rolls back on any error — the INSERT/UPDATE statements visible in the generated `.sql` log are batch-file output, not persisted rows (regression-tested by a forced mid-commit raise spec).

## coded_name / teams_for_swimmer are format-gated AJAX endpoints

The thin cross-phase `DataFixController` AJAX actions are format-sensitive: `coded_name` needs `Accept: application/json` + `target` in `code|nick_name`; `teams_for_swimmer/:id` needs `Accept: text/vnd.turbo-stream.html`. Exercise them with `fetch(url, {headers: {Accept: ...}})` from `browser_console`. Verify current redirects/behavior in the working tree before assuming legacy compatibility details.

## Shell / DB access notes

- Every fresh `exec` shell needs `export PATH="$HOME/.ruby-3.4.13/bin:$PATH"` or `gem`, `foreman`, `bin/dev`, `bin/rails` fail with `gem: not found`.
- No local mysql client — use `docker exec goggles_mariadb mariadb -uroot goggles_development -e "..."` (dev DB name is `goggles_development`; test suite uses `goggles_test`).

## Phase timings

First `review_results` visit auto-runs the phase5 build synchronously inside the GET (~8 s for 298 results) then 302s back — expect a slow first load, with its progress in the strip under the top bar. `commit_phase6` answers at once with a redirect to the commit report page (`/data_fix/commit_reports/:id`); the commit itself runs in `DataFixCommitJob` (~1.2 s for ~300 results when measured in-request) and the page polls its status.

## Query-count evidence

Instrument `sql.active_record` inside the same runner (subscribe → regex counters → unsubscribe) around `commit_all`: memoized lap lookups show **one** `FROM laps WHERE meeting_individual_result_id = N ORDER` per MIR (298 for the 200RA fixture) vs ~2 per lap row unmemoized (1786). Pair-keyed `team_affiliations` SELECTs drop accordingly. Total SELECTs printed too for a gross comparison.

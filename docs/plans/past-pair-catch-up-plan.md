# Catch-up of a year pair's waiting sources — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One board button that brings the waiting sources of the selected year pair up to review (a pass of the planner's rules per press, one source staged at a time, never while the current season has sources in progress), and one "Needs you" item per pair on the dashboard.

**Architecture:** A new `SeasonBoard::CatchUp` service plans and queues, per season of the pair other than the board's FIN season: PDF reads (`PdfExtractJob`, then a prepare of the LT4), prepares up to step 4 (`DataFixPrepareJob`, stopping after Phase 1 for a meeting with results), and the Phase 5 of the next source to commit. The per-source rules of `PipelinePlanner` move to `SeasonBoard::PrepareRules`, shared by both. A small controller and job run it on the operator's click; `SeasonRows` shows the new stages; `Inbox::Sources::PairCatchUp` summarises per pair.

**Tech Stack:** Rails 8.1, Ruby 3.4 (rubocop target 3.1.4), Solid Queue, ViewComponent, HAML, RSpec.

**Spec:** `docs/plans/past-pair-catch-up-design.md` (approved 2026-12-22; builder check settled; the operator's staging gate added the same day).

## Global Constraints

- Every Ruby file starts with `# frozen_string_literal: true`; line length 165; `Metrics/ClassLength` 120; no anonymous `*` / `**` / `&` forwarding as call arguments (rubocop target 3.1.4).
- New copy in both `config/locales/*.en.yml` and `*.it.yml` (i18n parity spec).
- Nothing new commits or pushes: `spec/automation_boundary_spec.rb` scans the new files (Task 7 adds `app/controllers/season_board/**/*.rb` to its globs).
- Nothing new runs without the operator's click on a past season: no recurring entry, no chain after a commit. The prepare that follows a PDF read by the pass is part of the click.
- Job priorities (Solid Queue, lower runs first): commit 0, planner prepares and operator extractions 10, automatic PDF reads 20, **catch-up 30** (`SeasonBoard::Scheduler::CATCH_UP_PRIORITY = 30`).
- Specs: tmp `data_dir` only (never the real `crawler/data`), no network, swimmer names from FFaker NameIT. Targeted runs: `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3 bundle exec rspec <paths>`. Board, inbox and component specs belong to no focus group: run them by path.
- One version: **0.20.53** (`lib/version.rb` PATCH '53', CHANGELOG entry), commits straight to main, never staging `crawler/crawler-status.json`, trailer lines as in the session's commits.

## Review Focus

1. A source of a past pair prepared by hand up to Phase 5 (it holds staging rows): the pass stages no other source of the pair and names that one as the holder. (Task 4 test.)
2. The board's FIN season with a source in progress (results ready, in review, needs review, ready to commit): the pass queues steps 1-4 but no Phase 5, and the button says the staging waits. (Tasks 4 and 5 tests.)
3. A PDF whose date matches two meetings of the season: placed by a shared name word, else left alone; never read for a meeting with results or a cancelled one. (Task 4 test.)
4. A second press while the first pass's jobs are queued: busy sources are skipped and nothing is queued twice. (Task 4 test.)
5. A waiting file whose meeting already has results (a leftover of a committed meeting): stopped after Phase 1, *already in the DB*, out of the counts, never staged, not prepared again until its file changes. (Tasks 1, 4 and 6 tests.)

---

### Task 1: Prepare job — stop after Phase 1 for an imported meeting; priority

**Files:**
- Create: `app/services/data_fix/meeting_results.rb`
- Modify: `app/jobs/data_fix_prepare_job.rb`, `app/services/season_board/scheduler.rb`
- Test: `spec/services/data_fix/meeting_results_spec.rb`, `spec/jobs/data_fix_prepare_job_spec.rb`, `spec/services/season_board/scheduler_spec.rb`

**Interfaces:**
- Produces: `DataFix::MeetingResults.any?(meeting_id) -> Boolean` (an individual or relay result of the meeting, through its sessions; false for nil); `DataFixPrepareJob#perform(..., stop_if_imported: false)`; the run of a stopped prepare ends `status: 'refused'` with reason `'already_imported'`; `SeasonBoard::Scheduler.prepare!(..., stop_if_imported: false, priority: nil)`; `SeasonBoard::Scheduler::CATCH_UP_PRIORITY = 30`.

- [ ] **Step 1: Write the failing tests**
  - `meeting_results_spec`: `'is true for a meeting with an individual result'`, `'is true for a meeting with only a relay result'`, `'is false for a meeting without results'`, `'is false for nil'` (factories of goggles_db).
  - `data_fix_prepare_job_spec`: `'stops after Phase 1 as already imported when the meeting of Phase 1 has results (stop_if_imported)'` → the run is `refused`, its error starts with `already_imported`, the Phase 2 file does not exist; `'builds on when the meeting of Phase 1 has no results'`; `'ignores the meeting results without stop_if_imported'` (follow the file's existing source fixtures; stub `DataFix::MeetingResults.any?`).
  - `scheduler_spec`: `'passes stop_if_imported and the priority to the prepare job'` → `have_enqueued_job(DataFixPrepareJob).with(hash_including(stop_if_imported: true)).at_priority(30)`; `'enqueues the same job arguments as before without them'` (no `stop_if_imported` key).
- [ ] **Step 2: Run them, expect FAIL** (`uninitialized constant DataFix::MeetingResults`, unknown keyword `stop_if_imported`).
- [ ] **Step 3: Implement.** The job's `boundary(phase)` answers `:already_imported` before phase 2 when `@stop_if_imported` and `DataFix::MeetingResults.any?(SeasonBoard::PhaseOneMeeting.id_in(@pipeline.phase_path(1)))`; `run_mode!` raises `Stop.new('refused', 'already_imported')` for it, as it does for `:yielded`. The Scheduler adds `stop_if_imported: true` to the job arguments only when true, and enqueues through `DataFixPrepareJob.set(priority:)` only when a priority is given.
- [ ] **Step 4: Run the three spec files, expect PASS.**
- [ ] **Step 5: Commit** ("Prepare job: stop after Phase 1 for a meeting with results").

### Task 2: PDF extraction followed by its prepare

**Files:**
- Modify: `app/jobs/pdf_extract_job.rb`
- Test: `spec/jobs/pdf_extract_job_spec.rb`

**Interfaces:**
- Consumes: `Scheduler.prepare!(stop_if_imported:, priority:)`, `CATCH_UP_PRIORITY` (Task 1).
- Produces: `PdfExtractJob#perform(..., prepare_up_to: nil)`: after a successful extraction with an LT4 path, `Scheduler.prepare!(season_id:, source_path: <lt4 path>, origin: :operator, up_to: prepare_up_to, stop_if_imported: true, priority: CATCH_UP_PRIORITY)` (season: the given one, else the PDF's folder).

- [ ] **Step 1: Write the failing tests:** `'queues the prepare of the LT4 it wrote when prepare_up_to is given'` (`Scheduler.prepare!` received with `up_to: 4, stop_if_imported: true, priority: 30` and the LT4 path); `'queues no prepare when the extraction fails'`; `'queues no prepare without prepare_up_to'`.
- [ ] **Step 2: Run, expect FAIL** (unknown keyword).
- [ ] **Step 3: Implement** the keyword and the call after `result.ok?`; a failing enqueue is logged, never fails the extraction.
- [ ] **Step 4: Run `spec/jobs/pdf_extract_job_spec.rb`, expect PASS.**
- [ ] **Step 5: Commit.**

### Task 3: The planner's per-source rules, shared

**Files:**
- Create: `app/services/season_board/prepare_rules.rb`
- Modify: `app/services/season_board/pipeline_planner.rb`
- Test: `spec/services/season_board/prepare_rules_spec.rb`; `spec/services/season_board/pipeline_planner_spec.rb` unchanged and green.

**Interfaces:**
- Produces: `SeasonBoard::PrepareRules` (module, `module_function`): `Request = Data.define(:mode, :up_to, :phases)` (`PipelinePlanner::Request` stays as an alias); `review_request(facts) -> Request|nil`; `collision_cleared?(facts) -> Boolean`; `recently_run?(facts, now: Time.current) -> Boolean`; `no_op_rebuild?(request, facts) -> Boolean`; `edited?(entry, facts) -> Boolean` (entry: `DiskIndex::Entry`; unreadable = true). Bodies moved from `PipelinePlanner`, unchanged; `REQUEUE_AFTER` / `REFUSED_REQUEUE_AFTER` move with them (the planner keeps its constants as aliases).

- [ ] **Step 1: Write the failing tests** on `PipelineIndex::Facts` built in the spec: `review_request` → `refresh_new_entities` when `db_behind`, `rebuild_stale` when a phase is stale or the verdicts are not fresh, `rebuild_stale` with `phases: [5]` when the collision's other source was committed after the Phase 5 verdict, nil otherwise; `recently_run?` inside and outside both windows; `edited?` true for an edited phase file, true when the check raises.
- [ ] **Step 2: Run, expect FAIL** (`uninitialized constant SeasonBoard::PrepareRules`).
- [ ] **Step 3: Move the methods**; the planner calls `PrepareRules.<method>` (its `edited?(row, pipeline)` passes `row.disk_entry`).
- [ ] **Step 4: Run `prepare_rules_spec` and `pipeline_planner_spec`, expect PASS** (the planner spec unchanged).
- [ ] **Step 5: Commit.**

### Task 4: `SeasonBoard::CatchUp`

**Files:**
- Create: `app/services/season_board/catch_up.rb`, `app/services/season_board/catch_up/pdf_placement.rb`
- Test: `spec/services/season_board/catch_up_spec.rb`, `spec/services/season_board/catch_up/pdf_placement_spec.rb`

**Interfaces:**
- Consumes: `PrepareRules` (Task 3), `Scheduler.prepare!` / `CATCH_UP_PRIORITY` (Task 1), `PdfExtractJob(prepare_up_to:)` (Task 2), `DiskIndex`, `DbIndex`, `PipelineIndex`, `Snapshot.fetch`.
- Produces:
  - `CatchUp.new(seasons:, board_season: Builder.latest_season, data_dir: DiskIndex.default_data_dir, indexes: {})` (`indexes`: `{ season_id => { disk:, db:, pipeline: } }`, built when missing; `seasons`: the pair's seasons, the board season left out by the service itself).
  - `#plan -> CatchUp::Plan` (never enqueues) and `#call -> CatchUp::Plan` (enqueues what the plan holds; idempotent with busy sources).
  - `Plan = Data.define(:pdfs, :prepares, :next_up, :holder, :staging_wait, :counts, :skipped)`; `Item = Data.define(:season_id, :path, :base, :date, :name)`; `next_up`: `Next = Data.define(:item, :request)` or nil; `holder`: the Item holding Phase 5, or nil; `staging_wait`: number of board rows in progress (0 = no wait); `counts`: `{ to_prepare:, pdfs:, ready_to_commit:, needs_review:, awaiting_turn:, collisions:, already_imported: }`; `skipped`: `{ base => Symbol }`; `Plan#queued?` = pdfs, prepares or next_up present.
  - `CatchUp::BOARD_PENDING_STATES = %i[results_ready in_review needs_review ready_to_commit]`.
  - `CatchUp::PdfPlacement.new(db_index:).meeting_for(pdf_path) -> { meeting_id:, results:, cancelled: }|nil`: the season's calendar rows and meetings dated as the PDF's name (`YYYY-MM-DD` prefix); one candidate → it; several → the one sharing a word of `ExternalWatch::Names.tokens` with the PDF's name; none or still several → nil.
- Rules (design, "The button"): sources holding results only (`DiskIndex::Source#results?`), in meeting date order (base prefix; undated last); skip held, busy (`preparing?`, `prepare_queued?`, `leased?`), edited, recently run, and *already imported* unchanged sources; never-prepared or failed-but-changed → prepare `up_to: 4, stop_if_imported: true`; a PDF of `pdfs/<season>` without an LT4 yet, whose base has no source holding results, placed on a meeting without results and not cancelled → read (`PdfResults::ScanState.queue!` + `PdfExtractJob.set(priority: 30).perform_later(pdf_path:, origin: 'operator', season_id:, prepare_up_to: 4)`); the holder = a source of the pair with Phase 5 built, not committed; with no holder and `staging_wait.zero?`, `next_up` = the oldest source ready up to step 4 (Facts: needs review at step 5, highest phase 4), its request `PrepareRules.review_request(facts) || Request(mode: 'prepare', up_to: 5)`; with a holder, `next_up` = the holder only when `review_request` asks something.

- [ ] **Step 1: Write the failing `pdf_placement_spec`:** `'places a PDF on the only meeting of its date'`, `'places it by a shared name word among meetings of the same date'`, `'leaves a PDF it cannot place (no meeting that day, or no shared word)'`.
- [ ] **Step 2: Write the failing `catch_up_spec`** (tmp `data_dir` with `results.new/<season>` crawl JSON files and `pdfs/<season>` PDFs; `PipelineIndex` facts and `DbIndex` stubbed through `indexes:`; `Snapshot.fetch` stubbed for the board season):
  - `'plans a prepare up to step 4 for each waiting source holding results, oldest first'`;
  - `'never plans a waiting file without results'`;
  - `'plans the PDF of a meeting without results whose crawl holds none'` and `'leaves a PDF whose crawl holds results'`, `'leaves a PDF of a meeting with results or cancelled'`;
  - `'stages only the oldest source ready up to step 4'`;
  - `'stages nothing while another source of the pair holds Phase 5, and names it as the holder'` (Review Focus 1);
  - `'stages nothing while the board season has a row in progress, and counts them'` (Review Focus 2; prepares still planned);
  - `'asks the holder for refresh_new_entities when the DB moved since its build'`;
  - `'skips held, busy, edited and already-imported sources'` (Review Focus 5);
  - `'#call queues the reads and the prepares at the catch-up priority, and nothing twice on a second press'` (Review Focus 4: the second `#call` with the first's runs pending queues nothing);
  - `'never names the commit or the push'` is covered by the boundary spec (Task 7).
- [ ] **Step 3: Run, expect FAIL** (`uninitialized constant SeasonBoard::CatchUp`).
- [ ] **Step 4: Implement** `CatchUp` and `PdfPlacement` (split private helpers to stay under 120 lines per class).
- [ ] **Step 5: Run both specs, expect PASS; rubocop on the new files.**
- [ ] **Step 6: Commit.**

### Task 5: The button — job, controller, header

**Files:**
- Create: `app/jobs/season_board_catch_up_job.rb`, `app/controllers/season_board/catch_ups_controller.rb`, `app/components/season_board/catch_up_button_component.rb` + `.html.haml`
- Modify: `config/routes.rb`, `app/views/season_board/index.html.haml`, `app/views/season_board/_prepare_all_button.html.haml` (renders the component inside the kept wrapper `#season-board-prepare-all`, the target of `automation/switch.turbo_stream.haml`), `app/controllers/season_board_controller.rb` (`prepare_all` removed with its route; `build_pair` keeps the per-season indexes and builds `@catch_up_plan`), locales
- Test: `spec/requests/season_board/catch_ups_spec.rb`, `spec/components/season_board/catch_up_button_component_spec.rb`, `spec/jobs/season_board_catch_up_job_spec.rb`; the `prepare_all` examples of `spec/requests/season_board_controller_spec.rb` move to the new request spec.

**Interfaces:**
- Consumes: `CatchUp` (Task 4).
- Produces: `POST /season_board/catch_up` (`season_board_catch_up_path`, param `year`); `SeasonBoardCatchUpJob#perform(year:)` (queue `default`): `CatchUp.new(seasons: YearPairs.seasons(year)).call`, then the ops snapshot `season_board.catch_up:<year>` `{ 'queued_at', 'finished_at', 'counts' }` (written `queued_at` by the controller); `CatchUpButtonComponent.new(year:, current_pair:, plan:, pass_queued:, auto_prepare:, ops_available:)` with `#enabled?` and `#disabled_reason -> Symbol|nil` (`:nothing_to_do`, `:pass_queued`, `:ops_unavailable`, `:staging_waits`).
- Behaviour: one press queues, for the current pair, `PipelinePlannerJob.perform_later(trigger: 'board')` while `auto_prepare` is on (today's rule) and the catch-up job when the plan of the pair's other seasons `queued?`; for a past pair, the catch-up job only. Redirect to `season_board_path(year:)`. A pass is *queued* while its snapshot has `queued_at` and no later `finished_at`, for at most 30 minutes.
- Label: `Prepare all` plus, when the plan has work, `N to prepare · M PDFs to read`; under the season list one line: `X ready to commit · Y need review · Z wait for an earlier commit · next to commit: <date>, <name>`, and `staging waits: N sources of the current season in progress` when `staging_wait.positive?`.

- [ ] **Step 1: Write the failing tests:** request: `'queues the catch-up pass of a past pair and returns to that pair'`, `'on the current pair queues the planner pass too while auto_prepare is on'`, `'queues no planner pass on the current pair with auto_prepare off'`, `'refuses without the ops DB'`; component: enabled with its counts; each disabled reason (Review Focus 2: `:staging_waits` when the only work left is the staging); job: `'runs the pass of the pair and stores its outcome'`.
- [ ] **Step 2: Run, expect FAIL** (no route).
- [ ] **Step 3: Implement**; the header shows the button on every pair (not only with `@board`); the turbo stream of the automation switch renders the component for the current pair.
- [ ] **Step 4: Run the three new specs, `spec/requests/season_board_controller_spec.rb` and `spec/requests/automation*_spec.rb`, expect PASS.**
- [ ] **Step 5: Commit.**

### Task 6: The rows of a past pair

**Files:**
- Modify: `app/services/season_board/pipeline_index.rb` (Facts), `app/services/season_board/season_rows.rb`, `app/components/season_board/season_row_component.rb` + `.html.haml`, locales
- Test: `spec/services/season_board/pipeline_index_spec.rb`, `spec/services/season_board/season_rows_spec.rb`, `spec/components/season_board/season_row_component_spec.rb`

**Interfaces:**
- Produces: `Facts#awaiting_turn?` (needs review at step 5 with the highest phase below 5), `Facts#collision_wait?` (Phase 5 issue naming other sources: `collision_bases.any?`), `Facts#already_imported?` (last prepare run `refused`, error starting with `already_imported`, source unchanged since); `SeasonRows` details `:already_imported`, `:collision_wait`, `:awaiting_turn` (checked in this order before the existing ones); the row component's **Commit** link for `:ready_to_commit` (`data_fix_commit_summary_path(file_path: row.source_path)`).

- [ ] **Step 1: Write the failing tests:** one Facts example per predicate; `season_rows_spec` `'shows each catch-up stage of a waiting source'` (three sources, three details); component `'links a source ready to commit to its commit summary'`, and `'offers no Prepare on a source already in the DB'`.
- [ ] **Step 2: Run, expect FAIL.**
- [ ] **Step 3: Implement** with the texts in both locales (`season_board.season_rows.details.*`).
- [ ] **Step 4: Run the three spec files, expect PASS.**
- [ ] **Step 5: Commit.**

### Task 7: The dashboard item

**Files:**
- Create: `app/services/inbox/sources/pair_catch_up.rb`
- Modify: `config/initializers/inbox.rb` (registered after `DataFixSessions`), `app/services/inbox/sources/data_fix_sessions.rb`, `spec/automation_boundary_spec.rb` (glob `app/controllers/season_board/**/*.rb`), locales
- Test: `spec/services/inbox/sources/pair_catch_up_spec.rb`, `spec/services/inbox/sources/data_fix_sessions_spec.rb`

**Interfaces:**
- Produces: `Inbox::Sources::PairCatchUp#items(context)`: one item per pair holding waiting sources (results, not committed) in `results.new/<season>` of seasons other than `context.season`; key `pair_catch_up:<year>`, band `:review`, kind `:pair_catch_up`, title `"<pair label>: sources waiting"`, detail `"N waiting · X ready to commit · Y need review"`, action **Open on the board** → `season_board_path(year:)`, count N. Reads the disk (`DiskIndex`), the ops DB (`PipelineIndex`) and the seasons table only (no meeting or result query). `PairCatchUp.covers?(source_path, season_id, context) -> Boolean`.
- `DataFixSessions` leaves out the idle "Resume step N" item of a source `PairCatchUp.covers?`.

- [ ] **Step 1: Write the failing tests:** `'lists one item per pair with waiting sources outside the board season, linking to the board pair'`; `'lists nothing for the sources of the board season'`; `'lists nothing without waiting sources'`; `data_fix_sessions_spec` `'leaves out an idle session a pair item counts'`.
- [ ] **Step 2: Run, expect FAIL.**
- [ ] **Step 3: Implement**, register, add the boundary glob.
- [ ] **Step 4: Run the two inbox specs and `--tag guards`, expect PASS** (`OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3 bundle exec rspec --tag guards`).
- [ ] **Step 5: Commit.**

### Task 8: Docs and release

**Files:**
- Modify: `docs/season_board.md` (section "Catch-up of a year pair": the button, the rules, the staging gate, the commit order, the dashboard item), `docs/operator_guide.md` (the 2023-24 routine: select the pair, press, review and commit the oldest first, press again; "one re-import at a time" kept for meetings with results), `docs/plans/results-sources-backlog.md` (row C1 done in 0.20.53; operator queue item O8: import the waiting sources of 2023-24, 2022-23, 2024-25, 2021-22, with the counts of the design), `CHANGELOG.md` (0.20.53), `lib/version.rb` (PATCH '53', BUILD of the day)

- [ ] **Step 1: Write the docs, CHANGELOG and version.**
- [ ] **Step 2: Rubocop on every changed Ruby file; expect no offense.**
- [ ] **Step 3: Run the groups and paths:** `--tag data_import --tag guards`, then `spec/services/season_board spec/components/season_board spec/requests/season_board* spec/requests/season_board spec/services/inbox spec/jobs`; expect 0 failures.
- [ ] **Step 4: Commit** ("Season board: catch-up of a year pair's waiting sources (0.20.53)").

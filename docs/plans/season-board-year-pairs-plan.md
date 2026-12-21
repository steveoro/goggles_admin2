# Season board by year pair — implementation plan (0.20.48)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Season board shows any year pair (the seasons of one championship year), the board's FIN season exactly as today plus one row per calendar row, meeting or waiting source of every other season of the pair, each with a federation badge and a status.

**Architecture:** The FIN board (`SeasonBoard::Builder`, `Snapshot`, the automation) is not touched. Other seasons get their own read model (`SeasonBoard::SeasonRows` → `SeasonRow`), built live from the existing per-season indexes (`DbIndex`, `DiskIndex`, `PipelineIndex`) and the Phase 1 meeting id. `SeasonBoard::PairView` merges both kinds of rows in date order, counts and filters them by status; the page picks the pair through `SeasonBoard::PairChoice` (ops setting). Rows of other seasons act only through the existing Sources prepare endpoint (no new job enqueue anywhere).

**Tech Stack:** Rails 8.1, ViewComponent + HAML, Bootstrap 5.3 utilities, RSpec + FactoryBot (goggles_db factories), ops SQLite DB (`Ops::Setting`).

**Spec:** `docs/plans/season-board-year-pairs-design.md` (approved 2026-12-21).

## Global Constraints

- The pair = `GogglesDb::Season.for_championship_year(year)` / `Season::CHAMPIONSHIP_YEAR_SQL`, as it is (operator, 2026-12-21).
- Current pair = the championship year of `SeasonBoard::Builder.latest_season`; the board opens on it without a stored choice or without the ops DB.
- Rows of the board's FIN season: unchanged (rows, states, flags, actions, automation, POST actions, stored summary).
- No automation on any other season; no new `perform_later` / `set` of any job outside the files `spec/automation_boundary_spec.rb` allows; nothing new in `app/services/season_board/scheduler.rb`.
- Statuses, display order: `pending missing upcoming in cancelled`. Board state → status: `cancelled` → cancelled; `committed_with_results` → in; `sql_pending prepare_failed needs_review ready_to_commit in_review results_ready structure_ready manifest_pending` → pending; any other state → upcoming when the row's first date is after today, else missing.
- A source joins a row only through a stored link: its FIN id = the calendar's FIN id, else the meeting id of its Phase 1 (`data.id`, else `data.meeting_id`, of `<base>-phase1.json`); otherwise it is a row of its own.
- Badges: FIN, FINA, LEN, CSI, UISP (the season type code without its `MAS` prefix), Bootstrap `*-subtle` utility classes only (both themes, no SCSS build).
- Every new string in `config/locales/season_board.en.yml` and `.it.yml`; no new page, no navigation change.
- Ruby files start with `# frozen_string_literal: true`; rubocop clean (line length 165, `Metrics/ClassLength` 120); specs never touch the real `crawler/data` (pass `data_dir:` / `data_root:`).
- Version 0.20.48 (`lib/version.rb` PATCH '48'), one CHANGELOG entry; commits on main, one per task.
- Seasons created in specs use championship years 2031-2035 (the test DB holds the real seasons): assert inclusion, never equality, on lists of all years.

## Plan rulings

- The design's per-row "extract a result PDF" becomes the season's PDFs link in the header (`sources_pdfs_path(season_id:)`): a result PDF joins a row only by FIN id (`PdfReadings`), which past calendars and FINA / LEN seasons do not have, and a row-level extract would need a new job enqueue that `spec/automation_boundary_spec.rb` forbids outside Sources and the scheduler. Cost if wrong: one more click (Sources PDFs page) to extract a PDF of another season.
- Other seasons' summaries are never stored (`Snapshot` stays the FIN board's): `Sources::ResultsController#off_board?` keeps reading the board season only.

## Review Focus

1. The current pair renders exactly today's board: same rows in the same order, same chips, same actions; the other seasons' rows only slot in by date (Task 5, request spec "opens on the current pair...").
2. A season with nothing (no calendar, no meeting, no source: CSI 201, UISP 245) gives no row and no error; a FINA / LEN season with nothing gives one season row (Task 3).
3. Without the ops DB the board opens on the current pair and still lists the pairs (Task 1, PairChoice spec).
4. A `year` param that is garbage or names a year with no season falls back to the stored or current pair, never a 500 (Tasks 1 and 5).
5. A waiting source whose `phase1.json` is missing or not valid JSON is its own row, never an error (Task 3, PhaseOneMeeting spec).

---

### Task 1: Year pairs and the remembered choice

**Files:**
- Create: `app/services/season_board/year_pairs.rb`, `app/services/season_board/pair_choice.rb`
- Test: `spec/services/season_board/year_pairs_spec.rb`, `spec/services/season_board/pair_choice_spec.rb`

**Interfaces:**
- Produces: module `SeasonBoard::YearPairs` (module_function): `year_of(season) -> Integer` (the SQL formula on that season's row), `current_year -> Integer|nil` (`year_of(Builder.latest_season)`), `years -> Array<Integer>` (every championship year holding a season, descending), `seasons(year) -> Array<GogglesDb::Season>` (by `begin_date`, then id), `label(year) -> String` ("2026/2027"), `championship?(season) -> Boolean` (type code `MASFINA` or `MASLEN`), `federation(code) -> String` ("MASFINA" → "FINA", a code without the prefix as it is).
- Produces: class `SeasonBoard::PairChoice`, `SETTING_KEY = 'season_board.year'`, `self.call(param) -> Integer|nil`: a param naming a year of `YearPairs.years` is stored (`Ops.safely { Ops::Setting.store!(SETTING_KEY, year) if Ops.available? }`) and returned; else the stored year when still in `years`; else `YearPairs.current_year`. Copy `Sources::SeasonSelection`.

- [ ] **Step 1: Write the failing specs**
  - `year_pairs_spec`: 'counts a June-August start in the year it ends, a January-May start in the year before' (seasons 2031-06-26..2031-07-05 → 2031, 2031-10-01..2032-09-30 → 2031, 2032-02-23..2032-03-03 → 2031); 'lists the seasons of a pair by start date, whatever their federation' (`seasons(2031)` eq the three, June first); 'lists the year among every pair, newest first' (`years` includes 2031, sorted desc); `label(2026) == '2026/2027'`; `federation('MASFINA') == 'FINA'`, `federation('MASLEN') == 'LEN'`, `federation('MASFIN') == 'FIN'`, `federation('XYZ') == 'XYZ'`.
  - `pair_choice_spec`: 'stores and returns a year holding a season'; 'ignores a year with no season or a word, and returns the stored year' (params '1890', 'abc'); 'opens on the current pair without the ops DB' (`allow(Ops).to receive(:available?).and_return(false)` → `YearPairs.current_year`).
- [ ] **Step 2: Run** `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3 bundle exec rspec spec/services/season_board/year_pairs_spec.rb spec/services/season_board/pair_choice_spec.rb` — Expected: FAIL, uninitialized constant.
- [ ] **Step 3: Implement** both files (the SQL formula through `GogglesDb::Season.unscoped.where(id:).pick(GogglesDb::Season::CHAMPIONSHIP_YEAR_SQL)`; `years` through `unscoped.distinct.pluck(...)`).
- [ ] **Step 4: Run** the same command — Expected: PASS; rubocop clean on the four files.
- [ ] **Step 5: Commit** "Season board: year pairs and the remembered pair (0.20.48, task 1)".

### Task 2: Status vocabulary and federation badge

**Files:**
- Create: `app/services/season_board/pair_status.rb`, `app/components/season_board/federation_badge_component.rb` (+ `.html.haml`)
- Modify: `config/locales/season_board.en.yml`, `config/locales/season_board.it.yml` (keys `season_board.statuses.<status>`, `season_board.status_tooltips.<status>`)
- Test: `spec/services/season_board/pair_status_spec.rb`, `spec/components/season_board/federation_badge_component_spec.rb`

**Interfaces:**
- Produces: `SeasonBoard::PairStatus::STATUSES = %i[pending missing upcoming in cancelled]`, `PENDING_STATES` (the eight states of the Global Constraints), `PairStatus.for_board_row(row, today: Date.current) -> Symbol` (row: `Row` or `Snapshot::Row`, reads `state` and `first_date`).
- Produces: `SeasonBoard::FederationBadgeComponent.new(season_type_code:)`: a `span.badge` with `YearPairs.federation(code)`, `data-federation` = that label, classes FIN `bg-primary-subtle text-primary-emphasis border border-primary-subtle`, FINA `info`, LEN `success`, CSI `warning`, UISP `secondary` (same pattern), anything else `bg-body-tertiary text-body-emphasis border`.

- [ ] **Step 1: Write the failing specs**: one example per mapping line of the Global Constraints, including 'a row in no pending state is upcoming when it starts after today, missing otherwise'; badge: 'labels FINA with its own colour', 'falls back to the season type code for another type'.
- [ ] **Step 2: Run** both specs — Expected: FAIL, uninitialized constant.
- [ ] **Step 3: Implement**; locale texts (en / it): pending "pending" / "in corso", missing "missing" / "mancante", upcoming "upcoming" / "in arrivo", in "in" / "acquisito", cancelled "cancelled" / "annullato", each with a one-line tooltip.
- [ ] **Step 4: Run** both specs plus `bundle exec rspec --tag guards` — Expected: PASS (i18n parity included).
- [ ] **Step 5: Commit** "Season board: pair statuses and federation badge (0.20.48, task 2)".

### Task 3: Rows of the other seasons

**Files:**
- Create: `app/services/season_board/season_row.rb`, `app/services/season_board/season_rows.rb`, `app/services/season_board/phase_one_meeting.rb`
- Modify: `app/services/season_board/db_index.rb` (`#meetings_without_calendar`)
- Test: `spec/services/season_board/season_rows_spec.rb`, `spec/services/season_board/phase_one_meeting_spec.rb`, `spec/services/season_board/db_index_spec.rb`

**Interfaces:**
- Consumes: `YearPairs.championship?`, `PairStatus::STATUSES`.
- Produces: `DbIndex#meetings_without_calendar -> Array<DbIndex::MeetingInfo>` (meetings of the season no calendar row links, cancelled included, with their MIR / MRR counts from the existing counts query).
- Produces: `SeasonBoard::PhaseOneMeeting.id_for(source_path) -> Integer|nil` (reads `<dir>/<basename without .json>-phase1.json`; `data.id`, else `data.meeting_id`; a positive Integer, else nil; nil for a missing or unparsable file).
- Produces: `SeasonBoard::SeasonRow = Data.define(:season_id, :season_type_code, :kind, :key, :date, :name, :place, :calendar_id, :meeting_id, :mir_count, :mrr_count, :status, :detail, :source_path, :review_phase)`; `kind` in `:calendar :meeting :season :source`; `key` "<season_id>-c<calendar id>", "-m<meeting id>", "-s", "-src-<base>"; `detail` nil, `:waiting`, `:prepare_failed`, `:needs_review` or `:ready_to_commit`.
- Produces: `SeasonBoard::SeasonRows.new(season:, today: Date.current, data_dir: DiskIndex.default_data_dir, db_index: nil, disk_index: nil, pipeline_index: nil)`, `#call -> Array<SeasonRow>`: dated rows by date then key, the `:source` rows (date nil) last.

Rules (from the design): one row per calendar (`Builder.calendar_date` for its date) and per meeting without a calendar (its `header_date`); a championship season with neither gets one `:season` row (`begin_date`, the season description); a pending disk entry (`DiskIndex#entries` values that are `pending?`, plus `#unmatched`) joins the calendar row of its FIN id, else the row of the meeting id `PhaseOneMeeting.id_for` reads from its active source (`PipelineIndex.active_source(entry)`, its LT4 path), else becomes a `:source` row (name = its base). Status: cancelled (calendar or meeting cancelled) > pending (a joined pending entry; `detail` from its `PipelineIndex` facts: `prepare_failed?`, `needs_review?`, `ready_to_commit?`, else `:waiting`) > in (`MeetingInfo#results?`) > upcoming (date after today) > missing.

- [ ] **Step 1: Write the failing specs** (factory seasons, calendars and meetings in 2031-2035; disk files under a tmp `data_dir` with `SeasonBoardDiskFixtures`, as `disk_index_spec` does):
  - `db_index_spec`: 'lists the meetings of the season no calendar row links, with their result counts'.
  - `phase_one_meeting_spec`: 'reads the meeting id of the Phase 1 of a source', 'falls back to data.meeting_id', 'gives nil for a missing, empty or broken phase1.json'.
  - `season_rows_spec`: 'gives a circuit season one row per calendar row and one per meeting without a calendar row'; 'marks a meeting with results in, a calendar row without a meeting missing, a cancelled one cancelled'; 'gives a FINA or LEN season without a meeting one season row, upcoming when it starts after today, missing when past'; 'gives a CSI season with nothing at all no row'; 'joins a waiting source to its calendar row by FIN id, and by the meeting id of its Phase 1 otherwise' (status pending, detail `:waiting`); 'lists a waiting source matched to no row on its own, after the dated rows'.
- [ ] **Step 2: Run** `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3 bundle exec rspec spec/services/season_board/season_rows_spec.rb spec/services/season_board/phase_one_meeting_spec.rb spec/services/season_board/db_index_spec.rb` — Expected: FAIL (new constants, new method).
- [ ] **Step 3: Implement** the four files.
- [ ] **Step 4: Run** the same command plus `spec/services/season_board/builder_spec.rb` — Expected: PASS.
- [ ] **Step 5: Commit** "Season board: rows of the other seasons of a pair (0.20.48, task 3)".

### Task 4: The pair view: merge, counts, filters

**Files:**
- Create: `app/services/season_board/pair_view.rb`
- Modify: `app/services/season_board/filters.rb` (a `status` member)
- Test: `spec/services/season_board/pair_view_spec.rb`, `spec/services/season_board/filters_spec.rb`

**Interfaces:**
- Consumes: `PairStatus`, `SeasonRow`, `Builder::Result`, `Builder.hidden_as_done?`.
- Produces: `Filters = Data.define(:state, :status, :show_unlinked, :show_done)` with `status: nil` as default (the existing `Filters.new(state:, show_unlinked:, show_done:)` callers keep working); `keys` adds `'status'`; `valid_status(value) -> String|nil` (a `PairStatus::STATUSES` name); cookie unchanged otherwise.
- Produces: `SeasonBoard::PairView.new(year:, board: nil, season_rows: [], today: Date.current)`; `Entry = Data.define(:kind, :row, :status)` (`kind` `:board` or `:season`); `#entries -> Array<Entry>`; `#status_counts -> Hash{Symbol=>Integer}` (STATUSES order, zero counts left out); `#visible(filters) -> Array<Entry>`; `#board -> Builder::Result|nil`; `#current? -> Boolean` (board present).

Merge rule: the board rows keep their order; each dated season row goes right before the first board row whose `first_date` is after its date (after the last board row when none is); undated season rows last. Visibility: `status` keeps the entries of that status; `state` keeps only the board entries in that state; without `show_done`, a board row `Builder.hidden_as_done?` and a season row with status `:in` and a date before today are hidden; without `show_unlinked`, board rows `not_linked` are hidden (as today).

- [ ] **Step 1: Write the failing specs**: 'slots a season row between the board rows by date and keeps the board rows in their order'; 'puts the undated season rows last'; 'counts every row of the pair per status, the board rows through their state'; 'filters every row by status, and a state chip keeps the board rows only'; 'hides the past rows already in unless show_done'; `filters_spec`: 'reads and stores a status', 'drops an unknown status'.
- [ ] **Step 2: Run** `bundle exec rspec spec/services/season_board/pair_view_spec.rb spec/services/season_board/filters_spec.rb` — Expected: FAIL.
- [ ] **Step 3: Implement**.
- [ ] **Step 4: Run** the same command — Expected: PASS.
- [ ] **Step 5: Commit** "Season board: pair view, status counts and filter (0.20.48, task 4)".

### Task 5: The page

**Files:**
- Create: `app/components/season_board/season_row_component.rb` (+ `.html.haml`)
- Modify: `app/controllers/season_board_controller.rb` (`index`, `rows_frame_locals`, `visible_rows`, `assign_counts`, `assign_filters`), `app/views/season_board/index.html.haml`, `app/views/season_board/_rows_frame_content.html.haml`, `app/components/season_board/row_component.html.haml` (FIN badge before the name), `config/locales/season_board.{en,it}.yml` (`season_board.pairs.*`, `season_board.season_rows.*`)
- Test: `spec/requests/season_board/year_pairs_spec.rb`, `spec/components/season_board/season_row_component_spec.rb`

**Interfaces:**
- Consumes: Tasks 1-4.
- Produces: GET `season_board_path(year:)`; the rows frame locals add `pair:` (PairView) and `entries:` (visible entries); DOM ids `season-board-pairs` (selector), `season-board-seasons` (seasons line), `season-board-status-chips`, `season-row-<key>`.

Page rules: `index` reads `@year = PairChoice.call(params[:year])`; the board is built (`Snapshot.build!(latest_season)`, as today) only when `YearPairs.year_of(latest_season) == @year`; the other seasons of the pair go through `SeasonRows`. Header: a Bootstrap dropdown of `YearPairs.years` (links `season_board_path(year:)`, the current pair marked), then one line per season of the pair (federation badge, `#id`, description, begin – end dates, links to `sources_results_path(season_id:)` and `sources_pdfs_path(season_id:)`). The FIN board's header actions, automation switches, SQL-pending, clean-up, orphans, unmatched and off-board blocks render only when the board is built. Status chips on every pair (counts from `PairView#status_counts`, links with `status:` and `filters=1`); the state chips and toggles as today when the board is built. Table: board entries through `RowComponent`, season entries through `SeasonRowComponent` (same seven columns: date or "–", federation badge + name, or for a `:season` row the description and "no meeting in the DB", place, local (`#meeting_id` + MIR/MRR, or `cal. #id`, or "–"), status badge (+ detail label), "–", action). Season row actions, pending rows only: "Open in Data-Fix" (`ActionPaths.review_step_path(source_path, review_phase || 1)`) and, for detail `:waiting` or `:prepare_failed`, a "Prepare" `button_to sources_prepare_path(path: <path relative to the data root>, season_id:, return_to: 'season_board')`.

- [ ] **Step 1: Write the failing specs**: request: 'opens on the current pair and slots the LEN row of the pair by date among the board rows' (a LEN season of the current championship year, the board rows from a stubbed watcher state as `season_board_controller_spec` does); 'shows a past pair with its rows and statuses, without the board-only header actions'; 'remembers the pair chosen' (second GET without `year`); 'ignores an unknown year'. Component: 'offers Prepare and Open in Data-Fix for a waiting source'; 'shows a season row with no meeting and no action'.
- [ ] **Step 2: Run** `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3 bundle exec rspec spec/requests/season_board/year_pairs_spec.rb spec/components/season_board/season_row_component_spec.rb` — Expected: FAIL.
- [ ] **Step 3: Implement**.
- [ ] **Step 4: Run** the same command plus `spec/requests/season_board_controller_spec.rb spec/requests/season_board_link_adopted_spec.rb spec/requests/season_board spec/components/season_board spec/services/season_board`, then `bundle exec rspec --tag guards` — Expected: PASS.
- [ ] **Step 5: Commit** "Season board: year-pair selector and the other seasons' rows (0.20.48, task 5)".

### Task 6: Prepare from a row of another season; docs and version

**Files:**
- Modify: `app/controllers/sources/results_controller.rb` (`fin_source?`, `redirect_with`), `docs/season_board.md` (section "Year pairs"), `docs/operator_guide.md` (one paragraph), `docs/plans/results-sources-backlog.md` (S1-S6 row and section 4), `CHANGELOG.md`, `lib/version.rb`
- Test: `spec/requests/sources/results_spec.rb`

**Interfaces:**
- Produces: POST `sources_prepare_path(path:, season_id:, return_to: 'season_board')` redirects to `season_board_path`; `fin_source?` is true only for the board's FIN season (`SeasonBoard::Builder.latest_season&.id == season_id`).

- [ ] **Step 1: Write the failing specs**: 'prepares a FIN source of a season the board does not show'; 'returns to the season board when asked'; the existing refusal of a board FIN source stays green.
- [ ] **Step 2: Run** `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3 bundle exec rspec spec/requests/sources/results_spec.rb` — Expected: FAIL on the two new examples.
- [ ] **Step 3: Implement**; write the docs, CHANGELOG 0.20.48 (what the operator sees, the shared rule and its June cases, no automation on other seasons, the statuses), PATCH '48'.
- [ ] **Step 4: Run** the spec, then the closing checks below — Expected: PASS.
- [ ] **Step 5: Commit** "Season board by year pair (0.20.48)".

## Closing checks

- `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3 bundle exec rspec spec/services/season_board spec/components/season_board spec/requests/season_board spec/requests/season_board_controller_spec.rb spec/requests/season_board_link_adopted_spec.rb spec/requests/sources spec/services/dashboard spec/requests/dashboard_spec.rb` — Expected: 0 failures.
- `bundle exec rspec --tag guards` — Expected: 0 failures.
- `bundle exec rubocop` on every changed Ruby file — Expected: no offenses.
- On the dev DB (read-only): `bin/rails runner` building `SeasonRows` for seasons 252 and 244 — Expected: 124 rows for 252 (122 calendar rows + 2 meetings), one *in* row for 244.

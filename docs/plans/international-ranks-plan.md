# International ranks (FINA / LEN) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** FINA and LEN ranks are never renumbered on their own; gaps are kept and explained; the manual re-rank asks for a typed confirmation (backlog O7, 0.20.43).

**Architecture:** One helper (`Recompute::International`) tells whether a season is FINA/LEN. Every place that ranks reads it: Data-Fix Step 5 (`ProgramRanks`, `RankAssigner`, verdict, page), the `/health` ranks check, the `ranks.recompute` operation and its rake caller, the issue-report autofix.

**Tech Stack:** Rails 8.1, RSpec, HAML, i18n en + it.

**Spec:** `docs/plans/international-ranks-design.md`

## Global Constraints

- Federation codes `FINA`, `LEN` only (`GogglesDb::FederationType#code` through `season.season_type.federation_type`).
- No change of behaviour, text or rake output for FIN, CSI, UISP seasons (rake parity baselines in `spec/support/rake_parity/` stay green).
- Rank 0 for disqualified, out-of-race and timeless rows stays the rule for FINA/LEN.
- Typed token: `RERANK <FINA|LEN> <target id>` (season id for a season run, meeting id for a meeting run).
- Every Ruby file starts with `# frozen_string_literal: true`; rubocop targets Ruby 3.1.4 (no anonymous `*`/`**` forwarding).
- Texts in `en` and `it` (`spec/i18n_parity` guard); swimmer names in new specs from FFaker NameIT.
- Targeted spec runs: `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3 bundle exec rspec <files>`; no file paths together with `--tag`.
- Version 0.20.43, BUILD 20261221; CHANGELOG entry.

## Review Focus

1. A FINA/LEN source whose Phase 5 file holds an older `_meta.ranks` block (no `kept` keys): Step 5 must ask for a rebuild (stale), never crash. Test in Task 2.
2. A season id that does not exist, or nil (default season of a path without a numeric folder): `Recompute::International` answers nil/false, never raises. Test in Task 1.
3. A FINA/LEN meeting with both a ranked disqualified row and gaps: one **error** finding (not info), the Fix button still offered. Test in Task 5.
4. The rake on a FINA/LEN target with an empty answer (EOF on stdin): nothing written, exit 0. Test in Task 7.
5. A FIN source on Step 5 shows no international alert and its program cards keep the `recomputed` note. Test in Task 4.

---

### Task 1: `Recompute::International`

**Files:**
- Create: `app/strategies/recompute/international.rb`
- Test: `spec/strategies/recompute/international_spec.rb`

**Interfaces:**
- Produces: `Recompute::International::FEDERATION_CODES = %w[FINA LEN].freeze`; `Recompute::International.federation_code(season) -> String | nil` (season: a `GogglesDb::Season`, an Integer/String id or nil; unknown id → nil); `Recompute::International.season?(season) -> Boolean`.

- [ ] **Step 1: Write the failing spec**: `'gives FINA for a MASFINA season and LEN for a MASLEN one'` (seasons built with `season_type: GogglesDb::SeasonType.find_by(code: 'MASFINA')` / `'MASLEN'`), `'gives nil for a FIN season'`, `'accepts a season id'`, `'gives nil for nil and for an unknown id'` (`federation_code(0)`, `federation_code(nil)`), `season?` true/false.
- [ ] **Step 2: Run it**: `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3 bundle exec rspec spec/strategies/recompute/international_spec.rb` → FAIL (uninitialized constant).
- [ ] **Step 3: Implement** with `GogglesDb::Season.unscoped.find_by(id:)` for ids, `season.season_type&.federation_type&.code`.
- [ ] **Step 4: Run it** → PASS.
- [ ] **Step 5: Commit** at the end of Task 9 (one delivery commit).

### Task 2: Step 5 ranks kept (`ProgramRanks`, `RankNotes`)

**Files:**
- Modify: `app/strategies/import/phase5_steps/program_ranks.rb`, `app/strategies/import/phase5_steps/rank_notes.rb`
- Test: `spec/strategies/import/phase5_steps/program_ranks_spec.rb`

**Interfaces:**
- Consumes: `Recompute::International.season?(pipeline.season)` in `.refresh!` and `.stale?`.
- Produces: `ProgramRanks.new(source_path:, phase5_path:, fresh: false, international: false)`; plan status `:kept` (not consistent + international; the guard is not asked); `_meta.ranks` gains `'kept'` (list entries as `recomputed`) and `'kept_count'`, `programs` status `'kept'`, nothing in `'printed'`; `#stats` unchanged. `RankNotes#kept`, `#kept_count`; `#note_for` returns `{ status: 'kept', changes: [], missing: 0 }` for a kept program.

- [ ] **Step 1: Failing examples**: `'keeps the printed ranks of an international program whose ranks do not follow the times'` (stage ranks 1, 5, 9 on 30/31/32 s with `international: true` → `ranks_of` stays `[1, 5, 9]`, `stored_meta['ranks']` includes `'kept_count' => 1, 'recomputed_count' => 0, 'printed' => {}` and `programs` `{'individual' => {program_key => {'status' => 'kept'}}}`); `'still stages rank 0 for an international disqualified row'` (row with rank 2 + disqualified → 0); `'is stale for an international source whose stored block predates the kept status'` (write a block with `'programs' => {}`, then `stale?` true); `RankNotes` example `'gives a kept note'`.
- [ ] **Step 2: Run** the spec file → FAIL (unknown keyword `international`).
- [ ] **Step 3: Implement**; `RankPlan` needs no change (`target` keeps the printed rank for any status but `:recomputed`).
- [ ] **Step 4: Run** the spec file and `rank_guard_relay_spec.rb` → PASS.

### Task 3: `RankAssigner` computes nothing for FINA/LEN

**Files:**
- Modify: `app/strategies/import/phase5_steps/rank_assigner.rb`, `app/strategies/import/phase5_populator.rb`
- Test: `spec/strategies/import/phase5_steps/rank_assigner_spec.rb`

**Interfaces:**
- Produces: `RankAssigner.new(stats:, international: false)`; `#assign!` writes nothing when international. The populator passes `international: Recompute::International.season?(DataFix::SourceResolver.new.detect_season_from_pathname(source_path))` (the season the pipeline uses).

- [ ] **Step 1: Failing example** `'computes no rank for an international source (the printed positions stay)'`: pool two rows of a `"ranks": "heat"` event with ranks 1 and 1, `assign!` → both stay 1, `stats[:ranks_computed]` 0.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** the file + `spec/strategies/import/phase5_populator*` specs that mention ranks → PASS.

### Task 4: Step 5 verdict and page

**Files:**
- Modify: `app/services/data_fix/verdicts/phase5.rb`, `app/services/data_fix/pipeline.rb` (`VERDICT_VERSION` 10, comment "10: ranks kept as printed on a FINA/LEN source"), `app/controllers/data_fix/results_controller.rb` (`@international_federation = Recompute::International.federation_code(pipeline.season)` in `review_results`), `app/views/data_fix/review_results.html.haml`, `app/views/data_fix/_rank_note.html.haml`, locales `data_fix_pipeline.{en,it}.yml` and the `data_fix.ranks.*` files.
- Create: `app/views/data_fix/_international_ranks_alert.html.haml` (locals `federation:`, `kept_count:`; `.alert.alert-warning#international-ranks-alert`).
- Test: `spec/services/data_fix/verdicts/phase5_spec.rb`, `spec/views/data_fix/_result_program_card_ranks.html.haml_spec.rb`, new `spec/views/data_fix/_international_ranks_alert.html.haml_spec.rb`, `spec/services/data_fix/pipeline_spec.rb` (version 10), one request example rendering `review_results` for a source under a `<FINA season id>/` folder (alert present) and one for a FIN season (absent) in the request spec that already GETs `review_results`.

**Interfaces:**
- Consumes: `RankNotes#kept_count`, note status `'kept'` (Task 2).
- Produces: verdict info line `ranks_kept` (`count:`), `counts['ranks_kept']`.

- [ ] **Step 1: Failing examples**: verdict `'lists the kept programs as an info line'` (level `info`, never `review`); `_rank_note` with `status: 'kept'` renders `[data-rank-note="kept"]` with `t('data_fix.ranks.kept')`; the alert partial shows the federation, the count and the Operations hint; the request examples above; `VERDICT_VERSION` 10.
- [ ] **Step 2: Run** them → FAIL. **Step 3: Implement** (alert texts: "<FINA> meeting: only the Italian swimmers are imported, so the ranks are the official places and are kept as printed (%{count} programs with gaps). To re-rank, use "Recompute ranks" in Operations after the commit: it asks for a typed confirmation."). **Step 4: Run** → PASS.

### Task 5: `/health` info finding

**Files:**
- Modify: `app/services/health/result_checks/base.rb` (`Row` gains `title_key:` default `'finding'`), `app/services/health/checks/results.rb` (passes `title_key: row.title_key`), `app/services/health/result_checks/ranks.rb`, `config/locales/health.{en,it}.yml` (`finding_international`, howto sentence).
- Test: `spec/services/health/checks/results_ranks_spec.rb`

**Interfaces:**
- Produces: on a FINA/LEN season a meeting with only gaps → `severity: 'info'`, `title_key: 'finding_international'`, title args `federation:`; any ranked invalid row → `'error'` with `'finding'` as today; payload `'international' => code` on both.

- [ ] **Step 1: Failing examples**: `'reports the gaps of a FINA season as info, kept as they are'` (title includes "kept as they are"); `'still reports a ranked disqualified result of a LEN season as an error'` (also with gaps: one error finding); `'offers the recompute on the info finding'` (`Maintenance::Operations::RanksRecompute.offer_for?`).
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** the file + `results_ranks_no_show_spec.rb` → PASS.

### Task 6: Operation typed confirmation and red warning

**Files:**
- Modify: `app/services/maintenance/operations/ranks_recompute.rb`, `app/components/maintenance/plan_report_component.{rb,html.haml}` (summary key `'international'` excluded from the facts, shown as `.alert.alert-danger.fw-bold#operation-run-international` above the outcome), `config/locales/maintenance.{en,it}.yml`.
- Test: `spec/services/maintenance/operations/ranks_recompute_spec.rb`, `spec/components/maintenance/plan_report_component_spec.rb`

**Interfaces:**
- Produces: `#federation_code` (of the season target, or of the meeting's season); `#confirmation_for(plan)` → `:typed` when international, else `:one_click`; `#typed_token` → `"RERANK #{code} #{subject.second}"` or nil; plan `summary['international'] = code`.

- [ ] **Step 1: Failing examples**: `'asks for RERANK FINA <season id> on a FINA season'`, `'asks for RERANK LEN <meeting id> on a meeting of a LEN season'`, `'stays one click on a FIN season, without the international key'`; component `'shows the international warning in red above the outcome'`.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** + `spec/requests/maintenance/runs*` → PASS.

### Task 7: Rake prompt

**Files:**
- Modify: `app/services/maintenance/rake_runner.rb` (`#typed?(token) -> Boolean`: prints `"Type '#{token}' to proceed: "`, compares the stripped answer), `app/services/maintenance/rake_tasks/recompute_tasks.rb`
- Test: `spec/tasks/recompute_rake_spec.rb`

**Interfaces:**
- Consumes: `operation.typed_token`, `summary['international']` (Task 6).
- Produces: on a FINA/LEN target, after the dry run output: the warning lines, then the prompt; a wrong or empty answer prints `Nothing written.` and stops with 0 (both simulate modes).

- [ ] **Step 1: Failing examples** (stdin as `StringIO`): `'writes nothing on a FINA meeting without the typed text'` (answer `"y\n"` and EOF), `'writes the script after the typed text'`.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** the file + `spec/tasks/recompute_parity_spec.rb` → PASS (FIN output unchanged).

### Task 8: Issue-report autofix

**Files:**
- Modify: `app/controllers/api_issues_controller.rb` (`new_result_rank` → 0 on a FINA/LEN season; `flash[:warning]`), `config/locales/*` (`issues.msgs.international_rank`).
- Test: `spec/requests/api_issues_controller_spec.rb`

- [ ] **Step 1: Failing example** `'gives rank 0 on a FINA/LEN meeting and asks for the official place'`, with a badge of a MASFINA/MASLEN season (`GogglesDb::Badge.joins(:season, :category_type).where(seasons: { season_type_id: [7, 8] }, category_types: { relay: false }).last`).
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** the describe block → PASS.

### Task 9: Docs, version, verification, commit

**Files:** `CHANGELOG.md`, `lib/version.rb`, `docs/data_fix/PHASES.md` (Phase 5 ranks), `docs/season_board.md` (ranks check, Operations), `docs/plans/results-sources-backlog.md` (O7 done), `AGENTS.md` only if it describes ranks.

- [ ] **Step 1:** Docs + CHANGELOG 0.20.43 + version.
- [ ] **Step 2:** `bundle exec rubocop` on the changed Ruby files; `bundle exec haml-lint` on the changed templates → no new offense.
- [ ] **Step 3:** Focus groups `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3 bundle exec rspec --tag data_import --tag guards` plus the non-grouped specs touched (health, maintenance, tasks, api_issues, views) → 0 failures.
- [ ] **Step 4:** Commit `Ranks: FINA/LEN kept as printed, typed re-rank (0.20.43)`; final review (opus); one fix pass; commit.

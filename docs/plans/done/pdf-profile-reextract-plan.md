# Result PDFs: re-extract after a layout-profile fix — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An LT4 extracted by an older version of its layout profile counts as outdated; unedited meetings are re-extracted and rebuilt automatically, edited ones through one approved Data-Fix button; only the steps the new extraction changes (and the steps built on them) are discarded and rebuilt.

**Architecture:** `PdfResults::ProfileStaleness` compares `_meta.profile` / `_meta.profile_version` with `PdfResults::ProfileRegistry`. A forced `PdfExtractJob` gains `rebuild: true`: after a successful extraction it runs `DataFix::PdfRebuild`, which compares the old LT4 (the extraction's backup) with the new one section by section (`PdfResults::Lt4Sections`), invalidates the changed phases plus their downstream ones, restamps the untouched phases (`Pipeline#restamp!(phase, keys: ['source'])`, edits kept) and queues the prepare. The automatic path goes through `SeasonBoard::PdfExtractPlanner` (same budget); the approved path is a Data-Fix notice with a button, plus an inbox line.

**Tech Stack:** Rails 8.1, Solid Queue, DataFix::Pipeline, HAML/ViewComponent, RSpec.

**Spec:** `docs/plans/done/pdf-profile-reextract-design.md`

## Global Constraints

- Work on `main`, uncommitted; Steve commits. No commit steps.
- New version **0.20.16** (`lib/version.rb` PATCH `'16'`, BUILD today) with its own CHANGELOG entry on top (0.20.15 is the other session's FICR relay fix; 0.20.14, the DB restore work, is still uncommitted too).
- **Never edit a layout profile** (`app/strategies/pdf_results/profiles/*.yml`): another session is changing them. Specs stub `PdfResults::ProfileRegistry.find(id)` to return a profile double with the version they need.
- Specs write only in temporary data roots (`Dir.mktmpdir`), never in the real `crawler/data` (`Outbox.guard_test_path!` rules apply); swimmer names from FFaker.
- Every Ruby file starts with `# frozen_string_literal: true`; copy in en + it; Bootstrap 5 markup; navigation guard: no new HTML page (only a POST action).
- Committed meetings (`results.done`) are never listed, queued or touched.
- Targeted specs per task; full suite at the end; rubocop + haml-lint clean on changed files.

## Review Focus

1. A re-extraction that fails or finds no profile → nothing invalidated, the old phases and the notice stay (Task 3).
2. An LT4 not written by the profile engine (crawler LT4, `_meta.source` ≠ `pdf_profile`) or without `profile_version` → never outdated (Task 1).
3. An edited phase whose section did not change → kept with its edits and fresh (restamped), not stale (Task 2).
4. A profile bump with many outdated meetings → at most `PdfExtractPlanner::MAX_OUTSTANDING` automatic re-extractions per pass (Task 4).
5. An LT4 in `results.done` with an outdated profile → never listed nor queued (Tasks 1, 4).

---

### Task 1: `PdfResults::ProfileStaleness`

**Files:**
- Create: `app/strategies/pdf_results/profile_staleness.rb`
- Test: `spec/strategies/pdf_results/profile_staleness_spec.rb`

**Interfaces:**
- Produces: `Entry = Data.define(:lt4_path, :pdf_path, :profile, :from_version, :to_version)`;
  `.outdated?(meta) -> Boolean` (`meta['source'] == 'pdf_profile'`, profile known, `meta['profile_version'].to_i` < current `.to_i`);
  `.meta_of(lt4_path) -> Hash | nil` (`'source', 'profile', 'profile_version'` read from the last 8 KB of the file — `Lt4Writer` writes `_meta` last — falling back to a full parse when not found);
  `.entry_for(lt4_path) -> Entry | nil` (nil when not outdated);
  `.outdated_in(data_root:, season_id:) -> Array<Entry>` (`results.new/<season>/*-lt4.json` only; `pdf_path` via `PdfResults::ExtractionPaths.pdf_path_for`).

- [ ] **Step 1: Failing tests** — with a stubbed registry (`fin` at version 3): `{source: pdf_profile, profile: fin, profile_version: 2}` outdated; version 3 not; `source: 'crawler'` not; no `profile_version` not; unknown profile not; `meta_of` reads a pretty-printed and a compact LT4 written to a tmp dir (with a long `warnings` array before `source`); `outdated_in` lists a `results.new` LT4 at v2, skips one at v3 and one in `results.done`.
- [ ] **Step 2: Run** `bundle exec rspec spec/strategies/pdf_results/profile_staleness_spec.rb` — Expected: FAIL (uninitialized constant).
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** — Expected: PASS.

### Task 2: Section comparison and `DataFix::PdfRebuild`

**Files:**
- Create: `app/strategies/pdf_results/lt4_sections.rb`, `app/services/data_fix/pdf_rebuild.rb`
- Modify: `app/services/data_fix/pipeline.rb` (`.downstream_of(phases) -> Array<Integer>` from `UPSTREAMS`)
- Test: `spec/strategies/pdf_results/lt4_sections_spec.rb`, `spec/services/data_fix/pdf_rebuild_spec.rb`, `spec/services/data_fix/pipeline_spec.rb` (downstream)

**Interfaces:**
- Produces: `PdfResults::Lt4Sections.digests(json) -> { 1 => sha, ..., 5 => sha }` — 1: the root keys but `swimmers teams teamRankings events _meta` (meeting header, sessions, pool, dates); 2: `teams` + `teamRankings`; 3: `swimmers`; 4: `events` with every result row removed (codes, genders, categories, programs); 5: everything but `_meta`. `.changed_phases(old_json, new_json) -> Array<Integer>`.
- `DataFix::Pipeline.downstream_of([1]) => [3, 4, 5]`, `([2]) => [3, 5]`, `([5]) => []`.
- `DataFix::PdfRebuild.call(lt4_path:, old_lt4_path:, origin:, season_id:, fin_event_id: nil) -> Result(changed:, discarded:, kept:)`: changed = `Lt4Sections.changed_phases`; targets = changed ∪ `downstream_of(changed)`; `pipeline.invalidate!(phases: targets, reason: :pdf_reextracted, force: true)`; every other existing phase `restamp!(phase, keys: ['source'])`; origin `'operator'` → `SeasonBoard::Scheduler.prepare!(season_id:, source_path: lt4_path, origin: 'operator', fin_event_id:)`; origin `'auto'` → no prepare (the planner pass queued by `PdfExtractJob#after_automatic_run` prepares the missing phases). Event `data_fix.pdf_rebuilt` (data: changed, discarded, kept).

- [ ] **Step 1: Failing tests** — sections: changing a team name changes 2 and 5 only; a result time changes 5 only; a session date changes 1 and 5; only `_meta` changes nothing. Rebuild (tmp source + phase files 1-5 built through the pipeline's own helpers, phase 1 edited): teams changed → phases 2, 3, 5 deleted (backed up), 1 and 4 kept, phase 1 still edited and `stale?(1)` empty; nothing changed → nothing deleted, every phase fresh; origin operator queues a prepare (`have_enqueued_job(DataFixPrepareJob)` with origin 'operator'), origin auto queues none.
- [ ] **Step 2: Run** the three specs — Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** — Expected: PASS.

### Task 3: Re-extract and rebuild chain + the Data-Fix button

**Files:**
- Modify: `app/strategies/pdf_results/extraction.rb` (`Result#backup_path`, the backup written by a forced run; nil otherwise)
- Modify: `app/jobs/pdf_extract_job.rb` (`rebuild: false` kwarg: after a `:ok` result with `rebuild`, `DataFix::PdfRebuild.call(lt4_path: result.lt4_path, old_lt4_path: result.backup_path, origin:, season_id:, fin_event_id:)`; nothing on any other status)
- Modify: `app/services/season_board/scheduler.rb` (`pdf_extract!(..., force: false, rebuild: false)`, passed through)
- Modify: `config/routes.rb` (`post 'data_fix/pdf_reextract', to: 'data_fix/sessions#pdf_reextract', as: 'data_fix_pdf_reextract'`), `app/controllers/data_fix/sessions_controller.rb` (`pdf_reextract`: params `file_path` (the source); refuses when the PDF is missing or its extraction is pending; `ScanState.queue!` + `PdfExtractJob.perform_later(pdf_path:, force: true, rebuild: true)`; redirect to `sources_pdf_path(path: relative)` with a notice)
- Test: `spec/jobs/pdf_extract_job_spec.rb`, `spec/strategies/pdf_results/extraction_spec.rb` (backup_path), `spec/services/season_board/scheduler_spec.rb`, `spec/requests/data_fix/sessions_pdf_reextract_spec.rb`

- [ ] **Step 1: Failing tests** — job with `rebuild: true` and an `:ok` result calls `DataFix::PdfRebuild` with the backup path; with a `:failed` / `:no_profile` result it does not (phases untouched); without `rebuild` it does not. Scheduler passes `force`/`rebuild`. Request: POST queues the job with `force: true, rebuild: true` and redirects to the PDF page; refuses (alert) when the extraction is pending.
- [ ] **Step 2: Run** — Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** — Expected: PASS.

### Task 4: Automatic re-extraction of unedited meetings

**Files:**
- Modify: `app/services/season_board/pdf_extract_planner.rb`, `pdf_extract_planner/pdf_folder.rb`, `pdf_extract_planner/row_rules.rb`
- Test: `spec/services/season_board/pdf_extract_planner_spec.rb` (+ its helper specs)

**Interfaces:**
- Consumes: `ProfileStaleness.entry_for` (Task 1), `Scheduler.pdf_extract!(force: true, rebuild: true)` (Task 3).
- Rules: a PDF whose `results.new` LT4 is profile-outdated passes `:lt4_exists` and `:settled`, and `RowRules` ignores that LT4 for `:results_on_disk`; it is queued with `force: true, rebuild: true` when its pipeline holds no operator edit; else skip reason `:profile_outdated_edited` (not FOR_GOOD: the inbox shows it). An LT4 in `results.done` keeps `:lt4_exists`. Budget unchanged.

- [ ] **Step 1: Failing tests** — outdated + unedited → queued forced with rebuild; outdated + edited → `:profile_outdated_edited`, nothing queued; current profile → `:lt4_exists` as before; outdated in `results.done` → `:lt4_exists`; three outdated unedited PDFs → only `MAX_OUTSTANDING` queued; switch off → nothing (as today).
- [ ] **Step 2: Run** the planner specs — Expected: the new examples FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the planner specs + `spec/services/season_board/pipeline_planner_spec.rb` — Expected: PASS.

### Task 5: Notices and the inbox line

**Files:**
- Create: `app/components/data_fix/pdf_profile_outdated_component.rb` + `.html.haml` ("Extracted with `fin` v2, current v3" + **Extract again with v3 and rebuild**, `turbo_confirm` listing the edited steps as "may be discarded"; renders nothing when not outdated)
- Modify: `app/components/data_fix/stepper_component.html.haml` (render it under the stepper on every step), `app/views/sources/pdfs/show.html.haml` + `app/controllers/sources/pdfs_controller.rb` (the same notice on the PDF page)
- Create: `app/services/inbox/sources/pdf_profile_outdated.rb` (one item per outdated meeting of the board season that the automation will not take: edited, or `auto_pdf_extract` off; action → its Data-Fix page); register in `config/initializers/inbox.rb`
- Modify: `config/locales/data_fix*.{en,it}.yml`, `sources*.{en,it}.yml`, `inbox.{en,it}.yml`
- Test: `spec/components/data_fix/pdf_profile_outdated_component_spec.rb`, `spec/services/inbox/sources/pdf_profile_outdated_spec.rb`, `spec/requests/sources/pdfs_controller_spec.rb` (notice)

- [ ] **Step 1: Failing tests** — component: outdated source → text with both versions, button posting to `/data_fix/pdf_reextract` with `file_path`, confirm naming the edited steps; current → nothing. Inbox: edited outdated meeting listed with its Data-Fix link; unedited listed only when the switch is off; `results.done` never. PDF page shows the notice for an outdated LT4.
- [ ] **Step 2: Run** — Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** + `spec/i18n_parity_spec.rb` + `spec/services/shell/navigation_spec.rb` + `spec/bs4_leftovers_spec.rb` — Expected: PASS.

### Task 6: Docs, changelog, version

**Files:** `docs/pdf_processing/result_extraction.md` (outdated profile, automatic and approved re-extraction, per-section rebuild), `docs/operator_guide.md` (the routine after a profile fix), `docs/season_board.md` (planner rule), `CHANGELOG.md` (0.20.15), `lib/version.rb`, `CLAUDE.md` (PDFs bullet: one clause).

- [ ] **Step 1: Write the docs.**
- [ ] **Step 2: Run** rubocop + haml-lint on every changed file — Expected: clean.

## Final checks

- Run: `bundle exec rspec` — Expected: 0 failures (a PDF profile spec failing because of the other session's in-progress profile edit is reported, not "fixed" here).

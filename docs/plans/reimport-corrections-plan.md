# Re-import corrections: a re-import corrects what is already in the DB

Follow-up of `docs/plans/done/pdf-geometry-extraction-plan.md` (its phase P12). Branch `feature/reimport-corrections`, created from `main` after the PDF extraction branch was merged and pushed (2026-12-06). One commit per phase; no push or merge without asking. The coordinator session updates this table as phases land.

| Phase | Wave | Status |
|---|---|---|
| 0 merge of the PDF branch, branch, this plan | 0 | done |
| S0 seams (move-only split of the two hot files) | 0 | done |
| K1 FICR crawler | 0 | done (0.10.120) |
| K2 duplicate cleaner | 0 | done (0.10.120) |
| A ranks | 1 | done (0.10.121) |
| B individual results (B1-B5) | 1 | done (0.10.123) |
| B6 cut names | 1 | done (0.10.122) |
| Wiring 1 | 1w | done (0.10.125) |
| E gate + rehearsal | 2 | done (0.10.126) |
| C1-C2, C5 relay staging and binding | 2 | done (0.10.128) |
| C4 relay category | 2 | done (0.10.124) |
| C3 relay reconciler | 3 | done (0.10.130) |
| D health checks | 3 | done (0.10.127) |
| Wiring 2a (Step 5 relay card, gate line on the commit report, small fixes) | 3w | done (0.10.129) |
| Wiring 2b (relay overwrite review UI) | 3w | done (0.10.131) |
| Docs, plan closed | 4 | todo |
| Correction runs: Lalla Cecchi 20147, Sporting 20144 | after 2 | waits for the operator's clicks |
| Correction runs: Verolanuova 20135, Solidarietà 20151, Saronno 20137 | after 3w | waits for the operator's clicks |

## Context

The PDF extraction plan is done through P11 (branch `feature/pdf-geometry-extraction`, 0.10.119, full suite green). Its read-only report (`rake pdf_results:compare_db`) showed that five meetings of season 262 are stored with errors, and that a re-import today would not repair them:

- Individual results: a wrong **category** is corrected in place only for valid timed rows; disqualified / no-time rows default to "keep", so the re-import adds a second row beside the old one (the 39 rows found). A wrong **gender** is never paired (9 Sporting rows): duplicate, invisible to every check.
- Relays have no "correct in place" at all. Binding is by team only (lowest id), so every relay of a team in a program binds to the same row; two relays with the same team and time collide in staging and one is silently lost (Saronno); 117 relays have no swimmers; 92 sit under one category per event.
- Ranks follow two rules: the site and most data treat rank 0 as "not ranked", while `Recompute::Ranks` and the FICR imports number disqualified rows at the bottom (33 disqualified results show a medal today).

Operator decisions (2026-12-06): the PDF is the source of truth; a re-import must fix old data by itself, for relays too, including auto-selecting duplicates for purge; rank rule = **rank 0 for DSQ / no-time / out-of-race, valid rows ranked by time with shared ties, computed by Phase 5 whenever the source's ranks do not match the times**; the relay collision is fixed; other imports wait; **the operator clicks Commit and Push**; the coordinator session prepares and verifies.

## Step 0 (done 2026-12-06)

1. `git status` fresh; merge `feature/pdf-geometry-extraction` into `main` the way the earlier plans were merged (check `git log --merges main`), push `main`.
2. New branch `feature/reimport-corrections` from `main`. One commit per phase; no push or merge of this branch without asking.
3. Move `docs/plans/pdf-geometry-extraction-plan.md` to `docs/plans/done/` (P12 continues here) and save this plan, in house style with a status table, as `docs/plans/reimport-corrections-plan.md`.

## Design

### A. One rank rule
- New `Recompute::CompetitionRanking.call(entries)` → `{key => rank}`; valid = not disqualified, not out of race, time > 0 (engine `valid_for_ranking?`); equal times share a rank; everything else 0. Same for relays.
- Used by `Recompute::Ranks#rank_program` (`app/strategies/recompute/ranks.rb`), by Phase 5 (replacing the inline copy in `phase5_populator.rb` `assign_computed_ranks!`) and by the new health check.
- Phase 5, every source: rank 0 at staging for DSQ / no-time / out-of-race rows; a program whose printed ranks are not the competition ranking of its times is recomputed and recorded (printed vs computed, `stats[:ranks_recomputed]`). Guard: skipped and marked `ranks_unverified` when the DB program holds valid rows the source lacks. Verdict: info for crawler sources, review for a `pdf_profile` source.
- Rake parity baseline `spec/support/rake_parity/recompute_ranks_meeting.txt` re-recorded by the coordinator (`RAKE_PARITY_RECORD=1`). Data-Fix review sorts rank-0 rows last.

### B. Individual results
1. Reconciler identity (`app/services/data_fix/individual_result_overwrite_reconciler.rb`, `identity_for`): `[swimmer, event code]` when the event occurs in one session of the meeting, else `[swimmer, session, event code]`; gender never. New review reasons `gender_change`, `session_change`.
2. Defaults: `correct` for every row whose target is unbound, DSQ and no-time rows included (reason `outcome_change` when only one side is DSQ / timeless). A provable duplicate (target bound, same time) defaults to `delete` with merge; it only acts with purge mode on and the purge acknowledgement, as today.
3. Auto-verify (`result_verifier.rb`, `result_duplicate_checker.rb`): a perfect match must be in the same program; only ids are copied (no rank, flags or points from the DB row). Cross-program rows go to the reconciler.
4. Update rules (`committers/legacy_persistence.rb`, `changes_for_update(..., clearable: [])`): `disqualified` can go back to false; DSQ code and notes are cleared when the row is no longer DSQ; `out_of_race` cleared only for `pdf_profile` sources; `reaction_time` and relay points written only when positive (relay points are zeroed today).
5. `Committers::LapSweeper`: zero-time laps of updated results, not in the source, are deleted (logged). `Committers::ProgramSweeper`: programs emptied by this commit are deleted when nothing references them (results, relay results, entries, laps, other staging), with the same `NOT EXISTS` in the logged SQL.
6. Names cut by FICR (`app/strategies/import/solvers/swimmer_solver.rb`): new `Import::Solvers::MeetingRoster`, before the fuzzy search: same birth year + `PdfResults::DbComparison::Names.match_one` (exact or prefix), narrowed by team, among swimmers with results in this meeting, then among the team's season badges. One hit assigns id, full name and gender from the DB (`match_kind: 'meeting_roster'`, pill "Name cut in source"); several hits or a gender conflict go to review. `committers/swimmer.rb` never replaces a name with a prefix of itself.

### C. Relays
1. Staging key: the populator appends `#n` to the second and later relay with the same key (goggles_db untouched); counters count only rows really created. `relay_code` is filled only when a team has two or more relays in an event and the printed names differ (it is shown on the site in place of the team name).
2. `Import::Phase5Steps::RelayBinder`, per event: within (program, team) bind by unique exact non-zero time, then equal swimmer set, then unique leftover; claimed-row tracking; anything else is `ambiguous_relay_bindings` and blocks the verdict. `BINDING_VERSION` 3.
3. `DataFix::RelayResultOverwriteReconciler` across the programs of an event (pair by team with the same three steps): actions correct / keep / delete+merge, stored under `_meta.relay_result_overwrite`. The snapshot / action / validation layer of the individual reconciler is extracted as `DataFix::OverwriteSnapshot` and shared; Step 5 reuses the candidate-row partial and `data_fix_overwrite_controller.js`. Commit: a correction moves the relay to its program (swimmers and relay laps follow by id); a delete goes relay laps → relay swimmers → relay result.
4. `Import::RelayCategory.resolve` → code, source (printed / computed / undivided), consistent?, age sum. The printed category wins; a mismatch with the swimmers' ages is flagged, never overridden (Calvino prints 5 such relays). Age year stays the meeting year (99 of 100 relays of Coopernuoto and Riccione fit it; re-check on the first January meeting). The computed fallback returns a real category code; the commit-time guess (`committers/main.rb` `compute_relay_category_from_swimmers`, unscoped) is removed and an unresolved category blocks Phase 5.
5. Relay swimmers: matched by (relay result, relay order) before creating; the swimmer counter is recomputed in the logged SQL (pattern in `merge/badge.rb`).
6. `Merge::DuplicateResultCleaner`: deletes in FK order; same program + team + time counts as a duplicate when swimmer sets are equal or one side has none (keep the one with swimmers).
7. FICR crawler (`crawler/server/ficr-crawler.js`): the summary fallback writes `category: null` with a warning instead of one category for all; `ranking: null` for DSQ / NP rows.

### D. Health checks (`Health::Checks::Results`, registry, `PostCommitChecks`)
`results.cross_program_duplicates` (one swimmer in two programs of an event), `results.relays_without_swimmers`, `results.empty_programs`, `results.ranks` (DSQ with a positive rank, ranks not matching times; Fix = existing `ranks.recompute`).

### E. Gate and rehearsal for the correction runs
- `DataFix::CorrectionGate` (read-only; `rake pdf_results:gate`, card on the commit summary): compares the Phase 5 outcome plan with the compare_db report, which must expose its pairs with DB ids. Stops unless: every paired DB id is targeted by exactly one staged row of the same event and time; creates = rows only in the PDF; deletes = 0 unless chosen; corrections = the ids with a category or gender difference; no team change, badge move or new team; new swimmers only among PDF-only rows; same for relays; verdict not blocked.
- Rehearsal: `DataFix::CommitRunner#call(rehearse: true)` behind a button on the commit summary: runs the commit in the transaction, captures SQL and stats, then rolls back (no Outbox, no archive). `spec/automation_boundary_spec.rb` stays as it is.

## Phases (at most 3 agents at once; Opus for engine work, Sonnet for mechanical work)

Rules as before: agents run targeted specs with a private ops DB, new spec files instead of appending to `main_spec.rb` / `phase5_populator_spec.rb`, rubocop on explicit file lists; the coordinator reviews, runs the full suite between waves, bumps the version (next 0.10.120) and CHANGELOG, commits.

| Wave | Phase | Model | Owns | Exit |
|---|---|---|---|---|
| 0 | S0 seams: move-only split of `phase5_populator.rb` and `committers/main.rb` into `phase5_steps/{rank_assigner,relay_stager,individual_binder}.rb`, `committers/{individual_overwrite,relay_programs,relay_results,...}.rb`, `overwrite_snapshot.rb` | Opus | the two hot files, the reconciler, `overwrite_metadata.rb` | existing specs green, unedited |
| 0 | K1 FICR crawler | Sonnet | `ficr-crawler.js` + mocha test | `npm test` |
| 0 | K2 duplicate cleaner | Sonnet | `duplicate_result_cleaner.rb` + spec | spec |
| 1 | A ranks | Opus | `recompute/*`, `rank_assigner.rb` | new specs |
| 1 | B individual results (B1-B5) | Opus | reconciler, classifier, verifier, checker, `legacy_persistence.rb`, result / lap committers, sweepers, outcome planner | replay specs per defect class |
| 1 | B6 cut names | Opus | `swimmer_solver.rb`, `meeting_roster.rb`, `committers/swimmer.rb` | solver specs |
| 1w | Wiring 1 (verdicts, views, locales, docs) | Sonnet | views, `data_import.*` / `data_fix_pipeline.*` locales | i18n parity; coordinator re-records the rank baseline |
| 2 | E gate + rehearsal | Opus | `correction_gate.rb`, `db_comparison/report.rb`, rake, `commit_runner.rb`, commit summary | gate and rehearsal specs |
| 2 | C1-C2 staging and binding, C5 | Opus | `relay_stager.rb`, `relay_binder.rb`, relay swimmer / lap committers | Saronno-shaped spec (two relays, same team and time) |
| 2 | C4 relay category | Opus | `relay_category.rb`, `data_integrator.rb`, `relay_programs.rb`, `category_computer.rb` | specs |
| 3 | C3 relay reconciler | Opus | relay reconciler, snapshot, metadata, `relay_results.rb`, preflight, gate relay part | replay specs |
| 3 | D health checks | Sonnet | health registry / checks, `ranks_recompute.rb`, `post_commit_checks.rb`, locales | health specs |
| 3w | Wiring 2 (relay review UI, routes, JS, summary, docs) | Sonnet | relay views, results controller, locales | guard specs |
| 4 | Docs (`docs/data_fix/*`, operator guide, CLAUDE.md, AGENTS.md), plan closed | Sonnet | docs | docs match behaviour |

## Correction runs (operator clicks; the coordinator prepares and checks)

Order, each pushed before the next: **Lalla Cecchi** 20147 (adds 805 laps; the 33 no-show / retired / DSQ rows are the operator's choice) and **Sporting** 20144 (9 gender moves, 5 categories, notes) after wave 2; **Verolanuova** 20135, **Solidarietà** 20151, **Saronno** 20137 (relays) after wave 3w.

Per meeting: extract the PDF (`force`) → prepare to phase 5 → gate must pass → the coordinator reports the expected outcome (updated / moved / created / deleted, relays included) → operator rehearses, commits, pushes → `compare_db` is run again; expected residue only: prefix-paired names, rows the operator kept, events without printed category ranks.

## Risks and guards

| Risk | Guard |
|---|---|
| Ranks recomputed over a partial program | skipped when the DB program has valid rows the source lacks |
| Heat and final rows paired | session stays in the key when the event repeats in the meeting |
| A crawler source clears `out_of_race` | cleared only for `pdf_profile` sources |
| A program deleted while referenced | touched programs only, `NOT EXISTS` in the SQL |
| A full name shortened, or the wrong swimmer matched | never-shorten guard; unique roster hit only |
| A PDF team spelling triggers badge moves | gate: no team change, badge move or new team |
| Two relays swapped | no zero-time match; ambiguity blocks the verdict |
| A delete failing on production only (`swimmer_season_scores`, `individual_records` reference results) | prefer correct in place; deletes only with purge mode, after checking those references |

Open, to raise during the work: the `80X` relay category printed by FIN (filed as 60-79 today, sums 86-96 at Calvino); `api_issues_controller.rb` assigns a positional rank to new results (follow-up).

## Verification

```bash
bundle exec rspec spec/strategies/recompute spec/strategies/import spec/services/data_fix spec/services/health   # per phase, targeted
RAKE_PARITY_RECORD=1 bundle exec rspec spec/tasks/recompute_parity_spec.rb     # coordinator, once, after phase A
cd crawler && npm test
SKIP_SYSTEM=1 bundle exec rspec && bundle exec rspec spec/system               # coordinator, between waves
bin/rails pdf_results:compare_db pdf=<pdf> meeting_id=<id>                      # before and after each run
bin/rails pdf_results:gate lt4=<lt4> meeting_id=<id>                            # must pass before the operator commits
```

- Replay specs (factories shaped on the real cases): NP row in the wrong category → moved, not duplicated; result under the other gender → moved; valid row that became DSQ and back; two relays of one team with the same time → both staged and committed; relays of an event in one program → each moved to its category with its four swimmers; relay re-import over an existing program with three relays of one team → three distinct bindings.
- After the five runs: `compare_db` shows only the expected residue; the four new health checks are clean for season 262; no disqualified result has a positive rank.

## As built: notes for the docs phase

Collected from the phase reports; the docs phase (wave 4) turns them into doc text and deletes this section.

- `docs/pdf_processing/result_extraction.md` ~L298: "the committed results of these meetings already carry the PDF's category and rank, since Data-Fix recomputes them" is wrong (only heat/event-ranked events were recomputed). ~L302: "the DB stores NP rows as disqualified and ranks NP and DSQ rows after the timed ones" is no longer a convention: DSQ, NP, out-of-race and timeless rows have rank 0; `recompute:ranks` settles the ones still numbered.
- `docs/operator_guide.md` ~L143 (ranks): Step 5 now checks every program of every source; recomputed (info for crawled files, review for PDFs), "ranks not checked" when the DB program holds valid rows the source lacks, rank-0 rows listed last, card notes; review item `ranks_stale`.
- `docs/data_fix/DATA_STRUCTURES.md` ~L322: printed ranks are kept only when they match the times or the program is unverified. New `_meta.ranks` block of the phase 5 file (`version`, `staging`, `recomputed`, `unverified`, `programs`, `printed`). Phase 3 fields `match_kind: 'meeting_roster'`, `roster_net`, `name_cut_in_source`, `source_name`, `roster_conflict`; `from_meeting_roster` / `name_match` on match entries. Overwrite snapshot v5 (fields `merge_target_disqualified`, `merge_target_timeless`, `provable_duplicate`; reasons `gender_change`, `session_change`, `outcome_change`). The relay key section (~L82, L613-625) is out of date.
- `docs/data_fix/TECHNICAL.md` ~L130: the Phase 5 recipe ends with `Import::Phase5Steps::ProgramRanks.refresh!`; the populator, committer and reconciler are split (`Import::Phase5Steps::*`, `Import::Committers::{IndividualOverwrite,RelayPrograms,RelayResults,LapSweeper,ProgramSweeper,ResultReferences,ResultUpdateRules,SourceKind}`, `DataFix::OverwriteSnapshot`).
- `docs/data_fix/PHASES.md`: Phase 3 "roster first" (`Import::Solvers::MeetingRoster`); overwrite defaults (correct in place also for DSQ / no-time rows; provable duplicates marked for deletion, inert without Purge); pairing identity (swimmer + event, session when the event repeats; never gender); update rules (clearable DSQ flag / code / notes, `out_of_race` only for PDF sources, reaction time and relay points only when positive); sweepers; deletions of referenced results refused; relay staging / commit are no longer "TODO".
- `docs/season_board.md` ~L239 (`ranks.recompute`): state the rule (ties shared, 0 for rows not valid for ranking). Duplicate cleaner: relay rules of 0.10.120.
- `crawler/README.md` is already updated (0.10.120).
- Operator follow-ups found on the way: swimmer duplicate pairs 2200 / 41350 (BORDONALI BERNARDO) and 51526 / 51349 (CHIARANDINI MASSIMO); Sporting 20144 has three programs whose stored ranks contradict the times (298594, 298566, 298476).
- Wiring 1 (0.10.125): `docs/data_fix/PHASES.md` ~L561 (review panel also names gender, session, outcome and team changes; candidate rows show reason badges and the provable-duplicate line; the verdict counts only the actions that act with the current switches: `overwrite_deletions_inactive` info, `overwrite_correction_inactive` review) and ~L130 (Verify all re-checks the ranks). `docs/data_fix/TECHNICAL.md` ~L178: preflight errors `overwrite_snapshot_outdated`, `overwrite_deletions_referenced`, `ranks_stale`, `relay_category_unresolved`, `relays_not_staged`; ~L176: every block change, Verify, Verify all and "Fix with this" re-run the rank step under the lease; ~L127: `refresh_new_entities!` keeps the roster flags. `_meta.populate.relay_categories` (counters `printed`, `computed`, `undivided`, `unresolved`, `inconsistent`, `gender_unresolved`, `not_staged` + lists) and the verdict codes `relay_category_unresolved` (blocked) / `relay_category_inconsistent` (review). `docs/operator_guide.md`: "Fix with this" only binds ids; relays left out block Step 5 and the commit.
- Open items found by Wiring 1: `confirm_result_duplicate` is not refused while a prepare job holds the lease (it skips `set_source_path`); `app/javascript/controllers/verify_result_controller.js` L87-88 and L179 still describe the old copy modes; unresolved relays are not listed on the Step 5 page itself (only stepper badge, stored verdict details, commit summary).
- E gate + rehearsal (0.10.126): `docs/data_fix/PHASES.md` (Phase 6): the correction gate card on the commit summary (expected creates, updates, moves and deletions against the PDF-against-DB report; a failed gate needs an explicit confirmation, checked again on the server; results cached 15 minutes in an ops snapshot) and "Rehearse commit" (the whole commit in a transaction that is always rolled back; stats, SQL counts by table and verb, SQL download, errors; events `datafix.rehearsed` / `datafix.rehearsal_failed`; same queue and concurrency key as a commit). `docs/pdf_processing/result_extraction.md`: the JSON report lists `pairs`; `rake pdf_results:gate lt4= meeting_id= [out=]`. `docs/operator_guide.md`: read the gate card before committing a re-import; rehearse first. Known limits: a move across sessions always fails the gate; the relay part knows only "bound or created" until the relay reconciler lands; AUTO_INCREMENT counters move after a rehearsal.
- D health checks (0.10.127): `docs/season_board.md` (Data health): the results group also reports, per meeting and read-only, a swimmer with results in two programs of one event (error; repaired by re-importing the meeting), relays without swimmers (warning; counter and rows that disagree are counted apart), empty programs (info) and ranks that break the rule (error when a disqualified, out-of-race or timeless result has a rank, otherwise warning; Fix: `ranks.recompute`, which re-runs the results group); `results.duplicates` carries the tied and swimmerless relay groups as informational counts. `CLAUDE.md`: `Health::ResultChecks::*`, also used by `DataFix::PostCommitChecks::ResultHealth`. Not built: a `programs.sweep` operation for `results.empty_programs`.
- C1-C2, C5 relays (0.10.128): `docs/data_fix/TECHNICAL.md` / `DATA_STRUCTURES.md`: relay import keys may end with `#n`; `_meta.populate` keys `relay_bindings`, `relay_results_matched`, `ambiguous_relay_bindings(_count)`, `relay_swimmer_conflicts(_count)`; binding steps time / tied_time / swimmers / leftover; `Import::Committers::RelayBindingGuard` and `RelayCounters`; relay legs matched by relay order. `relay_code` is never written (no source tells two relays of a team apart by name). Relay laps: the stager stages one lap per leg at the leg's own length, which the relay lap committer skips, so no relay lap is committed from today's sources (all 320 stored ones are from seasons 182 to 222). Known display misses: `_relay_program_card.html.haml` team fallback, `DataFix::RelayNamesBuilder` (LT2 keys only).
- Wiring 2a (0.10.129): `docs/data_fix/PHASES.md`: Step 5 shows a card with the relays the build could not place (`DataFix::RelayBuildReportComponent`, from `_meta.populate`: `relay_categories` unresolved and inconsistent lists, `ambiguous_relay_bindings`, `relay_swimmer_conflicts`; the unresolved, ambiguous and leg-conflict ones block the verdict, the printed-category mismatches ask for a review). "Fix with this" / "Verify" only link the ids of the stored row and are refused (409) while a prepare job holds the source lease. The commit report shows the gate outcome (`preflight['correction_gate']`: `status`, `acknowledged`, `failed_checks`, `computed_at`). `DataFix::RelayNamesBuilder` reads LT2 and LT4 keys and `#n` relays.
- C3 relay reconciler (0.10.130): `docs/data_fix/TECHNICAL.md` / `DATA_STRUCTURES.md`: `_meta.relay_result_overwrite` (`correction_enabled`, `purge_enabled`, `snapshot.version` 5, candidates with `target_state` target_unbound / target_bound / target_conflict / target_missing, `pairing_step` time / tied_time / swimmers / leftover, `provable_duplicate`, `review_reasons` multiple_imported_targets / multiple_stored_relays / category_widening / gender_change / outcome_change / timing_delta / swimmers_differ, `action` keep / correct / delete, `merge`). Defaults: target_unbound correct (a move to the undivided category too, with review), target_bound delete when provable else keep, others keep. Applied at commit (`Import::Committers::RelayOverwrite`: plan re-checked against a fresh discovery, stale entries refused; stored relay updated in place in the new program; delete order relay_laps, meeting_relay_swimmers, meeting_relay_results; `RelayResultReferences::TABLES` empty today). Build order: populate, verify, individual overwrite, relay overwrite, ranks. Stats `mrrs_reassigned`, `mrrs_deleted`, `mrrs_merged`, `mrss_deleted`, `relay_laps_deleted`, `relay_laps_merged`. Preflight errors `relay_overwrite_snapshot_outdated`, `relay_overwrite_snapshot_invalid`, `relay_overwrite_deletions_referenced`; warnings `relay_overwrite_purge_inactive`, `relay_overwrite_review_required`. Verdict issues `relay_overwrite_selected`, `relay_overwrite_correction_inactive`, `relay_overwrite_undecided`, `relay_overwrite_duplicate_risk` (review), `relay_overwrite_deletions_inactive` (info). `BINDING_VERSION` 4, `VERDICT_VERSION` 4. Measured (defaults): moves 14 (20135), 66 (20137, plus one real create: the second 2'53.55 relay of team 839), 12 (20151), 0 (20148); 20154: four 6x50 relays stored under 100-119 move to the undivided category (their six members' ages sum to 204 to 281).
- Wiring 2b (0.10.131): `docs/data_fix/PHASES.md` (Step 5): the "Stored relays to correct" section (`_relay_overwrite_section`, second instance of `data_fix_overwrite_controller.js` with `kind` value; the four overwrite endpoints take `kind=relay`): stored relay, the program it moves to, how it was paired, review reasons; Move and update / Keep / Delete with lap merge; a move needs Correction on, a deletion Purge on plus the acknowledgement on the commit summary; a relay whose imported match is ambiguous can only be kept. Phase 6: the summary counts relay moves, deletions (merged), kept and to review; the purge acknowledgement covers both kinds (`purge_ack` total); the commit report lists the relay stats. `docs/operator_guide.md`: check "Stored relays to correct" before committing a re-import. Known limit: the Step 5 commit button's own confirm counts only the individual deletions (the server-side acknowledgement covers the relays). Sources staged at the same time collide when a swimmer has the same event, category and team in two meetings (import keys carry no meeting): prepare re-imports one at a time.

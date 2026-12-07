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
| Docs, plan closed | 4 | done (docs) |
| Correction runs: Lalla Cecchi 20147, Sporting 20144 | after 2 | done 2026-12-07 (Sporting in two passes, the second after the no-show rule of 0.20.0) |
| Correction runs: Verolanuova 20135, Solidarietà 20151, Saronno 20137 | after 3w | done 2026-12-07 |

**Closed 2026-12-07.** The five meetings were re-imported from their result PDFs, committed and pushed by the operator one at a time (scripts 0518-0522 in `results.sent/262`). Each passed `rake pdf_results:gate` before the commit, and `compare_db` afterwards shows 0 differences on all five; the only residue is the expected one (names paired by prefix; two disqualified relays the PDF prints without swimmers; TERNANA NUOTO's 4X50MI X at Solidarietà, printed without a category and kept at 160-199 by the operator). Saronno: 1,307 results corrected in place (19 moved to their printed category, 38 no-shows unflagged), 83 relays corrected (66 moved out of the one category they all sat in) with their 336 swimmers, and the relay lost in the old staging collision created (NUOTATORI DEL CARROCCIO 4X50MI X 2'53.55, 200-239). Health checks of season 262 after the runs: no cross-program duplicate; no rank finding in the five meetings; relays without swimmers only Verolanuova 46822 and Solidarietà 46853 (both disqualified, "Cambio Irregolare", no names printed); 44 empty programs left by the commits made before the sweeper existed (Verolanuova 18, Saronno 12, Sporting 11, Solidarietà 3; nothing references them, today's scripts touched none of them; see Follow-ups).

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

## Follow-ups

What is left after the plan (the documentation itself is in `docs/data_fix/*`, `docs/operator_guide.md`, `docs/pdf_processing/result_extraction.md`, `docs/season_board.md`, `docs/merge/TEAM_MERGE.md`, `CLAUDE.md`, `AGENTS.md`).

- Operator data follow-ups: swimmer duplicate pairs 2200 / 41350 (BORDONALI BERNARDO) and 51526 / 51349 (CHIARANDINI MASSIMO) to merge; the Calvino PDF is to be re-extracted (its `80X` relays were read as 60-79 before 0.10.124; Calvino prints 5 relays whose category does not fit the members' ages, kept as printed and flagged); `results.ranks` reports three other meetings of season 262 outside this plan (20148 warning 70, 20154 warning 14, 20156 error 67: **Recompute ranks**). Sporting's three programs with contradictory ranks were settled by its re-import.
- Relays printed in a category their members' ages do not fit (kept as printed and flagged for review): Calvino 5, Saronno 11 (10 of them in 80-99, the first band of the event). The operator's explanation: the referees file a team's extra relays, which score nothing, in a catch-all band, usually the first. At Saronno it fits the band (10 of 11 in the first one) but not always the "extra relay" part: 5 of the 11 have another relay of their team in the band their ages give, and SPORT CLUB 12 ISPRA swam a single relay. The printed category is the one the meeting ranked them in, so it stays.
- Built afterwards (0.20.2): the `programs.sweep` operation (**Delete empty programs**) for the `results.empty_programs` finding (44 empty programs in four of the five meetings, 499 in 13 seasons, left by commits made before 0.10.123; a re-import sweeps only the programs it empties).
- Known limits of the review UI: the Step 5 commit button's own confirm counts only the individual deletions (the server-side purge acknowledgement covers the relays).
- Known limits of the engine: a move across sessions always fails the correction gate; no relay lap is committed from today's sources (the stager stages one lap per leg, which the relay lap committer skips; the 320 stored relay laps are from seasons 182 to 222); `relay_code` is never written (no source tells two relays of a team apart by name); `RelayResultReferences::TABLES` is empty, so a relay deletion is not checked against references; the relay age year stays the meeting year (99 of 100 relays fit; re-check on the first January meeting); `api_issues_controller.rb` assigns a positional rank to new results (should follow the rank rule).
- Sources prepared at the same time collide when a swimmer has the same event, category and team in two meetings (import keys carry no meeting): re-import one meeting at a time.

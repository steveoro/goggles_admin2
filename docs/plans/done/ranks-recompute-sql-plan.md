# Ranks recompute from SQL Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `ranks.recompute` (and `recompute:ranks`) builds its script from the SQL window-function query of the Data health ranks check, so a season takes seconds instead of tens of minutes, and the check and the fix share one query.

**Architecture:** A new `Recompute::WrongRanks` holds the query (moved out of `Health::ResultChecks::Ranks`, which calls it). `Recompute::Ranks` keeps its interface and turns the wrong rows into the same SQL script as today, with the old rank in each UPDATE comment. The operation and the rake task stay thin callers.

**Tech Stack:** Rails 8.1 / Ruby 3.4, MariaDB window functions (`RANK() OVER`), RSpec with FactoryBot (goggles_db factories).

**Spec:** `docs/plans/done/ranks-recompute-sql-design.md`

## Global Constraints

- Every Ruby file starts with `# frozen_string_literal: true`; rubocop clean on every changed file.
- The rule: valid = not disqualified, not out of race, time (`minutes * 6000 + seconds * 100 + hundredths`) above 0; expected = `RANK()` over the valid rows of the program ordered by time, else 0. A NULL stored rank always counts as wrong.
- The script: one per run, `Merge::Badge.start_transaction_log` first and `Merge::Badge.end_transaction_log` last, one UPDATE per row whose rank changes, a comment line per meeting with programs.
- UPDATE line: `UPDATE <table> SET updated_at=NOW(), rank=<expected> WHERE id = <id>; -- MPrg: <program id>, <time as to_timing.to_s>, was <old rank or NULL>`.
- `Recompute::Ranks` never writes; the dry run, `Drift::Gate`, local apply and Outbox paths stay untouched.
- `Recompute::CompetitionRanking` and Phase 5 stay unchanged.
- Specs: targeted files only, with a private ops test DB (`OPS_DATABASE_URL=sqlite3:tmp/ops-s2.sqlite3`): another session may be running specs on the shared MySQL `goggles_test`. Never the full suite.
- The dev DB is a production copy: read-only checks only (runners that never write).
- Commits: one commit of the whole feature at the end (Task 3), by path, own hunks only (other sessions hold uncommitted work in `CHANGELOG.md`, `lib/version.rb` and docs), and only once the operator asks.

## Review Focus

1. A season (or meeting) whose ranks are all right: the script has the transaction lines and the meeting headers but no UPDATE, `updates_count` 0, and the operation's plan is empty (no apply offered). Test in Task 2.
2. One meeting holding an individual and a relay program, both with wrong ranks: UPDATEs grouped by program id ascending, each program's rows in the rule's order. Test in Task 2.
3. A season with two meetings, one with no wrong rank: both get a header, in meeting id order; the summary lists only the meeting with changes. Tests in Task 2 (script) and Task 3 (summary).
4. NULL stored ranks, on a valid and on an invalid row: both get an UPDATE (`was NULL`), and the check counts them. Test in Task 1 (parity) and Task 2 (line).
5. A disqualified row timed faster than the valid rows, and ties next to it: the valid rows' ranks ignore it (1, 1, 3). Test in Task 1 (parity).

---

### Task 1: `Recompute::WrongRanks`, shared by the check

**Files:**
- Create: `app/strategies/recompute/wrong_ranks.rb`
- Modify: `app/services/health/result_checks/ranks.rb` (`#wrong_rows` calls the new module; `valid_sql` moves with the query)
- Test: `spec/strategies/recompute/wrong_ranks_spec.rb` (new); `spec/services/health/checks/results_ranks_spec.rb`, `spec/services/health/checks/results_ranks_no_show_spec.rb` and `spec/services/data_fix/post_commit_checks_result_health_spec.rb` stay green unchanged

**Interfaces:**
- Produces: `Recompute::WrongRanks.call(season_id:, meeting_id: nil) -> Array<Hash>`. String keys: `'meeting_id'`, `'id'`, `'type'` (`'mir'` | `'mrr'`), `'meeting_program_id'`, `'current_rank'` (Integer, nil for NULL), `'expected'` (Integer), `'minutes'`, `'seconds'`, `'hundredths'` (Integers). Order: all `mir` rows, then all `mrr` rows, each by meeting id then id.
- Produces: `Recompute::WrongRanks::TABLES = { 'mir' => 'meeting_individual_results', 'mrr' => 'meeting_relay_results' }`.
- Uses `Health::ResultChecks::Base::PROGRAM_JOINS` for the joins (no copy of it).

- [ ] **Step 1: Write the failing parity spec** `spec/strategies/recompute/wrong_ranks_spec.rb`, using `health_individual_program(meeting)` and `health_add_mrr(meeting)` (`spec/support/health_spec_helpers.rb`), and the `mir(seconds, rank, **attributes)` helper of `spec/strategies/recompute/ranks_spec.rb` (one program of `meeting`). The seasons of factory meetings hold other factory data: always pass `meeting_id`, except in the season example, which compares ids only. Helper `expected_by_sql(rows)`: the `'expected'` of the row in `WrongRanks.call(season_id: meeting.season_id, meeting_id: meeting.id)`, else the row's stored rank (not returned = already right).

```ruby
it 'gives the ranks of Recompute::CompetitionRanking: ties, DSQ timed or not, out of race, timeless' do
  rows = [mir(30, 3), mir(30, 1), mir(31, 1), mir(25, 1, disqualified: true), mir(0, 4, disqualified: true),
          mir(28, 2, out_of_race: true), mir(0, 0), mir(35, 9)]
  expect(rows.to_h { |row| [row.id, expected_by_sql(row)] })
    .to eq(Recompute::CompetitionRanking.for_rows(rows.map(&:reload)).transform_keys(&:id))
end

it 'returns a NULL rank as wrong, on a valid and on an invalid row' do
  valid = mir(30, 1).tap { |row| row.update_columns(rank: nil) }
  dsq = mir(31, 1, disqualified: true).tap { |row| row.update_columns(rank: nil) }
  found = described_class.call(season_id: meeting.season_id, meeting_id: meeting.id).to_h { |row| [row['id'], row] }
  expect(found.values_at(valid.id, dsq.id).map { |row| row.values_at('current_rank', 'expected') }).to eq([[nil, 1], [nil, 0]])
end

it 'checks relay results with the same rule, after the individual ones' do
  wrong_mir = mir(30, 2)
  relay = health_add_mrr(meeting)
  relay.update_columns(minutes: 2, seconds: 0, hundredths: 0, rank: 5, disqualified: false, out_of_race: false)
  found = described_class.call(season_id: meeting.season_id, meeting_id: meeting.id)
  expect(found.map { |row| row.values_at('type', 'id', 'expected') }).to eq([['mir', wrong_mir.id, 1], ['mrr', relay.id, 1]])
end

it 'limits the rows to the meeting when meeting_id is given, else takes the whole season' do
  other = FactoryBot.create(:meeting, season: meeting.season)
  first_wrong = mir(30, 2)
  other_wrong = FactoryBot.create(:meeting_individual_result, meeting_program: health_individual_program(other),
                                                              minutes: 0, seconds: 30, hundredths: 0, rank: 2)
  expect(described_class.call(season_id: meeting.season_id, meeting_id: meeting.id).pluck('id')).to eq([first_wrong.id])
  expect(described_class.call(season_id: meeting.season_id).pluck('id')).to contain_exactly(first_wrong.id, other_wrong.id)
end

it 'returns nothing when every rank is right' do
  mir(30, 1)
  mir(31, 2)
  expect(described_class.call(season_id: meeting.season_id, meeting_id: meeting.id)).to eq([])
end
```

- [ ] **Step 2: Run it to make sure it fails**

Run: `source "$HOME/.rvm/scripts/rvm" && rvm use ruby-3.4.13@goggles7-rails8.1 && OPS_DATABASE_URL=sqlite3:tmp/ops-s2.sqlite3 bundle exec rspec spec/strategies/recompute/wrong_ranks_spec.rb`
Expected: FAIL with `uninitialized constant Recompute::WrongRanks`.

- [ ] **Step 3: Implement `Recompute::WrongRanks.call(season_id:, meeting_id: nil)`** in `app/strategies/recompute/wrong_ranks.rb`: the check's query (`Health::ResultChecks::Ranks#wrong_rows` and `#valid_sql` today), one per table, with the outer condition `ranked.current_rank IS NULL OR ranked.current_rank <> ranked.expected` (select the raw `r.rank` as `current_rank`, no COALESCE), selecting `r.minutes`, `r.seconds`, `r.hundredths` too. Run it through `GogglesDb::Meeting.connection.select_all` with `sanitize_sql_array` for the season/meeting condition, as `Base#select_all` / `#meeting_condition` do. Cast the numeric values with `to_i`, keeping a NULL `current_rank` as nil. Header comment: the rule, why it is SQL (one query per table per season), the parity spec that keeps it equal to `CompetitionRanking`, and both callers.

- [ ] **Step 4: Make `Health::ResultChecks::Ranks#wrong_rows` call it**: `rows` keeps building the same `Row`s and payloads from `Recompute::WrongRanks.call(season_id:, meeting_id:)`. Drop the now unused private methods; update the class comment (the query lives in `Recompute::WrongRanks`; a NULL rank counts as wrong).

- [ ] **Step 5: Run the new spec and the check specs**

Run: `OPS_DATABASE_URL=sqlite3:tmp/ops-s2.sqlite3 bundle exec rspec spec/strategies/recompute/wrong_ranks_spec.rb spec/services/health/checks/results_ranks_spec.rb spec/services/health/checks/results_ranks_no_show_spec.rb spec/services/data_fix/post_commit_checks_result_health_spec.rb spec/requests/data_fix/results_controller_rerank_spec.rb`
Expected: all green.

- [ ] **Step 6: Read-only check on the dev DB**: `bin/rails runner` printing, for seasons 192, 202 and 242, the row count and time of `Health::ResultChecks::Ranks.new(season_id:).rows.sum(&:count)`.
Expected: 2,571 / 27 / 11,672 rows (the counts of 2026-12-13), each under 2 s.

---

### Task 2: `Recompute::Ranks` from `WrongRanks`

**Files:**
- Modify: `app/strategies/recompute/ranks.rb`
- Modify: `app/services/maintenance/operations/ranks_recompute.rb` (console lines only, in this task)
- Test: `spec/strategies/recompute/ranks_spec.rb`, `spec/services/maintenance/operations/ranks_recompute_spec.rb`, `spec/tasks/recompute_rake_spec.rb`, `spec/tasks/recompute_parity_spec.rb` + `spec/support/rake_parity/baselines/recompute_ranks_meeting.txt` (recorded again)

**Interfaces:**
- Consumes: `Recompute::WrongRanks.call(season_id:, meeting_id: nil)` (Task 1).
- Produces (unchanged names): `Recompute::Ranks.new(season: nil, meeting: nil)`, `#call { |event, payload| }` yielding `:meeting` (String description) and `:meeting_done` (GogglesDb::Meeting) only, `#sql_log` (Array<String>), `#updates_by_meeting` (`{ Integer meeting id => Integer }`, every listed meeting, 0 included), `#updates_count`, `#meetings` (the single meeting, or the season's meetings having programs, distinct, ordered by id), `#season`, `#meeting`.
- Meeting description (console and SQL comment): `"Meeting #{index}/#{count}, ID #{id} '#{description}', MIRs: #{mirs}, MRRs: #{mrrs}, rank updates: #{updates}"`.

- [ ] **Step 1: Record today's UPDATE sets** (before any change; read-only runner): for meetings 18211 and 20148 and for season 202, `Recompute::Ranks.new(...).call.sql_log.grep(/\AUPDATE/)` reduced to `[table, id, new rank]` triples, saved as JSON under the session scratchpad (`/tmp/claude-1000/s/157828986161/scratchpad/ranks/before-*.json`).

- [ ] **Step 2: Update the specs to the new behaviour (failing)**
  - `ranks_spec.rb`: `update_line(row, rank, program_id: program.id)` appends `", was #{row.rank.nil? ? 'NULL' : row.rank}"` (the stored rank before the run). Existing cases keep their expected UPDATE lists. New examples:
    - `'writes no UPDATE when every rank is right'`: `updates_count` 0, `sql_log` = transaction start + season header + one meeting comment + transaction end.
    - `'groups the UPDATEs by program id, individual and relay programs alike'`: one individual and one relay program of one meeting with a wrong rank each; the UPDATEs come in program id order.
    - `'lists every meeting with programs of the season, by id, with its counts'`: two meetings, only the second with a wrong rank; the two comment lines in id order end with `rank updates: 0` and `rank updates: 1`; `updates_by_meeting` = `{ first.id => 0, second.id => 1 }`.
    - `'writes NULL ranks, saying was NULL'`.
    - `'yields :meeting and :meeting_done only'`.
    - `'leaves no wrong rank once its UPDATEs run'` (the design's end-to-end check): a program with ties, a timed DSQ and a swapped pair; run each `UPDATE` line of `sql_log` cut at its `;` with `ActiveRecord::Base.connection.execute` (never the transaction lines: the example runs inside the spec transaction); then `Recompute::WrongRanks.call(season_id: meeting.season_id, meeting_id: meeting.id)` is `[]`.
  - `recompute_rake_spec.rb`: the progress line becomes `"- #{description}\n"`, with `description` ending `", MIRs: 2, MRRs: 0, rank updates: 2"`, and no dot line.
  - `ranks_recompute_spec.rb`: unchanged expectations still hold (the plan's SQL equals `Recompute::Ranks...sql_log`).

- [ ] **Step 3: Run them to make sure they fail**

Run: `OPS_DATABASE_URL=sqlite3:tmp/ops-s2.sqlite3 bundle exec rspec spec/strategies/recompute/ranks_spec.rb spec/tasks/recompute_rake_spec.rb`
Expected: FAIL on the `was N` comments, the new descriptions and the dot line.

- [ ] **Step 4: Rewrite `Recompute::Ranks#call`** on `WrongRanks.call(season_id: season.id, meeting_id: meeting&.id)`:
  - wrong rows grouped by meeting, then by `meeting_program_id` ascending; inside a program the order of today (`#in_log_order`): rows with a positive expected rank by `[expected, id]`, then the rows set to 0 by id;
  - MIR / MRR counts per meeting from one grouped `COUNT(*) ... GROUP BY m.id` per table (same joins), not two counts per meeting;
  - the time in the comment: `GogglesDb::Timing.new(hundredths:, seconds:, minutes: minutes % 60, hours: 60 * (minutes / 60), days: 0).to_s`, the construction of `TimingManageable#to_timing`, so it equals `row.to_timing.to_s`;
  - drop `#rank_program` and the per-program loop; update the class comment (source of the rows, the order, the `was` comment, the events).
- [ ] **Step 5: Operation console**: `RanksRecompute#build_plan` prints `"- #{payload}"` on `:meeting` and nothing else (the `:program` and `:meeting_done` branches go); class comment: "one line per meeting".

- [ ] **Step 6: Run the specs**

Run: `OPS_DATABASE_URL=sqlite3:tmp/ops-s2.sqlite3 bundle exec rspec spec/strategies/recompute spec/services/maintenance/operations/ranks_recompute_spec.rb spec/tasks/recompute_rake_spec.rb`
Expected: all green.

- [ ] **Step 7: Record the parity baseline again** (the dots and comments changed on purpose):
Run: `RAKE_PARITY_RECORD=1 OPS_DATABASE_URL=sqlite3:tmp/ops-s2.sqlite3 bundle exec rspec spec/tasks/recompute_parity_spec.rb`, then without `RAKE_PARITY_RECORD`.
Expected: green; `git diff spec/support/rake_parity/baselines/recompute_ranks_meeting.txt` shows only the dots line gone, the `rank updates: N` suffix, the `, was N` comments and the program order. The UPDATE set (ids and new ranks) is unchanged. Add one line to the spec's comment: re-recorded for the SQL recompute (0.20.x).

- [ ] **Step 8: Compare with Step 1** (read-only runner): the new UPDATE triples of meetings 18211 and 20148 and of season 202 equal the saved ones as sets; print the time of each run.
Expected: equal sets; season 202 in under 5 s.

---

### Task 3: Summary, docs, version, verification

**Files:**
- Modify: `app/services/maintenance/operations/ranks_recompute.rb` (summary)
- Modify: `app/strategies/recompute/competition_ranking.rb` (header comment only)
- Modify: `docs/season_board.md` (Operations section: `ranks.recompute`), `docs/plans/results-sources-backlog.md` (O3, O5), `docs/plans/done/ranks-recompute-sql-design.md` (status: implemented), `CHANGELOG.md`, `lib/version.rb`
- Test: `spec/services/maintenance/operations/ranks_recompute_spec.rb`

**Interfaces:**
- Consumes: `Recompute::Ranks#meetings`, `#updates_by_meeting`, `#updates_count` (Task 2).
- Produces: plan summary `'meetings' => ranker.meetings.size`, `'updates' => ranker.updates_count`, `'updates_by_meeting'` = only the meetings with updates, by count descending then id, keys as strings.

- [ ] **Step 1: Write the failing example** in `ranks_recompute_spec.rb`: `'sums up a season: every meeting counted, only the meetings with changes listed, largest first'` (season with three meetings with programs: 0, 1 and 2 wrong ranks): `summary['meetings']` 3, `summary['updates']` 3, `summary['updates_by_meeting'].to_a` = `[[third.id.to_s, 2], [second.id.to_s, 1]]`. Also `'plans nothing to apply when every rank is right'`: `expect(plan).to be_empty` and `plan.write_statements_count` 0 (`Maintenance::Plan#empty?`).
- [ ] **Step 2: Run it to make sure it fails.** Run: `OPS_DATABASE_URL=sqlite3:tmp/ops-s2.sqlite3 bundle exec rspec spec/services/maintenance/operations/ranks_recompute_spec.rb`. Expected: FAIL on the summary.
- [ ] **Step 3: Build the summary in `RanksRecompute#build_plan`** as in Interfaces.
- [ ] **Step 4: Run it.** Same command. Expected: green.
- [ ] **Step 5: Docs.**
  - `competition_ranking.rb` header: the rule is implemented here (Phase 5, staged rows) and in SQL by `Recompute::WrongRanks` (Data health check and recompute), kept equal by `spec/strategies/recompute/wrong_ranks_spec.rb`.
  - `docs/season_board.md`: `ranks.recompute` reads the wrong ranks with the check's query, a season in seconds, one console line per meeting, `was N` in each UPDATE comment.
  - Backlog: O3 can run now (192: 2,571 UPDATEs, 202: 27); O5 is a review decision only.
  - Design: status implemented.
- [ ] **Step 6: CHANGELOG and version**: the next free patch at commit time (0.20.14 and 0.20.16 belong to uncommitted work of other sessions in this tree: currently 0.20.17). Entry: what was slow and why (season 182: 35 + 22 minutes; Riccione: 15 s, 13,763 queries, 0.5 s of database time), what it does now, the measured times of Task 2 Step 8 and Step 7 below, the `was N` comments, the console without dots, the shared query, and that seasons 192 and 202 can now be recomputed (242 waits for O5).
- [ ] **Step 7: Verification**
  - Run: `OPS_DATABASE_URL=sqlite3:tmp/ops-s2.sqlite3 bundle exec rspec spec/strategies/recompute spec/services/health spec/services/maintenance spec/tasks/recompute_rake_spec.rb spec/tasks/recompute_parity_spec.rb spec/services/data_fix/post_commit_checks_result_health_spec.rb spec/requests/data_fix/results_controller_rerank_spec.rb spec/requests/maintenance`. Expected: 0 failures.
  - Run: `bundle exec rubocop` on every changed Ruby file. Expected: no offenses.
  - Read-only runner: `Maintenance::Operations::RanksRecompute.new(season_id: 192).plan` (a plan never writes), printing the time, `summary['updates']` and the SQL size. Expected: 2,571 updates, about 280 KB, a few seconds.
- [ ] **Step 8: Commit** (only once the operator asks): stage the feature's files by path, plus only this feature's lines of `CHANGELOG.md` and `lib/version.rb` built on HEAD (`git update-index --cacheinfo`); never `crawler/crawler-status.json`. Message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

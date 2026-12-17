# Ranks recompute from SQL: design

Status: approved by the operator on 2026-12-13; implemented in 0.20.17 (plan: `docs/plans/done/ranks-recompute-sql-plan.md`). Size: a small change (one strategy rewritten, one SQL query shared, specs and docs).

## Intent

The operator wants to recompute the ranks of whole seasons (192 and 202 now, maybe 242 and 252 later) without a run that takes most of an hour, shows no progress and only tells the size of the change at the end.

Today `ranks.recompute` on a season (`Recompute::Ranks`) loads every result of the season as a full record, with its swimmer, team, city and category, program by program, to compare each stored rank with the rank its time gives. Measured:

- Season 182: 35 minutes for the dry run, 22 more for the apply (the apply plans again), 124 meetings, 5,706 UPDATEs, one 628 KB script.
- Meeting 20148 (Riccione, 368 programs): 15 s and 13,763 queries, of which about 0.5 s is database time. The rest is building records.

The Data health check `results.ranks` (`Health::ResultChecks::Ranks`) already expresses the same rule in SQL: a `RANK()` window over the valid results of each program, one query per table for a whole season, returning only the rows whose stored rank is wrong and their expected rank. Season 192: 0.42 s, 2,571 wrong rows in 60 meetings. Every season of the DB: 7.5 s, 36,612 wrong rows.

## Goals

- A season dry run and apply take seconds instead of tens of minutes; the apply may plan again, as it does today.
- The check and the fix compute the wrong rows with one shared query, so a fix can never leave findings of its own check behind, nor touch rows the check calls right.
- The SQL script stays as it is: one script per run, one transaction, one UPDATE per row whose rank changes, a comment line per meeting.
- The dry run tells, per meeting, how many ranks change, and each UPDATE line says what the rank was.

## Non-goals

- Deciding which seasons to recompute. Seasons 232 and 242 hold many valid rows with a different stored rank: in the 2025 Herbalife championships (meeting 19985) the stored ranks look like the official ones, counting results no longer in the program. That decision is backlog item O5.
- A progress bar or Cancel button: not needed for a run of seconds.
- Changing the rank rule, or Phase 5, which keeps ranking staged rows with `Recompute::CompetitionRanking`.

## Anti-goals

- A recompute that writes an UPDATE for a row whose rank is already right.
- A second, slightly different SQL rule next to the check's one.
- Any write outside the existing path. The strategy only builds the script. The operation's dry run, the `Drift::Gate`, the local apply and the Outbox stay as they are.

## Approaches

- **A. Recompute from the check's SQL (chosen by the operator, 2026-12-13).** The window-function query moves into a shared module used by the check and by `Recompute::Ranks`; the strategy turns the wrong rows into UPDATE lines. Seconds per season; the rule lives in Ruby (Phase 5) and in SQL (check and recompute), held together by a parity spec.
- B. Keep today's Ruby computation, read only the needed columns, and add a progress bar and Cancel to the run. One implementation of the rule, but minutes per season and more UI.
- C. Leave the tool as it is and run 192 and 202 (about 40 minutes per large season). Rejected: the operator chose A.

## Design

1. **Shared query, `Recompute::WrongRanks`** (new, `app/strategies/recompute/`). It takes a season id and an optional meeting id and returns, for both tables (`mir` / `mrr`), the rows whose stored rank differs from the expected one: meeting id, result id, type, program id, current rank, expected rank, and the time (minutes, seconds, hundredths). The rule is the check's one: valid = not disqualified, not out of race, a time above zero; expected = `RANK()` over the valid rows of the program by time, else 0. A NULL rank always counts as wrong: today's recompute writes it, and the DB holds none. `Health::ResultChecks::Ranks#wrong_rows` calls it; the check's findings and payload stay the same.
2. **`Recompute::Ranks`** keeps its interface (`new(season:, meeting:)`, `call` with progress events, `sql_log`, `updates_by_meeting`, `updates_count`, `meetings`) and builds the script from `WrongRanks`:
   - the meetings listed: every meeting with programs (one query), ordered by id, each with its MIR and MRR counts from one grouped count per table instead of two counts per meeting;
   - UPDATEs of a meeting grouped by program (program id order), and inside a program in the order of today: rank order (equal ranks by id), then the rows set to 0 (by id);
   - each UPDATE comment adds the old rank: `-- MPrg: 163640, 12'50"09, was 3`. The time keeps the format of `to_timing`.
   - progress events: `:meeting` (description, now with its update count) and `:meeting_done`; the per-program `:program` event goes away, so the console loses its dots.
3. **`Maintenance::Operations::RanksRecompute`**: unchanged but for the console lines (one per meeting, no dots). The summary keeps `updates_by_meeting`; the dry-run page lists the meetings with changes first. The SQL preview shows the UPDATE lines with the old rank.
4. **`recompute:ranks`** rake task: same text, minus the dots. Its parity baseline (`spec/support/rake_parity/baselines/recompute_ranks_meeting.txt`) is recorded again, and the change is said in the spec comment.
5. **Parity spec**: factory programs with ties, disqualified rows with and without a time, out-of-race rows, timeless rows and a NULL rank; `WrongRanks`' expected ranks must equal `CompetitionRanking.for_rows` on the same rows. The existing `Recompute::Ranks` specs keep their cases, with the new comment format.
6. **Docs and version**:
   - the `CompetitionRanking` header: no longer "the only implementation", and the parity spec named;
   - `docs/season_board.md`, Operations section, on the speed and the console;
   - the backlog plan: O3 can run, O5 is a matter of review only;
   - CHANGELOG and a version bump.

## Expected measures (to verify on the dev DB, read-only)

- Season 192: dry run in about a second, 2,571 UPDATEs, a script of about 280 KB.
- The new script of a meeting equals today's one in its UPDATE set (same ids, same new ranks; only the order of programs and the comments differ). Checked on meetings 18211 and 20148 and on season 202, comparing with `Recompute::Ranks` before the change.
- In a spec, running the script on factory data leaves the check with no rank finding for the meeting.

## Left to the builder

- The module and method names, and how the check's payload code reads the shared rows.
- Whether the meeting list comes from the same query or a separate one, as long as the script keeps a header for every meeting with programs.

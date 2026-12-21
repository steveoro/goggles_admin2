# International ranks (FINA / LEN) — design (backlog O7)

Approved by the operator on 2026-12-21. Ships as 0.20.43.

## Intent

The FINA and LEN master championships (season types MASFINA, MASLEN; World Aquatics keeps the FINA code) are
imported with the Italian swimmers' results only. Their ranks are the official places among every nation, so they
are not contiguous by design. Nothing may renumber them on its own any more. Wherever gaps are found, the operator is
told they are kept as they are, and that the only way to re-rank is the manual operation, which asks for an extra
confirmation on those seasons.

## Goals

- **Data-Fix Step 5** (`Import::Phase5Steps::ProgramRanks`, `RankAssigner`) never renumbers a program of a FINA/LEN
  source: a program whose printed ranks do not follow the times gets the new status `kept` (printed ranks staged),
  never `recomputed`. The events printed with heat or event positions (`"ranks": "heat" | "event"`) are not computed
  either (operator's call, from the design: international result lists print the official places).
- **Step 5 page of a FINA/LEN source:** a yellow alert at the top: only the Italian swimmers are imported, the ranks
  are the official places and are kept as printed (N programs with gaps); to re-rank, use "Recompute ranks" in
  Operations after the commit, which asks for a typed confirmation. The program cards with gaps carry a yellow `kept`
  note. The Phase 5 verdict gets an info line (`ranks_kept`), never a blocking one.
- **`/health` ranks check** (`Health::ResultChecks::Ranks`) on a FINA/LEN season: a meeting with only gaps becomes an
  **info** finding titled "kept as they are"; a disqualified, out-of-race or timeless result with a rank above 0
  stays an **error**, as today. The Fix button still offers the recompute (manual path).
- **Operations, "Recompute ranks"** (`Maintenance::Operations::RanksRecompute`) on a FINA/LEN season or on a meeting of
  one: a red warning at the top of the dry run, and Apply asks for the typed text `RERANK <FINA|LEN> <id>` (the id of
  the target: the season id for a season run, the meeting id for a meeting run).
- **Terminal `recompute:ranks`** on the same targets: prints the same warning after the dry run and asks for the same
  text; any other answer writes nothing (both `simulate` modes).
- **A result added from a goggles_main issue report** (`APIIssuesController#new_result_rank`) on a FINA/LEN meeting
  gets rank 0 instead of a rank computed among the Italian swimmers, and the flash asks the operator to set the
  official place by hand.

## Non-goals

- Rank 0 for disqualified, out-of-race and timeless rows stays the rule on FINA/LEN too: it is not renumbering.
- No change for FIN, CSI, UISP seasons: their texts, findings, rake output (parity baselines) stay identical.
- No stored setting listing the federations: the two codes are a constant.

## Anti-goals

- A FINA/LEN rank renumbered without the operator typing the confirmation.
- A warning that blocks a FINA/LEN commit: gaps are expected there.

## Approaches

1. **One shared helper with the two federation codes** (`Recompute::International`), read by every place that
   ranks. Picked: one rule, one place; the season is always at hand (pipeline path, finding season, operation target).
2. An ops setting listing the federations without re-ranking: configurable, but nothing asks for it and every reader
   would depend on the ops DB.
3. A per-meeting flag stored in the Phase 1 file: covers Data-Fix only, not `/health` nor the operation.

## Decided

- Federation codes `FINA`, `LEN` (`GogglesDb::FederationType#code` through the season type).
- `/health`: info line for gaps (operator's pick), error kept for ranked invalid rows.
- Typed confirmation, reusing `Maintenance::Confirmation` (`:typed`, as the meeting purge).

## Left to the builder

- The exact wording of the texts (en + it), the `_meta.ranks` additions (`kept` list and count, status `kept` in
  `programs`; an older block reads as stale and asks for a Step 5 rebuild, which is right), the verdict version bump.
- A meeting with both ranked invalid rows and gaps stays one error finding; its recompute (typed) renumbers both. A
  recompute limited to the rank-0 rows is not built.
- The 9 FINA/LEN findings already ignored stay ignored (`Health::FindingSync` keeps ignored rows).

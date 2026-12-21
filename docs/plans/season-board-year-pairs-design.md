# Season board by year pair — design (backlog S1-S6)

Approved by the operator on 2026-12-21 (approach 1 below, with the shared championship-year rule as it is; builder
check done, its seven questions settled below as my calls).

## Intent

The season board shows only the latest FIN season, so working on any other season (completing a past one, or watching
a FINA / LEN championship) means piecing together Sources, Data-Fix and the DB by hand. The operator wants one calendar
per sporting year pair ("2025/2026", "2026/2027", ...) on the board itself, gathering the meetings of every season of
that pair, whatever the federation, each with a short badge of its federation. From now on the work focuses on FIN,
FINA and LEN; the pairs must still work for the older championship types (CSI, UISP).

## The year pair (operator's rule)

A pair holds the seasons collected for a GoggleCup year: the seasons whose **championship year** is Year1
(`GogglesDb::Season.for_championship_year(year)`, the same formula as `goggles_db_base_year()` and the best-result
views: a season starting September-December counts in its start year, June-August in its end year, January-May in the
year before). That is the second half of Year1 to the first half of Year2: typically one FIN, at most one FINA and one
LEN season. Pair "2026/2027" = championship year 2026 = FIN 262 + LEN 253 (Aug 2026).

What the corpus shows (no fix in this round, data health is postponed):

- 2023/2024 holds two FINA seasons (224 Fukuoka, Aug 2023; 234 Doha, Feb 2024): both are listed.
- A June start counts in its end year: LEN 233 (Belgrade, 26 Jun 2024) is in 2024/2025, FINA 264 (26 Jun 2027) in
  2027/2028.

The operator's own pivot is the end of the Italian Master Championship finals (Riccione, usually late June): what
happens after them belongs to the next year, for scores and cups. The shared rule pivots on the start month instead, and
agrees with the finals pivot on every FINA / LEN season except a June start before the finals end: FINA 2004 (1-13 Jun)
and FINA 2012 (3-17 Jun) would be the earlier year, LEN Belgrade 2024 began during the 2024 finals, and FINA 2027
depends on the 2027 finals dates, not published yet. **Operator's decision (2026-12-21): the board keeps the shared rule
as it is**: one definition across the framework, and it places a season before FIN publishes the finals dates; an exact
finals pivot would be a goggles_db change, for every app at once.
- Season 184 ("FINA 2019 (Gwangju)") carries the dates of LEN 213 (Rome, Aug 2022), so it falls in 2022/2023.

## Goals

- **Pair selector** in the board header: every pair holding a season, newest first, the current pair marked. The
  **current pair** is the pair of the board's FIN season (`SeasonBoard::Builder.latest_season`, today 2026/2027). A
  later pair holding only a FINA or LEN season (2027/2028: FINA 264) is listed too, above it and not marked current,
  so a summer championship can be followed before the next FIN season exists. Every pair holding a season is listed
  (season 184 included, in 2022/2023 by its dates, with no warning: the header shows each season's dates). The choice is remembered in an ops setting (`season_board.year`, like
  `sources.season_id`); without the ops DB the board opens on the current pair.
- **One calendar per pair**: the rows of every season of the pair in date order, each with a **federation badge** (FIN,
  FINA, LEN, CSI, UISP), one colour per season type, legible in both themes. The header names the seasons of the pair
  (badge, id, description, dates) and counts the rows per status (every row of the pair). Rows are in date order
  (a meeting's date, else its calendar date, else its season's start date for a season-itself row); the sources
  matched to no row are listed under the dated rows, as the board lists its unmatched sources today.
- **Rows of the board's FIN season**: exactly today's rows (FIN watch snapshot, adopted links, removed rows, orphans,
  off-board sources), states, actions and automation. They keep their state badge and the state filter; for the
  pair's counts and the status filter each state maps to a status: `cancelled` → *cancelled*; `committed_with_results`
  → *in*; `sql_pending`, `prepare_failed`, `needs_review`, `ready_to_commit`, `in_review`, `results_ready`,
  `structure_ready`, `manifest_pending` → *pending*; every other state → *missing*, or *upcoming* when the row's date
  is after today.
- **Rows of any other season** (a past FIN season, every FINA / LEN / CSI / UISP season):
  - a FIN, CSI or UISP season: one row per local calendar row of the season (past FIN seasons have one per meeting,
    imported from FIN's own calendar files), plus its DB meetings without a calendar row, plus its sources on disk
    (`results.new/<season_id>`, its result PDFs) matched to neither; a season with none of them shows no row;
  - a FINA or LEN season: one row per DB meeting; with no meeting, one row for the season itself (status *missing*),
    plus its sources on disk matched to no meeting;
  - **status**: *in* (the meeting has results in the DB and nothing waits for it), *missing* (a calendar row without
    a meeting, a meeting without results, a FINA / LEN season without a meeting), *pending* (a source of the row waits
    in `results.new` or in Data-Fix, with the board's pipeline detail: prepared, needs review, ready to commit,
    prepare failed), *cancelled* (calendar or meeting flagged cancelled; never *missing*), *upcoming* (dated after
    today with nothing in the DB: FINA 264 today);
  - **a source joins a row only through a stored link**: the FIN id read from the file, as today, else the meeting id
    its Phase 1 resolved (`phase1.json`, written by the prepare); otherwise it is a row of its own (*pending*, listed
    under the dated rows). So a FINA / LEN source shows on its own until its prepare resolves the meeting, then on the
    meeting row;
  - **row identity**: the season id plus the calendar id, the meeting id or the source base (a season-itself row: the
    season id alone). The operator's actions on these rows act on a source and are keyed by its base, as a non-FIN
    source prepared from Sources is today (`Scheduler.prepare!` without a FIN id); an action names the row's season
    and refuses a row that is not on that season's board;
  - **actions**, operator clicks only, with today's guards (`Drift::Gate`, `DataFix::Guards`): extract a result PDF,
    prepare a source, open it in Data-Fix, open the season in Sources. No crawl button: the past calendar rows carry
    FIN's generic events page as their results link (120 of 122 in 2025/2026), and a FINA / LEN results crawler does
    not exist; crawls of other seasons stay on the Sources page, as today.
- **Automation**: unchanged, on the board's FIN season only. Nothing automatic touches another season, FINA and LEN
  included: their source is a file the operator builds or crawls by hand (no FINA / LEN crawler), and he prepares it
  with the row's button. The dashboard, the inbox and the health scope stay on the board's FIN season.
- **Done when**: the 2025/2026 pair lists FIN 252 (122 calendar rows + 2 meetings without one) and FINA 244 (Singapore,
  *in*) in date order, with counts matching the DB and the disk; 2023/2024 lists FIN 232, LEN 223 and FINA 224 / 234
  (*missing*); 2026/2027 opens by default and shows today's board plus the LEN 253 row (*missing*); 2027/2028 shows
  the FINA 264 row (*upcoming*).

## Non-goals

- The *to fix* status (open health findings, `compare_db` differences, PDF reports with errors) and the deep scan
  (backlog S2): they come back together, with the data-health work.
- The FICR / Go&Swim watchers on past pairs (backlog S5).
- Crawl automation for any season other than the board's FIN season; a FINA / LEN results crawler (no reliable source
  for past events, operator 2026-12-21).
- Reading FIN's calendar files of past seasons (`calendar.done/<season>`) to add FIN ids and links: the DB calendars
  are the base.
- Fixing season data (season 184's dates).

## Anti-goals

- A job of the automation (planner, re-checks, FIN watcher, external watchers, PDF extract planner) acting on a season
  other than the board's FIN season.
- The current pair slower or different from today's board (the dashboard, the inbox and the health scope keep reading
  the board's FIN season).
- A meeting tied to a calendar row by a guess: rows join only through the links already stored (`calendars.meeting_id`,
  the FIN id), as today.

## Constraints

Local-only app; Bootstrap 5.3 native markup, colours from Bootstrap / `--ga-*` variables (both themes); every string in
`en` and `it`; the board stays one page (`/season_board`, no new navigation item); ops DB access through
`Ops.safely`; the automation boundary guard specs stay green; a past FIN season builds live with the same indexes as
today (`DbIndex`, `DiskIndex`, `PipelineIndex`, per season), its summary stored per season (`season_board:<id>`).

## Approaches

1. **Year-pair selector on the board, rows built live** (picked by the operator, 2026-12-21). One page and one kind of
   row; the board's builder must stop assuming one FIN season.
2. A separate workspace page per pair, read from a saved scan: the automation can never be affected, but two pages with
   overlapping rows, and the scan pays off only with the *to fix* status, postponed.
3. The board's selector, with past pairs read from a saved scan: one page, two data paths that can drift apart.

## Decided

- Operator: approach 1; the pair is the shared championship year, kept as it is (June cases above); no crawl automation
  for FINA / LEN seasons other than the current one; the design approved with the calls below.
- My calls: the current pair is the pair of the board's FIN season; a later pair holding only a FINA / LEN season is
  selectable; **no automation for FINA / LEN in this round** (proposed earlier as prepare-only automation for the
  current FINA / LEN season: dropped, because a FINA / LEN source is one hand-built file a year that the operator
  prepares himself, while the automation would need the planner, the inbox and the boundary guards to become
  season-aware); no crawl button on rows of other seasons; the fifth status *upcoming*; the state → status mapping;
  sources joined through stored links only, Phase 1's meeting id included; the pair choice is an ops setting; badge
  colours per season type are admin2's own (no colour mapping exists in goggles_db or goggles_main).

## Left to the builder

Where the status filter sits next to the state filter and how both are remembered (`season_board_filters` cookie);
the exact badge colours; how the board summary snapshot is split per season; whether a row of another season is
resolved through `StateResolver` (fed from its calendar and meeting) or by a resolver of its own; the wording of the
refusals; the Sources deep link of a row.

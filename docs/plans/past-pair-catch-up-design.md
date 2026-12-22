# Catch-up of a year pair's waiting sources — design

Approved by the operator on 2026-12-22 (approach 1 below, crawls first); builder check done the same day, its four
questions settled below as my calls.

## Intent

Season 2023-24 (232) has 60 meetings from February to June 2024 and only 18 of them have results in the DB: the FIN
crawls of the other 42 have waited in `results.new/232` since 2024 (54 files, layoutType 2, 50 with result rows, none
ever prepared), and its 65 result PDFs in `pdfs/232` were never read. Smaller gaps of the same kind: 2022-23 (8
meetings without results, 11 files waiting), 2021-22 (6, 1), 2024-25 (5, 7), 2018-19 (5, 0), 2020-21 (2, 0), 2019-20
(1, 0) (counts of 2026-12-22).

The board by year pair (0.20.48) already lists these rows (the 2023/2024 pair: 42 *missing*, 54 *pending*) and offers
**Prepare** and **Open in Data-Fix** per row, but one row at a time, and nothing keeps the prepared sources moving: the
board's planner runs on the board's FIN season only. The operator wants one button on the board that brings the
waiting sources of the selected pair up to review, and the dashboard to keep the overview.

## What shapes it

- **Staged sources block each other in Phase 5, across seasons too.** The staging key is session, event, category,
  gender and swimmer (`Phase5Populator#build_program_key`), without the meeting or the season, and every
  `data_import_*` table has a unique index on it: when two sources (of any season) have the same swimmer in the same
  event, the first source staged holds the row and the second records a collision (its Phase 5 waits). After the first
  source's commit, the planner rebuilds the second's Phase 5 (`collision_cleared?`). 54 sources of 2023-24 staged for
  weeks would hold up the board season's new meetings behind them.
- **A commit makes the sources prepared before it stale.** A source whose phases 2-3 plan new teams or swimmers gets the
  stale reason `db_changed` after any commit (`Pipeline#db_stale?`): it leaves *ready to commit* until its matches are
  refreshed (`refresh_new_entities!`), which is what keeps a second commit from creating the same swimmer twice. The
  planner refreshes them; on a past season nothing does (opening steps 2-3 does it by hand).
- **The planner cannot simply be pointed at a past season.** `PipelinePlanner` works on the rows of `Builder`, built
  from the FIN watch snapshot of the current calendar; a past season's rows come from `SeasonRows` (0.20.48), where a
  waiting file is a row of its own until Phase 1 ties it to its meeting.
- **The dashboard lists *Ready to commit* and *Needs review* for the board's season only** (`Inbox::Sources::PipelineRows`
  on the board summary).

So a one-time "prepare all" would leave a good share of the sources blocked or stale after the first commits. The
button runs a **pass**: the planner's rules, applied once per press, to the waiting sources of the selected pair.

## The button

The header of the board, for the selected pair. Today's **Prepare all** (a planner pass on the board's FIN season,
disabled while `auto_prepare` is off) becomes this button; on a past pair it is enabled by the pair's own work only.

```
2023/2024   [Prepare all: 54 to prepare · 4 PDFs to read]
            12 ready to commit · 3 need review · 6 wait for an earlier commit · next to commit: 10 Feb, Lombardia
```

One press, for every season of the selected pair:

- **The board's own FIN season** (current pair only): today's behaviour, a planner pass (`PipelinePlannerJob`), under
  the automation switches as today.
- **Every other season of the pair** (all seasons of a past pair; the FINA / LEN seasons of the current pair): one
  catch-up pass, an operator action (origin `operator`), not gated by the automation switches:
  1. **Read a PDF** for a meeting of the season without results in the DB and without a waiting source holding results
     (the source rule of the board: the FIN crawl when it holds results, the PDF otherwise). A PDF belongs to a meeting
     by the crawler's file naming (date and name, `<date>-<name>-res.pdf` next to `<date>-<name>.json`); a PDF the pass
     cannot place is left alone (Sources › PDFs reads it by hand). A PDF read by the pass is prepared when its
     extraction ends, without another press.
  2. **Prepare up to step 4** (phases 1-4, `DataFixPrepareJob` `up_to: 4`: review files only, no staging rows) each
     waiting source holding results never prepared, or failed with its file changed since. Right after Phase 1, a
     source whose meeting already has results stops there: it is a re-import, done one at a time by hand (operator
     guide); its row says *already in the DB* and it leaves the counts. A waiting file without results is never
     prepared: when the pass reads the PDF of its meeting, it is handed over as on the board (`ResultsHandover`),
     otherwise left alone.
  3. **Stage the next one.** Only the next source to commit of the pair (the oldest meeting ready up to step 4) gets
     its Phase 5, after the planner's rules for it (new entities behind a commit → `refresh_new_entities`; stale or
     outdated verdicts → `rebuild_stale`; a Phase 5 collision whose other source is committed → `rebuild_stale` with
     phase 5). At most one source of the pair holds staging rows at a time; the others are refreshed at their turn (or
     when the operator opens their steps 2-3, as today). **The staging waits while the board's FIN season has sources
     in progress** (a board row *results ready*, *in review*, *needs review* or *ready to commit*; a *prepare failed*
     one does not hold it): the current season's sources stage and commit first, so a past source never holds a row
     one of them needs (operator's rule, 2026-12-22). Steps 1-2 are not gated: they hold no staging rows.
- Skipped always, as the planner skips them: a source holding an edited phase (the row's own **Prepare** is the opt-in),
  a held source (`pipeline_sources.auto_prepare` false), a busy source (queued, running, leased, commit pending).
- Queued in meeting date order, behind the board season's work and behind any commit (lower priority than the
  planner's prepares). After the staged source's commit, the next press stages the next one.
- **Enabled** when the selected pair has something the pass would queue; otherwise disabled with its reason (nothing
  to do; a pass already queued; ops DB not available; only a staging left, waiting for the current season's N sources
  in progress). On the current pair the FIN part keeps today's rule (enabled
  while `auto_prepare` is on, no counts: the planner has no dry run); the counts are the catch-up's. It never commits and never pushes (`automation_boundary_spec`).

## The rows

On a past pair, a waiting source shows its Data-Fix stage with the matching link: *being prepared*, *ready up to step
4, staged at its turn* (Review), *ready to commit* (Commit), *needs review at step N* (Review), *waits for an earlier
commit* (Phase 5 collision), *prepare failed* (Retry), *already in the DB* (Open in Data-Fix). Once Phase 1 has run, the source joins its calendar row through
Phase 1's meeting id (the 0.20.48 join rule), so the double listing (a *missing* calendar row plus a *pending* file for
the same meeting) disappears as the pass goes.

**Commit order:** oldest meeting first, so later meetings reuse the swimmers and teams the earlier commits created and
the collisions clear in order; the header names the next one to commit.

## The dashboard

One "Needs you" item per pair with waiting sources outside the board's FIN season ("2023/2024: 54 waiting · 12 ready
to commit · 3 need review"), linking to the board with that pair selected. No button on the dashboard, no item per
source. Computed from the disk and the ops DB only (no query on the goggles DB at each dashboard render). The idle
"Resume step N" items of `Inbox::Sources::DataFixSessions` are left out for the sources a pair item counts.

## Approaches

1. **A pass per press** (picked): the planner's per-source rules on the selected pair, operator click only; pressing
   again continues after commits.
2. **A one-time "prepare all"**: simpler, but most sources end blocked by a collision or stale after the first commits,
   to fix one by one in Data-Fix.
3. **The planner running by itself on the selected past pair**: fewest clicks, but automation on a past season, ruled
   out in 0.20.48.

## Decided

- Operator (2026-12-22): the button on the season board, its state given by the seasons of the selected pair; the
  dashboard as the overview; the pass of approach 1; **crawls first** (the board's source rule; `compare_db` can check
  any meeting against its PDF afterwards); every season of the pair, the current one included (on the board's FIN
  season the button is today's planner pass); nothing runs by itself after a commit on a past pair; (later the same
  day) no past source is staged while the current season has sources in progress.
- My calls: today's **Prepare all** becomes the button (one button, its counts in the label); the catch-up jobs run
  behind the planner's; a PDF read by the pass is prepared without another press; a source of a meeting with results
  stops after Phase 1; edited, held and busy sources are skipped; the dashboard item reads disk and ops facts only.
- Builder check (2026-12-22), settled as my calls:
  1. Staging across seasons: phases 1-4 for every waiting source, Phase 5 only for the next to commit of the pair
     (one source holds staging rows at a time), so the board season never waits behind a past one and a commit makes
     only the next source's refresh necessary. The other ways: accept the blocking (the board season held up for
     weeks), never stage a past source that would collide (the same wait, hidden), or the meeting in the staging key
     (a goggles_db change of the index and of every consumer: later, if ever).
  2. The idle-session items are left out for the sources a pair item counts (one item per pair, not 54 after 3 days).
  3. The current pair's FIN part keeps today's rule and shows no counts.
  4. Waiting files without results: never prepared by the pass; handed over when the PDF of their meeting is read.

## Non-goals

The *to fix* status and the deep scan (S2), the external watchers on past pairs (S5), reading every PDF first, any
re-import of a meeting that has results, automation on past seasons, the import of 2023-24 itself (the operator's
reviews and commits).

## Left to the builder

The names and the wording; how the planner's per-source rules are shared with the pass (shared, not copied); how the
PDF-to-meeting match handles accents and punctuation in names; how a PDF's prepare follows its extraction; how the
counts of a pair are computed without slowing the board; the job that runs the pass (the click returns at once).

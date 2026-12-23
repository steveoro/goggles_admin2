# Data-Fix Phases: Complete Implementation Guide

**Version**: 2.0  
**Last Updated**: 2025-11-10

This document provides a complete overview of all 6 phases in the Data-Fix pipeline.

---

## Overview: The 6-Phase Pipeline

Each phase builds on the previous, creating a dependency chain that ensures all entity IDs are resolved before commit:

```
Phase 1: Meeting → phase1.json (meeting_id, session_ids)
    ↓
Phase 2: Teams → phase2.json (team_id, team_affiliation_id)
    ↓
Phase 3: Swimmers → phase3.json (swimmer_id, badge_id, category_type_id)
    ↓
Phase 4: Events → phase4.json (event_type_id, meeting_event_id)
    ↓
Phase 5: Results → data_import_* DB tables (all IDs linked)
    ↓
Phase 6: Commit → Production DB + SQL log
```

**Key Principle**: "Solve Early, Commit Later" - All matching and calculations happen during phase building, not at commit time.

### Structure-only (result-free) sources

Sources without any result rows — typically manifest-extracted files carrying
`_meta.meeting_only: true`, empty `teams`/`swimmers` arrays, and `events` with
empty `results` — follow a shortened chain:

```
Phase 1: Meeting → phase1.json (must be valid: meeting + ≥1 session)
    ↓ (phases 2-5 optional)
Phase 6: Commit → Production DB + SQL log
```

- Step 2 accepts `teams: []` without rebuilding; Steps 3/4 render empty lists.
- Step 5 detects the result-free source and shows a **"Commit meeting structure"**
  button instead of the results commit. It is disabled while the structure is
  invalid; the blocking errors are listed in a banner.
- Phase 6 requires only `phase1.json` and runs `Import::StructureValidator`
  before committing. Events are optional and may be committed when resolvable;
  an event that cannot resolve its `event_type_id` still fails the commit.
- When `_meta.meeting_only` is set and a **new** meeting is created, Phase 6
  writes `manifest: true` into the Phase 1 data so the committed `Meeting` row
  is flagged as manifest-only. Existing meetings keep their current flag.

This enables a two-pass workflow: create the meeting structure from the
manifest first, then run a second data-fix pass on the published-results
source. On the second pass Phase 1 preselects the existing meeting and loads
its sessions automatically (FIN event id stored in `calendars.results_code` at
the first commit, see Phase 1), so `meeting_session` ids resolve and duplicate
sessions are not created; the operator only has to check Step 1. If no FIN id
is available the meeting can still be picked and its sessions rescanned by
hand. Phases 2-5 then add teams, swimmers, badges, events, programs, results
and laps against the existing structure.

When the results LT2 `<base>.json` arrives after the manifest, the manifest
LT4 copy (`<base>-lt4.json`) is superseded by the LT4 rebuilt from the results
(see AGENTS.md, *DataFix V2 canonical source handling*, exception 2).
The whole weekly flow is driven from the Season board (`docs/season_board.md`).

### Runner, verdicts and the commit job (phase 09)

The review actions no longer orchestrate the builds themselves: `DataFix::Pipeline` (see TECHNICAL.md, *Pipeline
runner*) builds each phase through one recipe, stamps it, checks it and stores a verdict.

- **Stepper.** Each step tab shows the phase verdict and its issue count: *clean*, *needs review*, *blocked* (the
  commit would fail), *stale* (an earlier step changed after the build), *build failed*, *not built*. The active step
  shows a banner when it is stale (with a Rebuild button, see *Review pages* below), and a note when it holds edits
  ("edited (pre-existing)" for the files that existed before this release).
- **Operator edits win.** Every save marks its phase as edited (`_meta.operator_edit`); an automatic rebuild never
  rewrites or deletes an edited phase. Only the operator's rebuilds (the step menu's rescan, or the stale banner with
  force), both with a confirmation, rebuild an edited phase.
- **Stale steps.** A Phase 4 event edit makes Phase 5 stale. Opening Step 5 then rebuilds it by itself when it holds
  no edits or fixes (each saved reconciliation choice is an edit; the rebuild keeps the reconciliation switches and
  choices); otherwise the step asks first (Rebuild button).
- **Source changed under edits.** When the category normalization or a manifest supersede would delete phase files
  holding edits, nothing is deleted: the step header shows "the source file changed under your edits" with a
  "Rebuild (discard edits)" button (POST, with a confirmation; `.orig` backups are kept).
- **Review filter.** Saving a team or swimmer card confirms it (`confirmed: true`), so it leaves the "review" filter.
  Gender-guessed swimmers are now in the filter (the 89.9 % value no longer hides them). The rules are in
  `DataFix::ReviewRules`; confidently-new teams and swimmers do not send a step to review, they are listed by the
  commit summary.
- **Commit summary.** Step 5 links to `GET data_fix/commit_summary`: how the meeting was matched, existing / new
  counts per entity, the new teams and swimmers, active purge deletions, team scores, a fresh preflight
  (`Import::CommitPreflight`) and one Commit button. Step 5 keeps its own Commit button (same POST).
- **Commit job.** The Commit click creates a queued `Ops::CommitReport` and enqueues `DataFixCommitJob` on the
  `pipeline` worker; the report page (`GET data_fix/commit_reports/:id`) refreshes until the job ends and can be
  reopened from its URL. It links the Outbox script and shows the season checks of the triggered health runs.
  "Committed, archiving failed" keeps its own state and its "Retry archiving" button. Without the ops DB the commit
  is refused with the `bin/rails ops:prepare` notice.

### Review pages (phase 12)

Every step is a native Bootstrap 5 page (light and dark themes) driven by Stimulus controllers only: no inline
handler, no inline script, no `window.DataFix` global (the card controllers `meeting_card`, `session_card`,
`team_card`, `swimmer_card`, `event_card`, plus `verify_team`, share the DOM helpers of
`app/javascript/lib/form_fields.js`).

- **Page header and stepper.** Each step opens with the page header (title, source name, "Sources" (back to the Sources Results tab) and the next
  step) and the stepper (`DataFix::StepperComponent`, `#data-fix-stepper`): one tab per phase with its verdict pill
  and issue count, the "being prepared" state (spinner, run progress) while a prepare job holds the lease, the crawl
  retry banner, and the active step's menu with "Rebuild this phase from the source" (its confirmation names the
  edits it discards, e.g. "team saved ×3"). Below the md breakpoint the inactive tabs show only their number.
- **Stale banner.** A stale step says which input changed and offers **Rebuild**: `POST data_fix/rebuild_phase`
  (`phase=N`), one click for an unedited phase; an edited one asks first and passes `force=1` (the action refuses an
  edited phase without it). Step 4 shows it when the Step 1 sessions changed; Step 5 keeps its automatic rebuild
  (unedited, no fixes; the reconciliation choices survive the rebuild), so its banner appears only when it holds edits
  or is result-free. A swimmer's gender or category saved in Step 3 after Step 5 was built makes Step 5 stale
  ("Step 3 (swimmer genders and categories)"): the gender decides the program of the swimmer's results, which only a
  rebuild changes (the Step 3 save carries ids, keys and badges to the staged rows, nothing else).
- **Needs you only.** Steps 2 and 3 open on the "Needs you" filter (`filter_state=review`) when no filter is
  remembered; an explicit "Unfiltered" (`filter_state=none`) wins and is remembered in the per-file cookie. Steps 1
  and 4 have a "Needs you only" switch (`issues_only=1|0`), on by default when a card needs the operator (Step 1
  always keeps the meeting card: its id feeds "rescan sessions"). Step 5 keeps its issue filter, on by default.
- **Next / previous issue.** The toolbar under the stepper (`#data-fix-issue-nav`) jumps between the cards needing
  the operator (markers `data-issue`, from `DataFix::IssueMarkers`: the verdict issues for Steps 1 and 4,
  `DataFix::ReviewRules` for Steps 2-3, the issue programs for Step 5): it scrolls to the card, expands it and
  focuses it; past the page it opens the previous / next page holding an issue on that card (anchor). Keys `j` / `k`
  (ignored while typing in a field).
- **Saved in place (Steps 2 and 3).** A team or swimmer card is saved without a page reload: the update answers a
  Turbo stream replacing the card (its key-based frame, same position), the stepper (fresh verdicts) and the toasts;
  Step 2 also replaces the team ranking card. The phase file is the one a full-page save writes, and the edit marker
  is stamped the same way. The swimmer cards a team save cascades to are on Step 3 and show the new badges when it
  opens. Deletes and additions keep the full-page redirect.
- **Verify all (Step 5).** Matches every new staged result having exactly one identical existing result (same event,
  category, team and timing; never a merge target) and reports the counts: matched, possible duplicates left to
  review, without a match. It never commits. Like every action that changes which DB rows the staged results carry
  (the Correction / Purge switches, an action or lap-merge choice, the bulk buttons, Verify, "Fix with this"), it checks
  the ranks of every program again (see *Ranks* in Phase 5).

### Unattended preparation (phase 10)

`DataFixPrepareJob` (queue `pipeline`, priority 10: a queued commit, priority 0, runs first) runs
`DataFix::Pipeline#prepare!` on one source without an operator: it builds the missing and stale steps (1-5, or only
Phase 1 for a result-free source), computes the verdicts and stores the stage, so the Season board and the dashboard
inbox show **Ready to commit** or **Needs review at step N** without a click (see `docs/season_board.md`, *Pipeline
automation*). It never commits and never pushes: the Phase 6 commit stays the operator's click on the commit summary,
the push a click in the Outbox (`spec/automation_boundary_spec.rb` checks that no job, planner or inbox source names
the commit or push entry points).

- **Who queues it.** `SeasonBoard::PipelinePlanner` (origin `auto`: results ready, structure / header ready, stale or
  outdated verdicts, new-entity matches behind a commit, a phase 5 collision cleared by the other source's commit, a
  failed source whose file changed) and the board's **Prepare** / **Retry** buttons (origin `operator`), always through
  `SeasonBoard::Scheduler.prepare!`, which writes the queued `Ops::PipelineRun` and refuses a busy source.
- **Edits win.** An automatic run refuses a source holding ANY edited phase (`Pipeline#any_edited?`, pre-0.10.88 files
  adopted as edited included); `prepare!` never rebuilds an edited phase, and an automatic build never lets the
  harmonizer write an edited phase 2. An edited phase file is byte-identical after any prepare run.
- **Lease.** The whole run holds the `pipeline_sources` lease as `job:<job id>` (`Pipeline#hold_lease!`, TTL = the
  20-minute soft deadline + 5 minutes); the review pages show "being prepared" and the edit actions are refused meanwhile.
- **Outcome.** `pipeline_runs` row `done` / `failed` (stage `failed` + `failed_source_sha256`: re-queued only after the
  source changes) / `refused` (automation off, ops DB missing, red DB sync, source gone, commit pending, edits, lease) /
  `yielded` (a commit was queued between two steps); deadline exceeded = `failed: deadline`; source changed during the
  run = the verdicts are recomputed (stale). Events `pipeline.prepare_done|failed|refused`.
- **Source resolution.** An automatic run computes the working copy without side effects, takes the lease and checks the
  edits first; on a source that already has phase files it never runs the rewriting branches of
  `SourceResolver#resolve_working_source_path` (LT2 payload under `-lt4`, manifest supersede, category normalization):
  it is refused `source_needs_review`. `Pipeline#invalidate!` deletes nothing (even forced) while another owner holds
  the lease.
- **Boundary.** No remote write; the only API call reachable is the light, read-only `tools/db_fingerprint` GET of
  `Drift::Gate` (through `DataFix::Guards`). Automatic paths fail closed on unreadable ops data.
- **Switches.** `DataFix::Automation` (`automation.enabled`, `automation.auto_prepare`, `automation.auto_extract`;
  `ADMIN2_AUTOMATION=0` forces them off): checked by the planner before every enqueue and by the job at start for an
  automatic run. A row hold (`pipeline_sources.auto_prepare = false`) stops the automatic preparation of one source.

---

## Phase 1: Meeting & Sessions

**Status**: ✅ Complete  
**Purpose**: Import meeting metadata, sessions, venues, cities  
**Solver**: `app/strategies/import/solvers/phase1_solver.rb`

### What It Does
- Creates or matches Meeting record
- Creates or matches MeetingSessions
- Creates or matches SwimmingPool and City (nested)
- Stores all IDs in phase1.json

### Key Features
- Meeting matching: the Phase 1 payload carries a list of fuzzy candidates (`meeting_fuzzy_matches`: same-season meetings whose description matches the first words of the name); they are only suggestions, `id` stays `nil` until the operator picks one. The exception is the **FIN event id preselection**: the FIN event id parsed from the source `meetingURL`/`manifestURL` (`FINEventId`), or (0.20.30) the `_meta.fin_event_id` a provider crawl (FICR, Go&Swim) carries for its board row (kept in the payload as `fin_event_id`; `FINEventId.of_source` reads both), is looked up in `calendars.results_code` (same season, latest calendar with a meeting); when found, that meeting is selected automatically (`meeting_match: { source: 'fin_event_id', fin_event_id, meeting_id }`, shown as a badge in the meeting card, first among the candidates), its curated header data (name, code, header date, edition, timing type, notes, ...) replaces the crawled one and its existing sessions are loaded into `meeting_session` (same as selecting it in the form and rescanning). Changing the meeting in the form drops `meeting_match`.
- Source rule (0.20.31): for a linked provider crawl, or the LT4 of a result PDF with such a crawl in the same folder, Phase 1 records `DataFix::SourceChoice` in its `_meta.source_choice` (`source` crawl/pdf/none, `reason`, `pdf`, `crawl`, `provider`; `DataFix::SourceChoiceLookup`, outside the data digest). The Step 1 card (`DataFix::SourceChoiceComponent`, below the stepper on every step) says which source the rule chooses and why, with the PDF's Sources page and the other source; on the crawl, its `crawlerWarnings` and the relay results without a category (not staged). The commit summary shows one line (`CommitSummary#source_choice_text`; `source_choice` in the stored summary).
- Session matching by (meeting_id, session_order)
- Venue/city cascading creation
- Optional source category recomputation from the reviewed Phase 1 page
- Required-field validation cues (`is-invalid` highlights + inline messages) on
  meeting, session, pool and city fields via `Import::StructureValidator` —
  display-only, partial saves stay allowed. A missing auto-computed `code`
  reminds the operator to hit "Save Meeting" to serialize the generated value.

### Source Category Recompute

The Phase 1 action reads the canonical LT4 source `swimmers` array and recalculates individual categories using the reviewed `season_id` and `header_date`. It emits per-swimmer progress through `ImportStatusChannel`, creates a numbered immutable `.orig.json` backup, and removes only Phase 3–5 artifacts and source-scoped `data_import_*` rows after a successful rewrite. Phase 1 and Phase 2 files are preserved.

The same rewrite runs by itself when Data-Fix opens a source (`DataFix::SourceResolver#normalize_lt4_result_categories`): when a result category is not a code of the season (FICR's `U20`, `UNF`), and, since 0.20.27, once for every **FICR crawl** (`meetingURL` on `nuoto.ficr.it`) whatever its codes. FICR groups by the age in the meeting's year, while the FIN Master rule uses the year the season ends, so about a fifth of a FICR crawl's rows came one band younger, and Phase 5 keeps a printed category that is a season code. The file is then marked (`_meta.category_rule: 'year_of_birth'`): it is not rewritten again, so a later operator edit stands. FICR's own code stays in each row's `source_category`. Since 0.20.28 the same pass also fills the individual rows that have no category (a FICR row no age-group answer returned: `CategoryRecomputer fill_blank: true`); `rake pdf_results:compare_crawl imported=1` applies this rule to a copy of a crawl (`PdfResults::CrawlComparison::Imported`). Phases 3-5 are rebuilt only when a category changed; the phases the rewrite does not touch (1 and 2, or all of them when only the mark was written) get their source input re-stamped, so they do not turn stale. An unattended prepare (`DataFixPrepareJob`) refuses a source with phase files that is an unmarked FICR crawl, as it does for a category to normalise: the operator opens it. Relays keep their printed band. Go&Swim crawls are left as they are: their bands already follow the FIN rule.

Two other differences of a crawled source need no change in the crawler: its ranks (FICR's `Pos`, or none) are recomputed per program in Phase 5 (see "Ranks" below), and an individual event the crawl gives as mixed (`X`) is staged as one program per category and gender, each result's gender taken from the result.

### Output Structure

**Note**: The actual phase1 JSON uses a flat structure for meeting attributes under `data`, but:
- Sessions are at `data.meeting_session[]` (not nested under `meeting`)
- Session IDs use the field `id` (not `meeting_session_id`)
- SwimmingPool are nested under `meeting_session`
- SwimmingPool IDs use the field `id` (not `swimming_pool_id`)
- City are nested under `swimming_pool`
- City IDs use the field `id` (not `city_id`)

```json
{
  "_meta": { "phase": 1, "season_id": 232 },
  "data": {
    "id": 19766,
    "season_id": 232,
    "code": "italianoinvernale",
    "header_date": "2023-12-08",
    "meetingURL": "https://www.federnuoto.it/...#/risultati/150091:italiano-invernale.html",
    "manifestURL": null,
    "meeting_match": { "source": "fin_event_id", "fin_event_id": "150091", "meeting_id": 19766 },
    "meeting_session": [
      {
        "id": 3878,
        "session_order": 1,
        "scheduled_date": "2023-12-08",
        "swimming_pool": {
          "id": 165,
          "name": "Palazzo Nuoto",
          "city": { "id": 90, "name": "Torino" }
        }
      }
    ]
  }
}
```

---

## Phase 2: Teams & Affiliations

**Status**: ✅ Complete + Pre-Matching  
**Purpose**: Match teams, create season affiliations  
**Solver**: `app/strategies/import/solvers/team_solver.rb`

### What It Does
- Fuzzy matches teams using Jaro-Winkler algorithm
- Auto-assigns teams with ≥81% confidence
- **Pre-matches team affiliations** (v2.0 feature)
- **Normalized name matching** (v2.1): strips common Italian abbreviations (A.S.D., S.S.D., etc.) for secondary fuzzy search
- **Affiliation cross-reference** (v2.1): flags fuzzy match candidates already affiliated for the current season (`similar_affiliated` flag + "SIMILAR TEAM IN SEASON" UI badge)
- Creates phase2.json with team_id and team_affiliation_id
- **Team rankings** (PDF-derived sources only): `Import::TeamScoreExtractor` copies the overall team ranking
  (LT4 `teamRankings`, or the LT2 `ranking` sections; an older LT4 working copy without `teamRankings` falls back
  to its LT2 sibling) into `data.team_scores`. Every ranked team gets a team entry, even when it has no results.
  The review page shows a collapsed "Team rankings (N)" card (rank, source key, matched team, points) with a
  warning badge on keys whose team entry is missing or new. Rebuilding Phase 2 rebuilds the list from the source.
  The commit stores one score per team, the first (a team printed two ways, or two keys bound to one team): the card
  and the commit summary count those, and a later score says "same team as ..., not committed" (0.20.49,
  `DataFix::TeamScores`, with the aliases `DataFix::TeamAliases.aliases` derives from the raw Phase 2 teams, as the commit).
- **One team printed two ways (0.20.36, `DataFix::TeamAliases`).** A PDF may cut a team name at two widths ("All Round
  Sport & Wellne" on the relay rows, "All Round Sport & Wellnes" on the individual ones): Phase 2 keeps both keys, and
  decides on every read (never stored) which keys are one team:
  - on the operator's answer first ("One team with <key>", `alias_of`);
  - then on their own when both are bound to the same team, or both are new and one name is the other cut in the
    middle of a word with at least 20 characters (normalised, `TeamAliases::AUTO_LENGTH`): the alias card shows a
    yellow **Same team as another key** pill and its answer reads "One team with <key> (automatic)" (saved as no
    answer); "Two teams: not <key>" splits them; (0.20.42) also two new keys whose names differ only by case,
    punctuation or spaces ("Roma-Nuoto Master" / "ROMA NUOTO MASTER", "CN UISP" / "C.N. Uisp"), at any length;
  - never into a group holding two team ids or two keys called two teams (`not_twin_of`): that join alone is left
    out, the rest of the group stays together.
  The doubtful pairs need the operator: one key bound to a DB team and the other new with one name the other cut short
  (at least 15 characters, `MeetingRoster::CUT_LENGTH`) or equal to it but for case, punctuation or spaces, two new
  keys cut between two words or under 20 characters, and an answer that could not be joined. They show a red **SAME
  TEAM?** badge on both cards and a red sticky alert, keep the cards in the review filter and block Phase 2
  (`team_twins`) until answered (`DataFix::TwinAnswers`, shared with the Step 3 swimmer answers; "One team with" also
  drops the "two teams" answers between the two groups).
  Binding one card of a group whose other keys are all new binds the whole group (its affiliations and cascades
  included): one team, nothing to rebuild.
  The canonical key of a group is a bound one, else the longest name. Phases 3 and 5 read the source with the
  canonical names (`TeamAliases.rewrite`, in memory: one swimmer key and one badge per swimmer, every staged row on the
  canonical team key), the commit creates only the canonical team and its affiliation (the alias keys take its id), and
  the correction gate counts no alias key as a new team. The groups are an input of Phases 3 and 5 of their own
  (`p2_aliases`, `Digests::BUILD_ONLY_INPUTS`): recorded only by a build, never by a card save or a runner write, so an
  answer that changes them leaves both stale until they are built again, and the commit preflight refuses the commit
  meanwhile (`team_groups_outdated`). A Phase 3 or 5 built before 0.20.36 is stale only when a group holds a new key
  (two keys of one bound team commit right as they are); one built before 0.20.42 only when two new keys differ by
  case, punctuation or spaces alone. (0.20.42) The commit summary counts no alias key among the new teams, the team
  scores card shows an alias key's row with its canonical key's team, "Verify via swimmers" on a bound alias card reads
  the swimmers of its own key while Phase 3 still files them there (built before the groups), else those of its
  canonical key, and the exact-name commit preflight check skips the alias keys of a group bound to a DB team (in a
  new group a DB team named as an alias key is still reported: the commit would create that club again). Only the keys
  that can be a cut of each other (their normalised names start alike) or share a team id are compared: Step 2 stays
  fast with hundreds of new keys. The relay names of the Phase 3 relay-enrichment detector keep the printed team
  (display only).

### Pre-Matching Pattern
**Match Key**: `(season_id, team_id)`  
**Benefit**: Phase 6 only creates new affiliations, no lookups needed

```ruby
# During Phase 2 building:
affiliation = TeamAffiliation.find_by(season_id: @season.id, team_id: team_id)
team_affiliation_hash['team_affiliation_id'] = affiliation&.id

# During Phase 6 commit:
return if affiliation_hash['team_affiliation_id'].present?  # Skip existing
TeamAffiliation.create\!(...)  # Only create if missing
```

### Output Structure
```json
{
  "teams": [{
    "key": "CSI OBER FERRARI",
    "team_id": 123,
    "name": "CSI OBER FERRARI",
    "editable_name": "CSI Ober Ferrari"
  }],
  "team_affiliations": [{
    "team_key": "CSI OBER FERRARI",
    "team_id": 123,
    "season_id": 242,
    "team_affiliation_id": 456  // Pre-matched\!
  }],
  "team_scores": [{             // only when the source carries an overall team ranking
    "team_key": "CSI OBER FERRARI",
    "rank": 1,
    "ind_score": 35209.93,      // Float (Parser::Score), 0.0 when missing
    "overall_score": 35209.93
  }]
}
```

`team_scores` is deduplicated on the legacy key `"<rank>-<team_key>"` (first row wins) and sorted by rank.
Phase 2 files without the key are valid: Phase 6 simply commits no team scores. The commit stores one row per team
(0.20.44): a later score of a team already scored (a team printed two ways ranked under both keys) is skipped and
logged (`team_score_skipped`, "same team as ..."), so the first printed rank stays.

---

## Phase 3: Swimmers & Badges

**Status**: ✅ Complete + Pre-Matching + Category Calculation  
**Purpose**: Match swimmers, create badges with categories  
**Solver**: `app/strategies/import/solvers/swimmer_solver.rb`

### What It Does
- **Roster first** (`Import::Solvers::MeetingRoster`, before the fuzzy search): a swimmer of the source is bound to the
  swimmer the meeting already has when the year of birth is the same and the name matches the stored one, exactly or cut
  short (FICR result PDFs cut "LAST FIRST" at a fixed width: "MONDINELLI ALESSAND" is MONDINELLI ALESSANDRO). Two nets:
  the swimmers with results (individual or relay legs) in the Phase 1 meeting, narrowed by team when the team is
  resolved; when that finds nobody (a first import, or a swimmer new to the meeting) the swimmers with a badge of the
  team in the import season or the previous one. One hit assigns the DB id, the complete name and the gender (also when
  the source prints no gender): `match_kind: 'meeting_roster'`, `roster_net` (`meeting` / `team`), and for a cut name
  `name_cut_in_source: true` with the printed name in `source_name` (pill "Name cut in source"). A name cut in the
  middle of a word is accepted only from a minimum length, or as a word-boundary prefix of the only swimmer of that
  year of the team. Several hits, or one hit whose DB gender differs from the printed one, leave the row unmatched for
  review (`roster_conflict`: `several` / `gender`) with those swimmers first in the match list (`from_meeting_roster`,
  `name_match` on the match entries). Phase 6 never replaces a stored name with a shorter version of itself.
- Matches the other swimmers by (last_name, first_name, year_of_birth)
- **Pre-matches badges**
- **Calculates category types** for Badges, using CategoriesCache; note that in some cases the category_types link cannot be finalized until the swimmer results are processed
- **Team cross-reference** (v2.1): when a swimmer is not auto-assigned, checks if a similar name (Jaro-Winkler ≥0.75) already exists on the same team+season via Badge lookup (`similar_on_team` flag + "SIMILAR NAME ON SAME TEAM" UI badge)
- Cross-ref candidates are prepended to the fuzzy matches dropdown for quick selection
- **One existing swimmer, one source swimmer** (`DataFix::SharedSwimmerIds`, 0.20.6): after every row is matched, an
  existing swimmer id held by two *different* swimmers of the source (twins of one team, homonyms on two teams, a loose
  fuzzy match: meeting 20158 gave DODARO MATTEO his twin DODARO ANDREA's id at 82.6%) stays on the best entry (roster
  binding, then the highest match, then a badge on its own team, then the source order); the others are released for
  review: no id, their printed names back, `shared_id_released: <key that kept the id>` (pill "ID kept by another
  swimmer"), their badges without swimmer and badge id. Two keys are the same swimmer when last and first name match
  (case and spacing ignored) and year and team match or are missing on one side (a relay leg printed without gender or
  year). A roster-bound entry is never released. "Refresh matches" (`Pipeline#refresh_new_swimmers!`) never gives a
  released swimmer an id another swimmer of the source holds. The Phase 3 verdict reviews such an id
  (`shared_swimmer_ids`) until every card of the group is confirmed (one swimmer printed under two names).
- **One source swimmer, several keys** (0.20.12): the swimmer key carries the printed team, and a PDF may cut a team
  name at two widths (meeting 20186: "All Round Sport & Wellne" on the relay rows, "All Round Sport & Wellnes" on the
  individual ones), so a swimmer who swam both gets two keys. Two team names are the same team when they are equal or
  when both team keys are bound to the same team id in Step 2 (`SharedSwimmerIds.same_swimmer?(..., team_ids:)`,
  `team_ids_for`): such keys never make a shared id, and a new swimmer under two keys is marked on the second card
  (pill **Same swimmer as another key**, `same_swimmer_as`, computed in memory by `annotate_same_swimmers!`) and counted
  once among the new swimmers of the verdict. The commit creates it once (see *Phase 6*, swimmers). The year on the
  card of a key printed without one can only keep it apart (0.20.44, `same_swimmer?(..., years:)`): a yearless relay
  key whose card you gave another year is another swimmer, on the Step 3 marks, the cut pairs and the commit alike.
  Two keys printed with the same year stay one swimmer when you correct the year on one card (the swimmer takes the
  corrected year).
- **A name cut by the column width (0.20.35).** A new swimmer printed whole in one event and cut in another
  (`FRANCESCO GIUSEPPE` / `FRANCESCO GIUS`) is one swimmer: same last name, same year and team (on both keys), no
  other gender, and the shorter "LAST FIRST" a cut of the longer one with at least 15 characters
  (`MeetingRoster::CUT_LENGTH`). The cut card points at the whole one (the longest name is the target) and offers "Two
  swimmers" to undo it (`same_swimmer_cut`); the commit creates the swimmer with the whole name (when the cut key comes
  first, the row it inserted then takes the whole names, an UPDATE in the SQL log after the INSERT; a DB swimmer is
  never renamed). Two new swimmers of one team, year (the cards' years since 0.20.42: two keys printed with two years
  whose cards give one year are asked about) and last name that may still be one (a shorter first name, under the cut
  length, or two cards given the same name), and a new key whose name is a bound swimmer's cut short or the
  other way round (never folded onto a DB swimmer by the cut alone), block Phase 3 (`new_swimmer_twins`): red **SAME
  NEW SWIMMER?** badge on the new card, a red sticky alert, the card kept in the review filter, and on the card the
  choice "One swimmer with <key>" (`alias_of`: this key takes that card's id; committed after it) or "Two swimmers: not
  <key>" (`not_twin_of`, written on both new cards and honoured by the commit; refused for two equal names, which the
  DB key `name_and_year` would reject). The latest answer about a pair holds on both cards, and `alias_of` always names
  the end of a chain of answers (never a loop). (0.20.42) A new swimmer is compared only with the keys of its last name,
  and with the new swimmers of its year for the questions (Step 3 of a 2,000-swimmer meeting: 17.5 s → 0.15 s); the
  commit summary counts a key folded onto another as no new swimmer.
- **Saving a card** cascades its id, key and badge to the Phase 5 staged rows (`DataFix::SwimmerCascade`) of that
  swimmer only: a row matches by its key (exact or partial); its old or new swimmer id matches only a row without a
  key or with a key no other Phase 3 swimmer has (0.20.6: the id alone moved the twin's results to the saved swimmer).
- Loads phase1 for meeting_date, phase2 for team_id

### Pre-Matching Pattern
**Match Key**: `(season_id, swimmer_id, team_id)`  
**Calculated Fields**: `category_type_id` (age-based)  
**Dependencies**: phase1 (meeting_date), phase2 (team_id)

```ruby
# During Phase 3 building:
meeting_date = load_phase1['meeting']['header_date']
team_id = find_team_id_from_phase2(team_key)

# Calculate category
category_type = CategoriesCache.instance.for_swimmer(
  year_of_birth: yob,
  gender_code: gender,
  meeting_date: meeting_date
)
badge_hash['category_type_id'] = category_type&.id

# Match existing badge
existing = Badge.find_by(season_id:, swimmer_id:, team_id:)
badge_hash['badge_id'] = existing&.id
```

### Special Feature: Relay Enrichment (Phase 3b)
For relay events, an additional workflow allows enriching relay legs with swimmer data:
- Scans relay events from source JSON
- Detects missing swimmer information
- Provides UI to add/match swimmers per relay leg
- Merges auxiliary phase3 files

See [RELAY_IMPLEMENTATION.md](./RELAY_IMPLEMENTATION.md) for details.

### Badge team changes (0.10.111)

A phase3 `badge_id` is set only on an exact `(season, swimmer, team)` match. When a swimmer of the import already
holds a badge **of the import season on another team** (typically: an earlier import of the same meeting matched the
team key to a wrong team, and the authoritative re-import fixes the team, maybe to a new one), Phase 6 would otherwise
create a second season badge next to the old one. `DataFix::BadgeTeamChange` detects it (in memory, against the live
DB, on every Step 3 render, Phase 3 verdict, Step 5 / summary outcome and commit; nothing is stored but the
operator's choice):

- target team = the Phase 2 team of the badge's team key (nil = new team); only the import season counts;
- one badge on another team is the old badge; two or more are `ambiguous`;
- the old badge can **move** (change team in place at commit, keeping its id) only when nothing but the results of
  this meeting uses it: no result of another meeting, relay swimmer, entry, reservation, payment, season score or
  staging row of another source (`used_elsewhere`), no GoggleCup of the old team enlisting the swimmer
  (`goggle_cup`), no other row of this import using it (`used_by_this_import`);
- default action: **move** when movable and results of this meeting use it, otherwise **create** (a new badge, as
  before; an unused movable badge can still be moved by choice).

Step 3 shows a red card with a **TEAM CHANGE** pill and a panel (old badge, its team and category, the target team,
the blockers) with the choice **Move this badge to the new team** / **Create a new badge instead**; the choice is saved
with the card or with **Save badge choice** (`PATCH data_fix/update_phase3_badge_team_change`, an operator edit of
Phase 3). It is stored on the phase3 badge entry as `team_change_choice`, together with the facts it was made on (old
badge and team, candidate badges, target team key): a choice whose facts no longer match, or a move of a badge that
can no longer move, is ignored and the swimmer returns to review. A pending (unsaved) team change keeps the swimmer
in review even when confirmed, and the Phase 3 verdict lists it (`badge_team_changes`); an unconfirmed default still
applies at commit (preflight warning).

### Output Structure
```json
{
  "swimmers": [{
    "key": "ROSSI|MARIO|1978",
    "swimmer_id": 123,
    "complete_name": "ROSSI MARIO"
  }],
  "badges": [{
    "swimmer_key": "ROSSI|MARIO|1978",
    "team_key": "CSI OBER FERRARI",
    "swimmer_id": 123,
    "team_id": 456,
    "category_type_id": 789,  // Pre-calculated\!
    "badge_id": 999          // Pre-matched\!
  }]
}
```

---

## Phase 4: Events

**Status**: ✅ Complete + Pre-Matching + Relay Support  
**Purpose**: Match event types, create meeting events  
**Solver**: `app/strategies/import/solvers/event_solver.rb`

### What It Does
- Deduplicates events within sessions
- Matches EventType by code (e.g., "200RA", "4X50SL")
- **Pre-matches meeting events** (v2.0 feature)
- **Processes relay events** (v2.1 feature - FIXED 2025-11-10)
- Loads phase1 for meeting_session_id

### Pre-Matching Pattern
**Match Key**: `(meeting_session_id, event_type_id)`  
**Dependencies**: phase1 (meeting_session_id)

### Relay Support (NEW 2025-11-10)
**Relay-Only File Detection**: Automatically groups all relay sections into ONE session  
**Gender Grouping**: Creates separate events for F, M, X genders  
**Italian Title Parsing**: `"4x50 m Misti"` → `[200, "MI", "S4X50MI"]`  
**LT4 Code Parsing**: Handles `"4x50SL"`, `"S4X50MI"`, `"M4X50MI"`

```ruby
# Relay event parsing
if all_relay
  # Group all sections into one session with events by gender
  seen = {}  # key: relay_code + gender
  events = []
  
  data_hash['sections'].each do |sec|
    distance, stroke, relay_code = parse_relay_event_from_title(sec['title'], sec['fin_sesso'])
    gender = sec['fin_sesso'].upcase  # F, M, or X
    key = "#{relay_code}-#{gender}"
    
    next if seen[key]
    seen[key] = true
    
    event_type = find_relay_event_type_id(relay_code, gender)
    events << {
      'distance' => distance,
      'stroke' => stroke,
      'relay' => true,
      'event_type_id' => event_type&.id,
      'gender' => gender
    }
  end
  
  sessions << { 'session_order' => 1, 'events' => events }
end
```

**Result**: Relay files now produce 1 session with 3 events (F/M/X) instead of 23 sessions with unmatched events\!

### Output Structure
```json
{
  "sessions": [{
    "session_order": 1,
    "events": [
      {
        "key": "S4X50MI",
        "distance": 200,
        "stroke": "MI",
        "relay": true,
        "event_type_id": 26,
        "meeting_event_id": 1234,  // Pre-matched\!
        "meeting_session_id": 456
      }
    ]
  }]
}
```

---

## Phase 5: Results & Laps

**Status**: Individual and relays ✅ Complete
**Purpose**: Populate temporary DB tables for result review  
**Populator**: `app/strategies/import/phase5_populator.rb` (steps in `app/strategies/import/phase5_steps/`: `IndividualBinder`, `RelayStager`, `RelayBinder`, `RankAssigner`, `ProgramRanks`)  
**Solver**: `app/strategies/import/solvers/result_solver.rb` (no longer part of the build since phase 09: the
populator always rewrote its output)

### What It Does
- **Phase5Populator**: Populates `data_import_*` DB tables with detailed data and writes the phase5.json program
  list (keeping the existing `_meta`: reconciliation snapshot, edit markers, build stamp)
- Truncate + insert run in one transaction; a key already staged by **another** source is reported as a collision
  (Phase 5 blocked until that source is committed) instead of reusing its row; a parity check compares the source
  rows with a category with the staged rows, per program
- After each populate, `DataFix::ResultVerifier` binds the staged results having exactly one perfect duplicate in the
  DB (never the target of an active reconciliation/merge action); `POST data_fix/verify_all_results` runs it again
- Then the individual-result and the relay reconciliation snapshots are refreshed from the final staged rows (see
  *Individual-result correction and purge modes* and *Relays* below), so an unattended build (`DataFixPrepareJob`)
  carries them too; the last step checks the ranks of every program (`Import::Phase5Steps::ProgramRanks.refresh!`, see
  *Ranks* below)
- Loads phases 1-4 to resolve all entity IDs
- Matches existing MeetingIndividualResults for UPDATE vs INSERT decision

### Two-Step Process

#### Step 1: ResultSolver (Summary)
Generates phase5.json with:
- Event grouping by session/distance/stroke
- Result counts per gender/category
- **Relay events included** (FIXED 2025-11-10)

#### Step 2: Phase5Populator (Detailed Data)
For **Individual Results** ✅:
- Reads source JSON for result details
- Generates `import_key` for O(1 lookups
- Populates `data_import_meeting_individual_results`
- Populates `data_import_laps`
- Matches `meeting_program_id` from EventType + category + gender
- Matches existing MIR by (program_id, swimmer_id, team_id), then (second pass, `bind_remaining_rows_by_swimmer!`)
  binds a row still unbound to the **single** existing MIR of the same swimmer in the same program not yet claimed by
  another row, whatever its team (a new team, nil id, included): within one meeting a swimmer swims for one team and
  the import decides which, so Phase 6 updates that result in place (team, affiliation, badge, timing) instead of
  creating a duplicate. Any other mix is recorded as an ambiguous binding (`_meta.populate.ambiguous_bindings`) and
  blocks the Phase 5 verdict (`ambiguous_mir_bindings`). `_meta.populate.binding_version` (2) records these rules: a
  Phase 5 staged with older ones is stale (`staging_rules`) and a commit refuses it (`staging_outdated`)
- One swimmer staged twice in a program (same swimmer id, or same key for a new swimmer) blocks the Phase 5 verdict
  (`swimmer_twice_in_program`, details `<program key>: <keys>`): the commit would store both rows (the rehearsal's
  `duplicate_results` check, caught before it). Look in Step 3 for two cards bound to the same swimmer.

For **Relay Results** (see *Relays* below): staged by `Phase5Steps::RelayStager`, one
`data_import_meeting_relay_results` row per relay, with its relay swimmers and relay laps.

### Hybrid Storage Strategy
**Why DB tables instead of JSON?**
- Individual results can have thousands of rows per meeting
- Laps multiply that by 4-8x
- JSON files would be 10-50 MB
- DB tables provide:
  - Indexed lookups
  - Efficient pagination
  - SQL querying capabilities
  - Incremental updates

### Temporary Tables
Created in goggles_db gem v0.8.11+:
- `data_import_meeting_individual_results` - Result headers
- `data_import_laps` - Individual lap splits
- `data_import_meeting_relay_results` - Relay result headers
- `data_import_relay_swimmers` - Relay leg swimmers
- `data_import_relay_laps` - Relay lap splits

### UI Display
**Individual Results** ✅:
- Card-based UI (`_result_program_card.html.haml`)
- Grouped by program (event + category + gender)
- Collapsible result rows
- Expandable lap details
- Match status badges (green = matched, yellow = new)

**Relay Results** ✅:
- Card-based UI (`_relay_program_card.html.haml`), with the relay swimmers and laps of each result
- See [RELAY_IMPLEMENTATION.md](./RELAY_IMPLEMENTATION.md)

Both card kinds carry the "needs you" marker of the programs in the issue list (next / previous issue, see
*Review pages*); "Verify all" sits in the step toolbar.

### Individual-result correction and purge modes

Phase 5 automatically discovers authoritative re-import reconciliation rows for an already imported meeting. For every swimmer with at least one imported individual result (on any team, a new one included), the swimmer's existing individual MIRs in the same meeting, **whatever their team**, are compared with the imported meeting-wide set. Existing rows absent from the imported set are shown as reconciliation candidates, including rows in programs absent from the new source; a result bound by a staged row, or in a program imported for the swimmer, is not a candidate. Unresolved imported rows are protected. The relays have their own reconciliation (see *Relays* below).

**Pairing identity.** An existing result and an imported row are the same participation when they share the swimmer and the event code, plus the session order when the event is held in two or more sessions of the meeting (in the DB or in the source). The category, the gender and the team are never part of it, and the swimmer's own gender is never touched. A pair across genders or sessions is listed for review with the reason `gender_change` / `session_change`; a pair where only one side is disqualified or without a time has `outcome_change`.

A candidate is not automatically destructive when a unique imported row exists for the same participation in another category/program (the team may differ: the candidate then carries `team_change` and the target team key, is listed for review with the reason "Team change", and its correction moves the result to the imported team). That pair is a category correction even when timing differs. If no MIR already exists in the correct program, Phase 6 reassigns the existing MIR in place (same MIR ID), updating program, rank, timing and points. Exact total timing means compatible existing split lengths can be preserved and realigned; changed timing means stale split lengths absent from the authoritative lap set are deleted. If a correct-program MIR already exists, the pair is a true merge case instead: after the operator explicitly marks the source MIR for deletion, its merge checkbox controls whether compatible wrong-category laps are moved before deleting the source MIR. Ambiguous or conflicted targets fail closed: such a row can only be kept (correction and deletion are both refused).

Snapshot v5 (fields `merge_target_disqualified`, `merge_target_timeless`, `provable_duplicate`) separates the two operator decisions. **Correction mode** is independent, non-destructive and enabled by default; **purge mode** is destructive and disabled by default. Every candidate carries an explicit action: **Correct in place**, **Keep**, or **Delete existing**. Defaults: a candidate whose imported row is bound to nothing starts as **Correct in place**, disqualified and no-time rows included (keeping it would create a second row beside the old one); a **provable duplicate** (the imported row is bound to the swimmer's single result of its program and has the candidate's exact time) starts as **Delete** with lap merge, inert unless purge mode is on and the commit acknowledged; rows the source does not carry, and every other bound or conflicted target, start as **Keep**. Correction is offered only when the target state allows in-place reassignment.

Candidates are displayed in their individual program cards with MIR ID, timing, rank, lap count, action, outcome, their review reasons (category, gender, session, outcome and team changes) and the provable-duplicate line. The imported target rows likewise explain whether they correct an existing MIR, create a physical replacement, survive as a merge target, or risk creating a duplicate when the candidate is kept or its mode is disabled. Bulk operations update the snapshot without rediscovering candidates: select all deletions, clear all deletion marks, clear zero-timing deletions, clear missing/flagged deletions, or toggle flagged deletions. Select all and toggle flagged never turn a row set to **Correct in place** into a deletion (only its own action menu does) and leave conflicted targets unchanged. A review-required panel lists category jumps, timing deltas and structural conflicts. Delete marks are inert while purge mode is off; correction marks are inert while correction mode is off.

The snapshot (`_meta.individual_result_overwrite` of `phase5.json`, one candidate per source MIR id) is built and then refreshed at **every Phase 5 build**, interactive or unattended, after the populate and the verify, inside the build lease: candidates come from a fresh discovery, while the two switches and every operator choice (an action other than the row's default) are carried over by MIR id as long as the choice is still valid for the current candidate; other rows take their default action, rows no longer discovered are dropped, new ones are added. A result-free source gets no snapshot. The Step 5 switches refresh it the same way (either mode), and opening Step 5 or the commit summary refreshes it only when it is missing (a Phase 5 built before 0.10.109), unreadable (rebuilt keeping the switches, with a warning) or older than v5 (a reconciliation stored by an older version is rebuilt by Step 5 and refused by the commit). Each write replaces only this block of the file re-read just before it, under the build lease: while a build holds the lease Step 5 shows the refreshed snapshot without saving it, and a choice or switch is refused with "retry in a moment". Because a rebuild keeps the choices, Step 5 rebuilds a stale Phase 5 by itself whenever the phase holds no operator edit (every saved choice is an edit).

**Update rules** (`Import::Committers::ResultUpdateRules`, `LegacyPersistence#changes_for_update(..., clearable:)`): the source of a re-import is the truth for the outcome. `disqualified` follows the source, back to false included (a no-show stored as disqualified by an older import is unflagged in place); a row that is not disqualified has no DSQ code and its notes follow the source (the printed marker of a no-show is written, a stored note is cleared when the source carries none), a disqualified one keeps the stored code and notes when the source gives none; `out_of_race` is cleared only for a PDF extraction source (`_meta.source: 'pdf_profile'`, `Committers::SourceKind`), since crawler files never state it; `reaction_time` and relay points are written only when positive, never zeroing a stored value. Auto-verify (`ResultVerifier`, `ResultDuplicateChecker`) binds only a result of the same program and copies only its ids (no rank, flags or points of the DB row); "Fix with this" and "Verify" link only the ids of the stored row and are refused (409) while a prepare job holds the source lease.

**Sweepers** (correction mode, at commit): `Committers::LapSweeper` deletes the zero-time laps of the results the commit updates or moves whose length the source does not time (logged, counted `laps_swept`); `Committers::ProgramSweeper` deletes a meeting program emptied by this commit when nothing references it (results, relay results, entries, laps, other staging rows), with the same `NOT EXISTS` in the logged SQL, so a replay on production deletes nothing that gained a reference. A deletion or merge of a result still referenced by a season score or a record (`Committers::ResultReferences`: `swimmer_season_scores`, `individual_records`) is refused by the preflight (`overwrite_deletions_referenced`) before anything is written.

Phase 6 revalidates only the rows with an action (**Correct in place** or **Delete existing**) and fails closed if the database, target binding or red-flag classification of such a row no longer matches the preview; a kept row does nothing, so its drift never blocks the commit. A row saved before snapshot v4 is checked only on the fields it stored, and the target state guessed for a v2 row is replaced by the current one (an older snapshot than v5 is refused: `overwrite_snapshot_outdated`). An unreadable snapshot blocks the commit (`overwrite_snapshot_invalid`); the review pages read it as no selection. Active purge deletions require the explicit acknowledgement checkbox on the commit summary; the normal commit confirmation alone is not enough. SQL deletes dependent laps before MIRs inside the existing transaction, and every reassignment, lap realignment or deletion is mirrored in the SQL log.

For FIN Master (`MAS_FIN`) seasons, Phase 6 also corrects the category of an already-existing badge when Phase 3 computed the authoritative season-fixed category. Other badge fields are not rewritten.

### Ranks

One rule for every source, for the Phase 5 staging (`Recompute::CompetitionRanking.call`), for `Recompute::Ranks` (`ranks.recompute`, `rake recompute:ranks`) and for the `results.ranks` health check (both on the same SQL query, `Recompute::WrongRanks`, kept equal to `CompetitionRanking` by `spec/strategies/recompute/wrong_ranks_spec.rb`): a result is valid for ranking when it is not disqualified, not out of race and has a time above zero. Valid results are ranked by time with competition ranking (equal times share a rank and the next one is skipped: 1, 1, 3); every other result has **rank 0**. Relays follow the same rule.

- **Staging.** Disqualified, out-of-race and timeless rows are staged with rank 0 whatever the source prints. Events marked `ranks: 'heat' | 'event'` in a PDF extraction are ranked while staging.
- **Outcome** (`Import::ResultOutcome`, individual results and relays). A row is flagged `disqualified` only when the source states a disqualification: an explicit `disqualified: true`, a disqualification code or DSQ text, a disqualification marker (SQ, Squalificato, DSQ) or a retirement (RT, RIT, Ritirato: the federation's disqualification codes include "did not finish"). A row that did not start (NP, Non partito or its cut-short "Non part", ASS, Assente, DNS) or was not classified (NC) is not disqualified: it is stored with no time and rank 0, and the printed marker is kept as its `disqualification_notes` (the public site shows that column as the tooltip of the rank cell). A row without a time and without any marker is not disqualified and has no note; a non-numeric rank that is none of these markers stays flagged as before. The markers are read from the PDF extraction's `status`, the rank, a timing that holds no time and `heat_position` (Microplus prints the marker in all three); when they disagree the most severe wins (DSQ, then retired, then the others). A no-show or not-classified marker on a row that has a time anyway makes it out of race (time kept, never ranked). Go&Swim drops its no-shows and flags its disqualifications; FICR flags every row with a printed cause (its crawler writes no cause text, so a FICR no-show with a cause stays flagged). A Phase 5 built before this rule (`BINDING_VERSION` below 5) is rebuilt; a PDF extracted before the `status` key existed must be re-extracted, else its no-shows and retired rows both look like rows with no marker. A retired individual result ('DNF') without a code of its own is staged with the federation's "did not finish" disqualification code (GK, `ResultOutcome::DNF_CODE`); relays have no such code and keep the note only.
- **Check after the bindings** (`Import::Phase5Steps::ProgramRanks`, at the end of every build and again after every action that changes the bindings or the overwrite actions, under the build lease): for every program of every source, when the printed ranks of the valid rows are the competition ranking of their times nothing changes; otherwise the program is recomputed and the printed rank of each changed row is kept in `_meta.ranks`. The verdict reports it as an info line for a crawled file and as a review item for a PDF extraction (a rank that contradicts the times suggests a misread row). The program cards show printed -> computed and list the rank-0 rows last.
- **FINA and LEN sources** (0.20.43, `Recompute::International`; operator's ruling of 2026-12-21): a source in the folder of a FINA or LEN season (World Aquatics keeps the FINA code) holds only the Italian swimmers, so its printed ranks are the official places among every nation and have gaps by design. Nothing renumbers them: a program whose ranks do not follow the times is `kept` (printed ranks staged, never `recomputed`, `_meta.ranks` `kept` / `kept_count`), the events marked `ranks: 'heat' | 'event'` are not computed either, and rank 0 for disqualified, out-of-race and timeless rows stays the rule. Step 5 shows a yellow alert at the top of the page ("the ranks are kept as printed", with the count of programs with gaps) and a yellow `kept` note on those program cards; the verdict has an info line `ranks_kept`, never a review item. If re-ranking is really required, the only way is the manual **Recompute ranks** in Operations after the commit, which asks for the typed text `RERANK <FINA|LEN> <id>`.
- **Rank guard** (`Phase5Steps::RankGuard`): when the DB program holds valid results that the source does not carry (not bound by a staged row, not moved or deleted by an active overwrite action), ranks computed over the staged rows alone would be wrong: the printed ranks are kept and the program is listed as "ranks not checked" (`ranks_unverified`, review).
- `_meta.ranks` of the Phase 5 file: `version`, `staging`, `recomputed`, `unverified`, `programs`, `printed` (see DATA_STRUCTURES.md). A commit is refused while a rank is out of step with the bindings (`ranks_stale`: rebuild Step 5).

### Relays

- **Staging** (`Phase5Steps::RelayStager`). Each relay is staged under its program with its relay swimmers (one per leg) and relay laps. The import key is `<program key>/<team key>-<time>`; the second and later relays with the same key (two relays of one team with the same time in one program) get a `#2`, `#3`... suffix in source order, so none is lost and a rebuild gives the same keys. The staging counters count only the rows really created. `relay_code` is not written by the import.
- **Category and gender** are decided once, here (`Import::RelayCategory`, `Import::RelayGender`; the commit no longer guesses them). The category printed by the source wins, shorthands included (`M120`, `120`, `80X`, FIN's label of the 80-99 band); a printed category that the members' age sum (at the meeting year) does not fit is kept and listed for review (`relay_category_inconsistent`). The season's undivided category is used only when the source says so. With nothing printed, the band of the age sum is used, always a real category of the season. The gender comes from the source or the members (mixed gives X; a gender set in Step 3 counts). A relay whose category or gender stays unknown is not staged: Step 5 asks for a review (`relay_category_unresolved`; blocked before 0.20.56). The fix is the result PDF or the members' gender in Step 3; when the source holds nothing more (a FICR crawl may give relays with a team and a time only), the operator confirms on the commit summary to commit without them (**Commit without the N relays left out**, param `relays_ack`): the preflight error `relays_not_staged` becomes a warning, kept on the commit report with the relays named. Without the confirmation the commit and its rehearsal are refused; such a source is never "ready to commit". The tally is in `_meta.populate.relay_categories`.
- **Binding** (`Phase5Steps::RelayBinder`, `BINDING_VERSION` 6, per event). Within each (program, team) a staged relay is bound to the stored one by the only exact non-zero time; then, when several share a time and the stored ones have no swimmers (FICR imports), in order (`tied_time`); then by an equal swimmer set; then by the one left over. A stored relay is claimed once. A group left with relays on both sides is ambiguous: nothing of it is bound, the verdict is blocked (`ambiguous_relay_bindings`) and the commit refuses it (`Committers::RelayBindingGuard`). A stored relay with two swimmers for one leg is a conflict, blocking in the same way (`relay_swimmer_conflicts`). Relay swimmers are matched by relay order before any is created. A Phase 5 built with older rules is rebuilt before a commit.
- **Reconciliation across programs** (`DataFix::RelayResultOverwriteReconciler`, `_meta.relay_result_overwrite`, snapshot v5, its own Correction and Purge switches): a stored relay that no staged relay binds is paired with a staged relay of its team in another program of the same event (exact time, tied times in order, swimmers, leftover; never across events or sessions, never by a zero time). A relay filed under the wrong category or gender is thus moved to the right program instead of duplicated. Same actions as the individual results: a candidate with an unbound target starts as **Correct in place** (a move to the undivided category too, listed for review as `category_widening`), a provable duplicate (no swimmers, or the staged relay's swimmer set) as **Delete** with lap merge (inert without Purge and the acknowledgement), everything else as **Keep**. Review reasons: `multiple_imported_targets`, `multiple_stored_relays`, `category_widening`, `gender_change`, `outcome_change`, `timing_delta`, `swimmers_differ`. A relay whose imported match is ambiguous can only be kept. The shared snapshot, action and validation layer is `DataFix::OverwriteSnapshot`.
- **Step 5 cards.** "Relays the build could not place" (`DataFix::RelayBuildReportComponent`): the relays left out for an unknown category or gender, the printed categories not fitting the ages, the ambiguous groups and the leg conflicts, each with what to do; the first, third and fourth block the verdict. "Stored relays to correct" (second instance of the overwrite controller, `kind=relay`): per stored relay, the program it moves to, how it was paired, the review reasons and the choice Move and update / Keep / Delete (with lap merge). A move needs Correction on, a deletion Purge on plus the acknowledgement on the commit summary.
- **Commit** (`Committers::RelayOverwrite`, `RelayPrograms`, `RelayResults`): the plan is checked again against a fresh discovery (a stale entry is refused); a correction updates the stored relay in place in its program (same id, created first when new), its swimmers follow by leg order and its relay laps by id; a deletion goes relay laps, relay swimmers, relay result; emptied programs are swept (`ProgramSweeper`). The SQL script recomputes the counters `meeting_relay_swimmers_count` and `relay_laps_count` of the touched rows (`Committers::RelayCounters`). Relay laps: the stager stages one lap per leg at the leg's own length, which the relay lap committer skips, so no relay lap is committed from today's sources.
- **Event keys.** Sources prepared at the same time collide when a swimmer has the same event, category and team in two meetings (import keys carry no meeting): prepare and commit one re-import at a time.

---

## Phase 6: Commit & SQL Generation

**Status**: Individual ✅ Complete
**Purpose**: Atomic commit to production DB with SQL logging  
**Committer**: `app/strategies/import/committers/main.rb`

### What It Does
- Runs in `DataFixCommitJob` (`DataFix::CommitRunner`), queued by the Commit click; the outcome is an
  `Ops::CommitReport` (see *Runner, verdicts and the commit job* above)
- Reads JSON files (phases 1-4) and DB tables (phase 5)
- Commits all entities in dependency order
- Generates SQL log for remote sync, registered in the Outbox inside the local transaction
- All operations in single transaction (rollback on error)
- Refuses the commit before any write when the preflight finds errors (`Import::CommitPreflight`): among them
  `overwrite_snapshot_outdated` / `_invalid`, `overwrite_deletions_referenced`, their `relay_overwrite_*` twins,
  `ranks_stale`, `relay_category_unresolved`, `relays_not_staged` (unless confirmed, see *Relays*), `staging_outdated`, `pdf_extraction_outdated` (a PDF extraction written before the outcome markers, `_meta.writer_version` below `PdfResults::Lt4Writer::WRITER_VERSION`: extract the PDF again; Step 5 and the commit summary show the **Extract the PDF again** button, `DataFix::PdfReextractComponent`)
- Moves source files to `results.done/` folder; bumps `data_fix.db_generation` (matches of the other prepared
  sources become stale: "Refresh matches")

### Correction gate, rehearsal and purge acknowledgement

For a re-import from a result PDF over a meeting already in the DB, the commit summary has two more aids (both read-only for the DB):

- **Correction gate** (`DataFix::CorrectionGate`, card of the summary; `rake pdf_results:gate lt4=<lt4.json> meeting_id=<id> [out=<file.json>]`, exit 1 on failure). It compares the plan of the commit (staging rows, both reconcilers' plans, Phase 2-3 entities) with the "PDF against DB" report (`pairs` with DB ids, see `docs/pdf_processing/result_extraction.md`). It fails unless: every paired DB id is targeted by exactly one staged row of the same event and time; creates are only rows that exist only in the PDF; there is no deletion unless chosen; moves are only the rows with a category or gender difference; no team change, badge move or new team; new swimmers only among the PDF-only rows; the same for relays; the Phase 5 verdict is not blocked. It does not apply to a source that is not a PDF extraction, a result-free source, a new meeting or a meeting without results. The result is cached 15 minutes in an ops snapshot. A failed gate needs an explicit confirmation on the summary, checked again by the server; the commit report shows the outcome (`preflight['correction_gate']`: `status`, `acknowledged`, `failed_checks`, `computed_at`). Known limits: a move across sessions always fails the gate; the relay laps counted are only those the commit really writes.
- **Rehearse commit** (`DataFix::CommitRunner#call(rehearse: true)`, `DataFix::CommitRehearsal`): the whole commit runs in a transaction that is always rolled back, with the guards and the preflight of a real commit, and shows the stats, the SQL statements by table and verb, the SQL text to download and any error. Nothing reaches the Outbox or the archive. It runs as `DataFixCommitJob` on the same queue and concurrency key as a commit; events `datafix.rehearsed` / `datafix.rehearsal_failed`; a rehearsal whose inputs changed afterwards is marked outdated. AUTO_INCREMENT counters move after a rehearsal. Its in-transaction checks (`DataFix::CommitRehearsal::Checks`) make the card loud when one fails (0.20.6): red card border, a status badge no longer green, a red **DUPLICATES DETECTED** badge (`duplicate_results`, `swimmer_in_two_programs`) or **ISSUES DETECTED** (any other check), an alert saying not to commit with the way to fix it, and the failing counts as red badges. The relays the source gives with a team and a time only (`relays_bare_in_source`, 0.20.58: staged without members, `Import::Committers::RelayResults#bare_relay_ids`) are a notice, not a failed check: they are saved as they are and the card stays green; `relays_without_swimmers` counts the other ones.
- **Purge acknowledgement**: the checkbox of the summary covers every active deletion of both kinds (individual results and stored relays; the summary counts relay moves, deletions with merge, kept and to review). The Step 5 commit button's own confirm counts only the individual deletions; the server-side acknowledgement covers the relays. The summary also lists the corrections in place by reason.
- **Commit report**: besides the gate outcome, a Clean-up card (zero-time laps removed, empty laps not created, emptied programs deleted) and the relay stats `mrrs_reassigned`, `mrrs_deleted`, `mrrs_merged`, `mrss_deleted`, `relay_laps_deleted`, `relay_laps_merged`.

### Structure-only commits

For result-free sources (see *Structure-only (result-free) sources* above):
- Only `phase1.json` is required (phases 2-5 may be missing or empty).
- The MIR/MRR staging-row check is skipped.
- `Import::StructureValidator` runs before committing: the commit is rejected
  and redirected to Step 1 when the meeting or any session is invalid.
- Events present in `phase4.json` are committed when resolvable; an
  unresolvable `event_type_id` aborts the transaction (nothing is persisted).
- New meetings created from `_meta.meeting_only` sources get `manifest: true`.

### Calendar link & results flag
- The calendar committer stores the FIN event id (from `meetingURL`/`manifestURL`, else the Phase 1 `fin_event_id` of a linked provider crawl, 0.20.30) in `calendars.results_code`, and finds an existing calendar by it first (then by meeting code / meeting id). A FIN `results_link` is never overwritten by a non-FIN URL, and a stored `results_code` is never replaced by a different id.
- When the committed meeting has at least one individual or relay result, `meetings.results_acquired` is set to `true` (and logged in the SQL script). Result-free commits leave it untouched.

### Badge team changes (0.10.111)

`Main#prepare_badge_team_changes!` re-detects the badge team changes (`DataFix::BadgeTeamChange`, see Phase 3) at the
start of the transaction; a stored choice that is no longer valid makes the commit fail (the preflight already refuses
it: review the swimmer in Step 3). Then, for each Phase 3 badge entry:

- **move** (`Committers::Badge#move_team!`): the old badge is locked and checked again (same swimmer and season, still
  on the old team, target team and affiliation resolved, no badge of the swimmer already on the target team, nothing
  but this meeting's results using it, no GoggleCup enlistment), then updated in place: `team_id`,
  `team_affiliation_id` and, for FIN Master, the category. The SQL log gets a comment, the replay guard
  (`Maintenance::BadgeReferences.move_guard_sql`, which aborts the production replay if the badge is no longer movable
  there, see TECHNICAL.md *Transaction Safety*) and the UPDATE. The swimmer's result rows then use the moved badge;
- **create**: the usual badge commit (a new badge next to the old one), noted in the SQL log.

Results: a staged row bound across teams (Phase 5 second pass) updates its existing result in place to the imported
team, affiliation and badge, and all the result's laps are realigned to its program, swimmer and team; a correction in
place across teams (the reconciler's `team_change`) is accepted only for the planned source team and team key, and
realigns its laps as every correction does. After the overwrite merges, `sweep_moved_badge_results!` moves the results
of this meeting still on the old team of a moved badge (e.g. rows of the first import absent from the new source) and
their laps. Report counters: `badges_team_moved`, `badge_team_change_creates`, `mirs_team_changed`, `mirs_team_swept`,
`laps_team_realigned` (the "Team changes" card).

### Dependency-Aware Commit Order
```
1. City
2. SwimmingPool (requires city_id)
3. Meeting (requires swimming_pool_id)
4. MeetingSession (requires meeting_id)
5. Team
6. TeamAffiliation (requires team_id) - CREATE only if not pre-matched
7. Swimmer
8. Badge (requires swimmer_id, team_id) - CREATE only if not pre-matched (or MOVE the old badge of a team change)
9. MeetingEvent (requires meeting_session_id, event_type_id) - CREATE only if not pre-matched
10. MeetingProgram (requires meeting_event_id, category_type_id, gender_type_id)
11. MeetingIndividualResult (requires meeting_program_id, swimmer_id, team_id)
12. Lap (requires meeting_individual_result_id)
```

**Relay commit order**:
```
13. MeetingRelayResult (requires meeting_program_id, team_id)
14. MeetingRelaySwimmer (requires meeting_relay_result_id, swimmer_id)
15. RelayLap (requires meeting_relay_swimmer_id)
```

**Team scores** (last, after the reconciliation merge/purge work and before the `results_acquired` flag):
```
16. MeetingTeamScore (requires meeting_id, team_id, team_affiliation_id, season_id) - from phase2 `team_scores`
```
`Import::Committers::MeetingTeamScore` maps each score as the legacy solver did: `sum_individual_points` =
`meeting_points` = `ind_score`; `sum_relay_points` = `meeting_relay_points` = `overall_score - ind_score`;
`sum_team_points` = `meeting_team_points` = `overall_score`; `season_*` = 0.0. An existing row is found by
`(meeting_id, team_id)` and updated (changed columns only), otherwise inserted; both are logged in the SQL script.
A score whose team has no Phase 2 entry (or whose team/affiliation can't be resolved) is skipped: counted in
`team_scores_skipped`, logged as `team_score_skipped`, and the commit goes on. The report lists
"Team Scores" (created / updated) and, when any, "Team scores skipped".

### Relay category and gender

Phase 6 no longer computes them. Both are resolved once in Phase 5 (`Import::RelayCategory`, `Import::RelayGender`, see *Relays* above) and staged with the relay; `Committers::RelayPrograms` only maps the staged code to the season's category (`Import::RelayCategory.code_for`). A relay program whose category or gender cannot be resolved stops the commit before any write (`relay_category_unresolved`).

**Swimmer Key Formats** (team is never included - stored separately in phase3):
- 3-token: `LAST|FIRST|YEAR` (no gender)
- 4-token: `GENDER|LAST|FIRST|YEAR` (with gender prefix)

### Pre-Matching Benefits
Before v2.0, Phase 6 had to:
- Look up every team affiliation by (season_id, team_id)
- Look up every badge by (season_id, swimmer_id, team_id)
- Look up every meeting event by (session_id, event_type_id)
- Calculate every category type during commit

After v2.0:
- **77% less code** in commit methods
- **93% fewer database queries**
- **Simple guard clause**: `return if entity_hash['entity_id'].present?`
- **Early error detection** during phase building (user sees issues immediately)

### Example: Badge Commit
```ruby
def commit_badge(badge_hash:)
  badge_id = badge_hash['badge_id']
  swimmer_id = badge_hash['swimmer_id']
  team_id = badge_hash['team_id']
  
  # Guard: skip if missing required IDs
  return unless swimmer_id && team_id
  
  # Guard: skip if already matched (pre-matching did the work\!)
  if badge_id.present?
    Rails.logger.debug { "[Main] Badge ID=#{badge_id} already exists, skipping" }
    return
  end
  
  # Simple create - category_type_id already calculated in phase 3\!
  badge = GogglesDb::Badge.create\!(
    swimmer_id: swimmer_id,
    team_id: team_id,
    season_id: @season_id,
    category_type_id: badge_hash['category_type_id']  # Pre-calculated\!
  )
  
  @sql_log << SqlMaker.new(row: badge).log_insert
  @stats[:badges_created] += 1
end
```

### Relay commits

Implemented: `Committers::RelayResults` (relay results, relay swimmers, relay laps, relay overwrite plan) with `RelayPrograms`, `RelayOverwrite` and `RelayCounters`; see *Relays* in Phase 5.

### Transaction Safety
```ruby
def commit_all
  ActiveRecord::Base.transaction do
    commit_phase1_entities  # Cities, pools, meetings, sessions
    commit_phase2_entities  # Teams, affiliations
    commit_phase3_entities  # Swimmers, badges
    commit_phase4_entities  # Meeting events
    commit_phase5_entities  # Individual results, laps, relays
  end
rescue ActiveRecord::RecordInvalid => e
  Rails.logger.error("[Main] Transaction rolled back: #{e.message}")
  raise  # Re-raise to trigger rollback
end
```

### Swimmers under two keys (0.20.12)
`commit_phase3_entities` commits the swimmers bound to a DB swimmer first, then the new ones with a gender, then the
others (`Main#commit_order`, stable). Before inserting a new swimmer, `Committers::Swimmer` looks for a key already
committed in this run that is the same swimmer (`DataFix::SharedSwimmerIds.same_swimmer?`, teams resolved by the team
committer, gender equal or missing on one side): the new key then takes that id instead of a second insert, which the
DB key `name_and_year` refused and rolled the whole commit back (meeting 20186: `Duplicate entry 'CASSANELLI
DANIELA-2006'`). The SQL log gets a comment line, the report the count "Swimmers printed under two keys, created once"
(`swimmers_same_as`); the badge of the second key finds the badge of the first (same season, swimmer and team).
Homonyms on two different teams are still two inserts (and the DB key still stops the second).

### SQL Log Format
Uses existing `SqlMaker` utility:
```sql
-- INSERT example
INSERT INTO `teams` (`id`,`name`,`editable_name`,`city_id`,`created_at`,`updated_at`) VALUES (123,'CSI OBER FERRARI','CSI Ober Ferrari',101,'2025-11-10 22:00:00','2025-11-10 22:00:00');

-- UPDATE example  
UPDATE `meetings` SET `header_date`='2025-06-24' WHERE `id`=456;
```

---

## Common Patterns

### Fuzzy Matching (Teams, Swimmers)
Uses Jaro-Winkler algorithm with configurable thresholds:
```ruby
def fuzzy_match_team(name)
  candidates = GogglesDb::Team.all
  best_match = nil
  best_score = 0.0
  
  candidates.each do |team|
    score = JaroWinkler.distance(name.upcase, team.name.upcase)
    if score > best_score
      best_score = score
      best_match = team
    end
  end
  
  # Auto-assign if confidence ≥60%
  return { team: best_match, score: best_score, auto: true } if best_score >= 0.60
  return { team: best_match, score: best_score, auto: false }
end
```

### Import Key Generation
Consistent pattern across all temp tables:
```ruby
def build_import_key(meeting_code, session_order, event_code, swimmer_key)
  "#{meeting_code}-#{session_order}-#{event_code}-#{swimmer_key}"
end
```

### Guard Clauses
Defensive programming prevents nil explosions:
```ruby
def commit_entity(entity_hash)
  # Guard: skip if missing required IDs
  return unless entity_hash['required_id'].present?
  
  # Guard: skip if already committed
  return if entity_hash['entity_id'].present?
  
  # Safe to proceed
  create_entity\!(entity_hash)
end
```

---

## Testing

### Specs by Phase
```bash
# Phase-specific controller specs
bundle exec rspec spec/requests/data_fix_controller_phase1_spec.rb
bundle exec rspec spec/requests/data_fix_controller_phase2_spec.rb
bundle exec rspec spec/requests/data_fix_controller_phase3_spec.rb

# Solver specs
bundle exec rspec spec/strategies/import/solvers/

# Committer specs
bundle exec rspec spec/strategies/import/committers/
```

### Browser Testing
```bash
rails server
# Navigate to: http://localhost:3000/data_fix/add_session
# Upload JSON file and step through phases
```

### Relay Test File
**Path**: `crawler/data/results.new/242/2024-12-06-Campionati_Italiani_Invernali_di_Nuoto_Unipol-4x50sl-l4.json`

**Expected Phase 4 Output**:
- 1 session (not 23\!)
- 3 events: F, M, X
- All events matched to EventType with `relay: true`

---

## Next Steps

### To Complete Relay Support
1. **Phase5Populator** - Add `populate_relay_results` method (4-6 hours)
2. **Phase 5 UI** - Create relay card partials (3-4 hours)
3. **Phase 6 Commits** - Add relay commit methods (6-8 hours)

See [plans/PHASE6_RELAY_COMPLETION_ROADMAP.md](./plans/PHASE6_RELAY_COMPLETION_ROADMAP.md) for complete roadmap.

### Future Enhancements
- [ ] Performance optimization for large meetings (10,000+ results)
- [ ] Real-time progress updates via ActionCable (partially done)

---

**For more details**, see:
- [README.md](./README.md) - Main documentation index
- [TECHNICAL.md](./TECHNICAL.md) - Architecture patterns
- [RELAY_IMPLEMENTATION.md](./RELAY_IMPLEMENTATION.md) - Relay-specific details
- [plans/](./plans/) - Active implementation plans

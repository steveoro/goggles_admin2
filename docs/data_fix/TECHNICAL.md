# Technical Architecture & Patterns

**Last Updated**: 2025-11-10  
**Version**: 2.0 - Pre-Matching Pattern Established

This document describes the technical architecture, design patterns, and implementation details of the Data-Fix pipeline.

---

## Core Architecture Principles

### 1. "Solve Early, Commit Later"

**Philosophy**: All matching, calculation, and validation happens during phase building, not at commit time.

**Benefits**:
- **User sees errors immediately** during phase review (not after hours of processing)
- **Commit layer is pure persistence** - no business logic
- **77% less code** in Phase 6
- **93% fewer database queries** during commit

**Example**:
```ruby
# OLD (v1.0) - Matching at commit time
def commit_badge(badge_hash)
  swimmer = Swimmer.find_by(...)  # DB query
  team = Team.find_by(...)        # DB query
  category = calculate_category(...) # Computation
  affiliation = TeamAffiliation.find_by(...)  # DB query
  
  Badge.create\!(swimmer:, team:, category:, affiliation:)
end

# NEW (v2.0) - Matching at build time
def commit_badge(badge_hash)
  return if badge_hash['badge_id'].present?  # Already matched\!
  Badge.create\!(badge_hash.slice(...))       # Simple insert
end
```

### Phase 1 Source Category Recompute

The Phase 1 category action is implemented as a service boundary rather than controller-level JSON mutation. It validates a non-empty LT4 `swimmers` array, computes individual categories with the reviewed Phase 1 date/season, and traverses non-relay result references. `PdfResults::CategoriesCache` stores plain season-scoped snapshots in `Rails.cache`; all in-scope import callers accept an injected cache and reuse the same object when provided.

Progress is emitted through `ImportStatusChannel` for each swimmer, with the request's progress sink (see *Progress* below). The source is first written to a temporary sibling, then the current working file is renamed to a never-overwritten `.orig.json`/numbered backup before the temporary file is atomically moved into place. Only after a successful replacement are Phase 3–5 JSON files and source-scoped temporary import rows deleted; Phase 1/2 remain available.

### 2. Hybrid Storage Strategy

**Problem**: Phase 5 can have 10,000+ results with 50,000+ laps - JSON files would be 10-50 MB.

**Solution**: Use appropriate storage for each phase's data size:

| Phase | Data Size | Storage | Reason |
|-------|-----------|---------|--------|
| 1-4 | Small (KB) | JSON files | Easy to review, version control friendly |
| 5 | Large (MB) | DB tables | Indexed queries, pagination, incremental updates |
| 6 | N/A | Production DB | Final persistence |

**Implementation**:
```ruby
# Phase 4 (Events) - JSON
File.write(phase4_path, JSON.pretty_generate(events_data))

# Phase 5 (Results) - DB tables
GogglesDb::DataImportMeetingIndividualResult.create\!(
  import_key: key,
  swimmer_id: swimmer_id,
  timing: timing,
  # ... 20+ fields
)
```

### 3. Self-Contained Phase Files

**Principle**: Each phase file contains all IDs needed for the next phase.

**No cross-phase lookups at commit**: Phase 6 reads sequentially, never looks back.

**Example Phase Flow**:
```
Phase 1 → meeting_id: 123, meeting_session_id: 456
Phase 2 → (loads phase1) → team_id: 789, team_affiliation_id: 999
Phase 3 → (loads phase1+2) → swimmer_id: 111, badge_id: 222, category_type_id: 333
Phase 4 → (loads phase1) → event_type_id: 444, meeting_event_id: 555
Phase 5 → (loads phase1-4) → Populates DB with all IDs linked
Phase 6 → (reads JSON 1-4 + DB 5) → Commits sequentially
```

### 4. Guard Clauses Everywhere

**Principle**: Fail gracefully when data is missing.

**Pattern**:
```ruby
def process_entity(data)
  # Guard: skip if required data missing
  return unless data['required_field'].present?
  
  # Guard: skip if already processed
  return if data['entity_id'].present?
  
  # Safe to proceed
  perform_operation(data)
end
```

---

## Pipeline runner (phase 09)

`DataFix::Pipeline` (`app/services/data_fix/pipeline.rb`, plus `pipeline/{recipes,digests,summary}.rb`) owns the
orchestration of one source (its canonical LT4 working copy). The review actions are thin callers:
`ensure_phase_file!` → `pipeline.build_phase!(n, force: true, strict_upstream: false)` when the file is missing,
incomplete (`build_needed?`: no `teams` / `swimmers` list) or on rescan; Step 5 also rebuilds a stale phase 5 that
holds no edits or fixes (every reconciliation choice is an edit; the build keeps the reconciliation switches and
choices, so default actions never hold the rebuild back).

```ruby
pipeline = DataFix::Pipeline.for(source_path, progress: Import::Progress::Cable.new, actor: :operator, user_id: 1)
pipeline.build_phase!(3, force: false)   # => DataFix::Verdict; EditedPhaseError / MissingUpstreamError / LeaseBusyError
pipeline.prepare!(up_to: 5)              # builds missing + stale unedited phases, stops at a stale edited one
pipeline.verdict(5)                      # cached in Ops::PhaseVerdict by a fingerprint of the files it reads
pipeline.stale?(5)                       # [] or [{ 'upstream' => 4, 'what' => 'events', 'key' => 'p4' }]
pipeline.edited?(2); pipeline.mark_edited!(2, action: 'update_phase2_team'); pipeline.restamp!(3, keys: ['p2'])
pipeline.summary                         # Pipeline::Summary: verdicts + stage (stored on Ops::PipelineSource)
pipeline.invalidate!(phases: [3, 4, 5], reason: :categories_normalized)  # the only path deleting phase files
pipeline.refresh_new_entities!           # re-resolves only the nil-id teams / swimmers (keeps the meeting-roster flags)
```

- **Recipes** (`Pipeline::Recipes`): Phase1Solver, TeamSolver, SwimmerSolver, EventSolver, Phase5Populator (+
  `DataFix::ResultVerifier`, then the reconciliation blocks refresh `DataFix::OverwriteMetadata.refresh_phase5!` (the
  individual block, then the relay block), see *Reconciliation block* below, and last the rank step
  `Import::Phase5Steps::ProgramRanks.refresh!`, see *Phase 5 steps* below). Post-build: the Phase 2 <=> 3 harmonizer after a Phase 2 or 3 build, and after a
  Phase 2 save. Every build passes the pipeline's own sink to the solvers and the populator (`Recipes.progress_option`):
  an interactive request its `Import::Progress::Cable`; jobs `Import::Progress::Null` / `Import::Progress::Ops`
  (throttled ops row): **no job broadcasts on ImportStatusChannel**.
- **Progress** (interactive requests): `DataFix::BaseController#progress_sink` is one `Import::Progress::Cable` per
  request (scope: the source base name), the only place creating a Cable: every `progress:` default (pipeline,
  solvers, populator, committer) is `Import::Progress.default`, a Null sink. Each tick broadcasts
  `{ op, seq, scope, msg, progress, total }` (`op`: one id per operation, `seq` from 1); the `finish_progress`
  around_action sends `{ op, state: 'done' }` once the action ends (also on an exception or a rescued failure), only
  when a tick was sent: a review GET that builds nothing broadcasts nothing. `done` closes the operation (a later
  tick starts a new op). The long silent steps tick too (the post-build harmonizer, `ResultVerifier#verify_all!`
  every 25 rows). The progress strip under the top bar (`Shell::ProgressStripComponent`,
  `progress_strip_controller.js`) shows the ticks as an overlay that never moves the page and lets the clicks
  through (except on its ×): a new `op` starts over, an older or repeated `seq` and any tick of a finished op are
  ignored; it hides on `done`, before Turbo caches the page, and after 60 s without a message (a safety net; the
  value lives only in `Shell::ProgressStripComponent::SILENCE_DELAY`). The layout turns off Turbo's hover prefetch
  (`turbo-prefetch` meta): review GETs may build phases or write metadata.
- **Edit markers** (in the phase file `_meta`, authoritative; mirrored in `Ops::PhaseVerdict#operator_edited_at`):
  `built` = `{ by: auto|operator|adopted, at, digest, inputs, db_generation }`, `operator_edit` =
  `{ at, user_id, actions (last 20) }`. `edited?` is true with an `operator_edit`, a data digest differing from
  `built.digest` (hand edits), or no `built` stamp: **files without a stamp are adopted as edited**. The digest
  excludes `_meta` (retry flag, reconciliation snapshot). Runner writes (cascades, harmonizer) call `restamp!`.
  `BaseController#mark_phase_edited!` (after_action) maps every mutating action to its phase
  (`BaseController::EDIT_ACTIONS`) and runs only after a successful response.
- **Inputs / staleness** (`Pipeline::Digests`): per-upstream SHA256 projections, so unrelated edits do not cascade
  (P3: P1 header date + season, P2 team ids/affiliations; P4: P1 meeting + session ids; P5: P1-P4 ids and events,
  plus `p3_programs`, the gender and category of every Step 3 swimmer; all: source sha256 + season). The Step 3 save
  restamps only `p3` after `DataFix::SwimmerCascade` has carried the swimmer ids, key and badge into the staged rows:
  a gender or category set after the build changes the program of the swimmer's results, so `p3_programs` leaves
  Phase 5 stale and Step 5 rebuilds it when opened (a Phase 5 stamped before 0.20.5 has no `p3_programs` and is not
  judged on it). New entities become stale (`db`) after a local commit bumps
  `Ops::Setting['data_fix.db_generation']`.
- **Review GETs** write no user-facing phase data. The only GET writes are idempotent `_meta` syncs made once per file
  (`settle!`: retry flag, adopted stamp), the harmonizer's new conflict hints (re-stamped), and the reconciliation
  block of Step 5 and of the commit summary when it is missing, malformed or pre-v4 (refreshed as below,
  `BaseController#review_overwrite_block`; a result-free source shows the defaults and writes nothing).
- **Reconciliation block** (`_meta.individual_result_overwrite` of `phase5.json`: `correction_enabled`,
  `purge_enabled`, `snapshot` v5 with one candidate per source MIR id; `DataFix::OverwriteMetadata`; the relay twin
  `_meta.relay_result_overwrite` is described under *Relay reconciliation* below):
  `refresh_overwrite` rediscovers the candidates (`IndividualResultOverwriteReconciler#discover`) and keeps the two
  switches plus every operator choice (an action differing from the default of its stored row, carried by id while
  `validate_action_for_candidate!` still accepts it; a deletion's merge flag only while its merge target is
  unchanged); other rows take their default, a malformed snapshot carries no choice. It runs at the end of every
  Phase 5 build (after populate + verify, inside the build lease, before the build stamp: interactive and
  `DataFixPrepareJob` builds alike, so an unattended commit carries the corrections; a result-free source is left
  without a block), on every Step 5 toggle (either mode) and on a Step 5 or commit summary GET without a current
  block (a Phase 5 built before 0.10.109; a malformed one is rebuilt keeping its switches, with a warning). Every
  write (`store_overwrite!`, also used by the JSON choice endpoints) re-reads the file and replaces only that block,
  under the build lease; every block change (a switch, an action, a bulk button), Verify, Verify all and "Fix with this"
  re-run the rank step under the same lease: while a build holds it a review GET writes nothing (Step 5 renders the block refreshed in
  memory), the JSON endpoints answer 409, the toggle an alert.
  A `_meta` write is never an edit nor a staleness. Read paths (verdict, commit summary, commit click) read a
  malformed block as none (`readable_overwrite`); `Import::CommitPreflight` blocks it (`overwrite_snapshot_invalid`;
  a snapshot older than v5 is `overwrite_snapshot_outdated`)
  and the committer fails closed on it. At commit (`commit_plan_for`, run by the preflight and by
  `Committers::Main`) only the rows with an action (correct / delete) are revalidated against a fresh discovery
  (scope, merge target, review classification): a kept row does nothing, so its drift never blocks. A row stored
  before v4 is compared only on the fields it stored, and a v2 row's guessed target state is replaced by the current
  one. A conflicted target can only be kept (correct and delete refused); the bulk "select all deletions" and
  "toggle flagged deletions" leave the correction rows and the conflicted targets unchanged.
- **Phase 5 steps** (`Import::Phase5Steps::*`, split out of `phase5_populator.rb`, which keeps the orchestration and
  `BINDING_VERSION`): `IndividualBinder` (individual bindings, version 2), `RelayStager` and `RelayBinder` (relays,
  `BINDING_VERSION` 6), `RankAssigner` (rank 0 for rows not valid for ranking, ranks of `heat` / `event` events),
  `ProgramRanks` with `RankPlan`, `RankGuard` and `RankNotes` (the rank check after the bindings and its
  `_meta.ranks` block), `StagingContext` (what the steps need from the populator). The outcome of a staged row
  (disqualified flag, code, note, out of race) is `Import::ResultOutcome`'s, for individual results and relays: a
  row is disqualified only when the source states it, a no-show keeps its printed marker as the note. The commit side is split the same
  way (`Import::Committers::`): `Main` (orchestration), `IndividualOverwrite`, `RelayOverwrite`, `RelayPrograms`,
  `RelayResults`, `RelayCounters`, `RelayBindingGuard`, `LapSweeper`, `ProgramSweeper`, `ResultReferences`,
  `RelayResultReferences`, `ResultUpdateRules`, `SourceKind`; the snapshot / action / validation layer shared by the
  two reconcilers is `DataFix::OverwriteSnapshot`. Ranks: one rule, `Recompute::CompetitionRanking` in Ruby (Phase 5)
  and `Recompute::WrongRanks` in SQL for the stored rows (`Recompute::Ranks`, `Health::ResultChecks::Ranks`), kept
  equal by `spec/strategies/recompute/wrong_ranks_spec.rb`; the guard leaves a program with valid DB rows the source
  lacks unchanged.
- **Relay reconciliation** (`_meta.relay_result_overwrite`, `DataFix::RelayResultOverwriteReconciler`): `correction_enabled`,
  `purge_enabled`, `snapshot` (`version` 5) with one candidate per stored relay: `target_state` (`target_unbound`,
  `target_bound`, `target_conflict`, `target_missing`), `pairing_step` (`time`, `tied_time`, `swimmers`, `leftover`),
  `provable_duplicate`, `review_reasons`, `action` (`keep`, `correct`, `delete`) and `merge`. Build order: populate,
  verify, individual overwrite, relay overwrite, ranks. Applied by `Committers::RelayOverwrite` (plan re-checked against a
  fresh discovery; stale entries refused; `RelayResultReferences::TABLES` is empty today). Preflight errors
  `relay_overwrite_snapshot_outdated`, `relay_overwrite_snapshot_invalid`, `relay_overwrite_deletions_referenced`, plus
  `relay_category_unresolved` and `relays_not_staged` (a relay left out of the staging; a warning with `relays_ack`,
  `Import::CommitPreflight::CONFIRMATIONS`, 0.20.56); warnings
  `relay_overwrite_purge_inactive`, `relay_overwrite_review_required`. Verdict issues `relay_overwrite_selected`,
  `relay_overwrite_correction_inactive`, `relay_overwrite_undecided`, `relay_overwrite_duplicate_risk` (review),
  `relay_overwrite_deletions_inactive` (info). `VERDICT_VERSION` is 4. Phase 5 counters: `_meta.populate` keys
  `binding_version`, `relay_bindings` (per step), `relay_results_matched`, `ambiguous_relay_bindings(_count)`,
  `relay_swimmer_conflicts(_count)`, `relay_categories` (counters `printed`, `computed`, `undivided`, `unresolved`,
  `inconsistent`, `gender_unresolved`, `not_staged`, with the lists of the first ones).
- **Verdicts** (`DataFix::Verdicts::Phase1..5`, statuses `unbuilt clean review blocked stale failed`; precedence
  failed > stale > blocked > review): phase 1 structure / retry / FIN link; phase 2-3 `DataFix::ReviewRules`
  (+ shares, incomplete new swimmers, orphan badges, relay legs); phase 4 event types and session orders; phase 5
  populate errors, collisions, parity, `IssueDetector`, nothing staged, `Import::CommitPreflight`,
  reconciliation actions, partial duplicates. Result-free sources: phases 2-5 clean when not built, phase 5 needs a valid Phase 1.
- **Lease**: `Ops::PipelineSource#acquire_lease!` (one conditional UPDATE, 10 minutes, re-entrant) around every build;
  without the ops DB the pipeline runs unleased and verdicts are computed on the fly.
- **Ops rows** (rebuildable by `rake ops:rebuild` → `DataFix::PipelineReconciler`): `pipeline_sources`,
  `phase_verdicts`; not rebuildable: `commit_reports`, `pipeline_runs`.

### Commit runner and job

- `POST data_fix/commit_phase6` (the summary's form and the Step 5 button): purge acknowledgement, the synchronous
  gates (`CommitRunner#precheck`), the ops DB check, `DataFix::Guards.check(:commit, acknowledged:)` (no-op-safe
  wrapper of `Drift::Gate` and `DbRestore::Lock`: block → refused, the summary links `/db_sync`; warn → the summary
  asks for the acknowledgement tick), `Import::CommitPreflight` (exact-name hits can be overridden with "Create
  anyway"); then a queued `Ops::CommitReport` (acknowledgement stored in its `preflight`) and
  `DataFixCommitJob.perform_later` — the job's only enqueue site.
- **Correction gate and rehearsal** (re-imports from a PDF extraction): the summary lazily loads the gate card
  (`GET data_fix/commit_gate`, `DataFix::CorrectionGate.cached`, ops snapshot keyed by a fingerprint of its inputs,
  15 minutes) and `POST commit_phase6` refuses a failed gate without `gate_ack=1`. "Rehearse commit"
  (`DataFix::CommitsController#rehearse_commit`) stores a request (`DataFix::CommitRehearsal`, ops snapshots
  `data_fix.rehearsal:<sha1>` and `data_fix.rehearsal_sql:<sha1>`) that `DataFixCommitJob` runs through
  `DataFix::CommitRunner#call(rehearse: true)`: the commit inside the transaction, then `RehearsalRollback`; no Outbox
  script, no archive. The purge acknowledgement (`purge_ack`) counts the individual and the relay deletions.
- `DataFixCommitJob` (`pipeline` queue, priority 0, `limits_concurrency key: 'local_db_writer'`, no retries, never
  raises): claims the report (queued → running), re-runs the guards and the preflight, then `DataFix::CommitRunner`
  (Main#commit_all with the Outbox `before_commit:` script, `CommitArchiver.finalize`, `datafix.*` event, the
  `data_fix.db_generation` bump, the post-commit health runs: `results` / `badges` ids stored on the report).
- The report (`DataFix::CommitReportsController`, native BS5) polls its status frame while queued / running and
  shows stats, the first error step, the log, the Outbox script and the season checks (lazy frame).

---

## Pre-Matching Pattern (v2.0)

### Overview

**What**: Resolve entity IDs during phase building instead of commit time.  
**When**: Phases 2, 3, 4  
**Why**: Faster commits, early error detection, simpler code

### Implementation

Each solver performs matching and stores the resolved ID in the phase file:

```ruby
# Generic pre-matching pattern
def build_entity_with_matching(entity_data)
  # 1. Build base entity structure
  entity_hash = { 'key' => key, 'name' => name, ... }
  
  # 2. Guard: skip if missing required data for matching
  return entity_hash unless can_match?(entity_data)
  
  # 3. Attempt to match existing entity
  existing = find_existing_entity(entity_data)
  entity_hash['entity_id'] = existing&.id
  
  # 4. Return with ID (or nil if not found)
  entity_hash
end
```

### Phase-Specific Examples

#### Phase 2: Team Affiliation
```ruby
def build_team_affiliation_entry(team_key, team_id)
  affiliation = {
    'team_key' => team_key,
    'season_id' => @season.id,
    'team_id' => team_id
  }
  
  return affiliation unless team_id  # Guard
  
  existing = GogglesDb::TeamAffiliation.find_by(
    season_id: @season.id,
    team_id: team_id
  )
  affiliation['team_affiliation_id'] = existing&.id
  affiliation
end
```

#### Phase 3: Badge + Category Calculation
```ruby
def build_badge_entry(swimmer_data, team_key)
  # Load dependencies
  meeting_date = @phase1_data.dig('meeting', 'header_date')
  team_id = find_team_id_from_phase2(team_key)
  swimmer_id = find_swimmer_id(swimmer_data)
  
  badge = {
    'swimmer_id' => swimmer_id,
    'team_id' => team_id,
    'season_id' => @season.id
  }
  
  # Calculate category (NEW in v2.0\!)
  category_type = GogglesDb::CategoriesCache.instance.for_swimmer(
    year_of_birth: swimmer_data['year_of_birth'],
    gender_code: swimmer_data['gender_type_code'],
    meeting_date: meeting_date
  )
  badge['category_type_id'] = category_type&.id
  
  # Match existing badge
  return badge unless swimmer_id && team_id  # Guard
  existing = GogglesDb::Badge.find_by(
    season_id: @season.id,
    swimmer_id: swimmer_id,
    team_id: team_id
  )
  badge['badge_id'] = existing&.id
  badge
end
```

`badge_id` means "exact `(season, swimmer, team)` match" only, and every re-resolution (Step 3 card save,
`Pipeline#sync_swimmer_badges!`, the Step 2 `TeamCascade`) recomputes it in place. A swimmer who already holds a badge
of the season on **another** team is handled apart by `DataFix::BadgeTeamChange` (computed in memory from the live
DB; see *Badge team changes* in PHASES.md): the only thing stored is the operator's `team_change_choice` on the badge
entry, with the facts it was made on, which the re-resolutions never remove. A choice whose facts changed is ignored.

#### Phase 4: Meeting Event
```ruby
def enhance_event_with_matching\!(event_hash, session_order)
  # Resolve session_id from phase1
  meeting_session_id = find_meeting_session_id_by_order(session_order)
  event_hash['meeting_session_id'] = meeting_session_id
  
  # Guard: skip if missing keys
  return unless meeting_session_id && event_hash['event_type_id']
  
  # Match existing meeting event
  existing = GogglesDb::MeetingEvent.find_by(
    meeting_session_id: meeting_session_id,
    event_type_id: event_hash['event_type_id']
  )
  event_hash['meeting_event_id'] = existing&.id
end
```

### Commit-Side Handling

Phase 6 checks for pre-matched IDs and skips if present:

```ruby
def commit_team_affiliation(affiliation_hash:)
  team_affiliation_id = affiliation_hash['team_affiliation_id']
  
  # If already matched, nothing to do\!
  if team_affiliation_id.present?
    Rails.logger.debug { "[Main] TeamAffiliation #{team_affiliation_id} exists, skipping" }
    return
  end
  
  # Only create if not pre-matched
  GogglesDb::TeamAffiliation.create\!(
    team_id: affiliation_hash['team_id'],
    season_id: affiliation_hash['season_id']
  )
end
```

---

## Fuzzy Matching

### Algorithm: Jaro-Winkler Distance

**Why Jaro-Winkler?**
- Better for short strings (team/swimmer names)
- Weights matches at the start of strings higher
- Returns 0.0-1.0 similarity score

**Implementation**:
```ruby
require 'jaro_winkler'

def fuzzy_match_team(search_name)
  candidates = GogglesDb::Team.all
  
  best_match = nil
  best_score = 0.0
  
  candidates.each do |team|
    score = JaroWinkler.distance(
      normalize_name(search_name),
      normalize_name(team.name)
    )
    
    if score > best_score
      best_score = score
      best_match = team
    end
  end
  
  {
    team: best_match,
    score: best_score,
    auto_assignable: best_score >= 0.60  # 60% threshold
  }
end

def normalize_name(name)
  name.to_s.upcase.strip
end
```

### Thresholds

| Entity | Auto-Assign Threshold | Manual Review Range |
|--------|----------------------|---------------------|
| Teams | ≥60% | 40-60% shown as candidates |
| Swimmers | ≥70% (with YOB match) | 50-70% shown as candidates |

**Color Coding in UI**:
- **Green** (≥threshold): Auto-assigned, user can override
- **Yellow** (below threshold): Requires manual selection
- **White**: No match found, will create new entity

---

## Import Key Pattern

### Purpose
Unique identifier for temporary table records, enabling:
- O(1) lookups without sequential IDs
- Deduplication
- Matching across multiple sources

### Format
```
"<meeting_code>-<session_order>-<event_code>-<entity_key>"
```

### Examples

**Individual Result**:
```ruby
meeting_code = "regcsi"
session_order = 1
event_code = "200RA"
swimmer_key = "ROSSI|MARIO|1978"

import_key = "regcsi-1-200RA-ROSSI|MARIO|1978"
```

**Relay Result** (`GogglesDb::DataImportMeetingRelayResult.build_import_key`: program key, team key, time):
```ruby
import_key = "1-S4X50MI-120-159-F/CSI OBER FERRARI-2'53.55"
# the second relay of the team with the same key (same program and time) gets a suffix, in source order:
import_key = "1-S4X50MI-120-159-F/CSI OBER FERRARI-2'53.55#2"
```

### Implementation
```ruby
module GogglesDb
  class DataImportMeetingIndividualResult < ApplicationRecord
    def self.build_import_key(program_key, swimmer_key)
      "#{program_key}-#{swimmer_key}"
    end
    
    # Unique index in migration:
    # add_index :data_import_meeting_individual_results, :import_key, unique: true
  end
end
```

---

## Relay Event Processing (v2.1)

### Challenge

**Problem**: Italian Microplus relay files have unusual structure:
- 23 separate sections (one per heat)
- Each section has only relay: true flag
- Event details in Italian titles: "4x50 m Misti Femminile"
- Gender scattered across sections (F, M, X)

**Bad Outcome**: 23 sessions with unmatched events

### Solution

**Relay-Only File Detection**:
```ruby
all_relay = data_hash['sections'].all? do |sec|
  rows = sec['rows'] || []
  rows.any? { |row| row['relay'] == true }
end
```

**If relay-only, special processing**:
1. Group ALL sections into ONE session
2. Parse event details from Italian title
3. Deduplicate by gender (F, M, X)
4. Create 3 events total (one per gender)

**Title Parsing**:
```ruby
def parse_relay_event_from_title(title, fin_sesso)
  # "4x50 m Misti" → [200, "MI", "S4X50MI"]
  match = title.match(/(\d+)\s*[xX]\s*(\d+)\s*m/i)
  return [nil, nil, nil] unless match
  
  participants = match[1].to_i  # 4
  phase_length = match[2].to_i  # 50
  total_distance = participants * phase_length  # 200
  
  stroke_code = if title =~ /misti|medley/i
                  'MI'  # Mixed relay
                elsif title =~ /stile\s*libero|freestyle/i
                  'SL'  # Freestyle
                # ... other strokes
                end
  
  gender_prefix = (fin_sesso.to_s.upcase == 'X') ? 'M' : 'S'
  event_code = "#{gender_prefix}#{participants}X#{phase_length}#{stroke_code}"
  
  [total_distance, stroke_code, event_code]
end
```

**Event Type Matching**:
```ruby
def find_relay_event_type_id(event_code, gender)
  GogglesDb::EventType.find_by(
    code: event_code,
    relay: true
  )&.id
end
```

**Result**:
```
Before: 23 sections → 23 sessions, 0-23 unmatched events
After:  23 sections → 1 session, 3 events (F/M/X), all matched\!
```

---

## Timing Handling

### Challenge: Delta vs From-Start

**Source Data**: Microplus provides cumulative timing ("from start")
**Database Needs**: Both delta (lap split) and cumulative

**Example**:
```
Lap 1: 00:30.00 from start → delta: 00:30.00
Lap 2: 01:02.50 from start → delta: 00:32.50
Lap 3: 01:35.00 from start → delta: 00:32.50
Lap 4: 02:08.12 from start → delta: 00:33.12
```

### Solution: Dual Column Storage

**Migration** (goggles_db):
```ruby
add_column :data_import_laps, :minutes_from_start, :integer
add_column :data_import_laps, :seconds_from_start, :integer
add_column :data_import_laps, :hundredths_from_start, :integer
```

**Computation**:
```ruby
def compute_lap_timings(laps)
  previous_timing = Timing.new(0)
  
  laps.each do |lap|
    from_start = Timing.new(lap['timing'])
    delta = from_start - previous_timing
    
    lap['reaction_time'] = delta.to_hundredths  # Delta
    lap['minutes'] = delta.minutes
    lap['seconds'] = delta.seconds
    lap['hundredths'] = delta.hundredths
    
    lap['minutes_from_start'] = from_start.minutes  # Cumulative
    lap['seconds_from_start'] = from_start.seconds
    lap['hundredths_from_start'] = from_start.hundredths
    
    previous_timing = from_start
  end
end
```

---

## Error Handling

### Graceful Degradation

**Principle**: Never crash the entire process due to one bad record.

**Pattern**:
```ruby
def process_batch(records)
  records.each do |record|
    begin
      process_record(record)
      @stats[:success] += 1
    rescue StandardError => e
      @stats[:errors] << "Record #{record['key']}: #{e.message}"
      Rails.logger.error("[Processor] ERROR: #{e.message}")
      # Continue with next record
    end
  end
end
```

### Transaction Safety (Phase 6)

**All-or-nothing commit**:
```ruby
def commit_all
  ActiveRecord::Base.transaction do
    commit_phase1_entities
    commit_phase2_entities
    commit_phase3_entities
    commit_phase4_entities
    commit_phase5_entities
  end
rescue ActiveRecord::RecordInvalid => e
  @stats[:errors] << e.message
  Rails.logger.error("[Main] Transaction rolled back: #{e.message}")
  raise  # Re-raise to trigger rollback
end
```

**Benefit**: Database is never in partial state - either all entities commit or none do.

**A swimmer under two keys is inserted once** (0.20.12, `Committers::Swimmer`, `DataFix::SharedSwimmerIds`): a new
swimmer whose key is the same swimmer as a key already committed in the run (same names and year, gender equal or
missing, teams resolved to one team id by the team committer: a team name cut at two widths) takes that key's id. A
unique-key failure on `swimmers.name_and_year` used to roll the whole commit back (meeting 20186).

**The production replay fails closed too.** goggles_main replays the SQL log inside one transaction through the
`mariadb` client, which stops at the first error (the transaction is then rolled back). A statement whose safety
depends on production rows must therefore *raise* when they changed, not silently match nothing: the badge move of a
team change (0.10.111) is preceded by `Maintenance::BadgeReferences.move_guard_sql`, i.e.
`SET @badge_move_guard = (SELECT 1 UNION ALL SELECT 1 FROM DUAL WHERE <the badge is gone or on another team, or anything
but this meeting's results uses it, or a cup of the old team enlists the swimmer>);`. When a condition holds the
scalar subquery returns two rows (error 1242) and the replay stops before anything is written. (A `DO (...)` would not
do: MariaDB turns the errors of a `DO` into warnings.)

---

## Performance Optimizations

### 1. Eager Loading

**Problem**: N+1 queries when displaying results
```ruby
# BAD
results.each do |result|
  puts result.swimmer.name  # Query per result\!
end
```

**Solution**: Eager load associations
```ruby
# GOOD
results = DataImportMeetingIndividualResult
  .includes(:swimmer, :team, :laps)
  .where(season_id: season_id)

results.each do |result|
  puts result.swimmer.name  # No additional queries
end
```

### 2. Indexed Lookups

**Import Key Index**:
```ruby
add_index :data_import_meeting_individual_results, :import_key, unique: true
```

**Composite Indexes**:
```ruby
add_index :badges, [:season_id, :swimmer_id, :team_id], unique: true
add_index :meeting_events, [:meeting_session_id, :event_type_id], unique: true
```

### 3. Batch Inserts

For large datasets, use `insert_all`:
```ruby
# Instead of:
laps.each { |lap| DataImportLap.create\!(lap) }

# Use:
DataImportLap.insert_all(laps)  # Single query
```

### 4. Pagination

For UI display:
```ruby
@results = DataImportMeetingIndividualResult
  .where(season_id: season_id)
  .page(params[:page])
  .per(50)
```

---

## Testing Patterns

### Unit Tests (Solvers)

**Pattern**: Test with minimal fixtures
```ruby
RSpec.describe Import::Solvers::TeamSolver do
  let(:season) { create(:season) }
  let(:solver) { described_class.new(season: season) }
  
  it 'matches existing teams' do
    existing_team = create(:team, name: 'CSI OBER FERRARI')
    
    result = solver.match_team('csi ober ferrari')
    
    expect(result[:team]).to eq(existing_team)
    expect(result[:score]).to be >= 0.9
  end
end
```

### Integration Tests (Controller)

**Pattern**: Test full workflow
```ruby
RSpec.describe DataFixController, type: :request do
  let(:source_file) { fixture_file_upload('sample_meeting.json') }
  
  it 'processes all phases' do
    post data_fix_add_session_path, params: { source_file: source_file }
    
    expect(response).to redirect_to(data_fix_review_sessions_path)
    expect(Meeting.count).to eq(1)
    expect(MeetingSession.count).to be > 0
  end
end
```

### Temporary Test Scripts

For quick verification during development:
```ruby
# /tmp/test_event_solver.rb
require_relative 'config/environment'

season = GogglesDb::Season.find(242)
solver = Import::Solvers::EventSolver.new(season: season)

source_path = 'crawler/data/results.new/242/relay-file.json'
solver.build\!(source_path: source_path, lt_format: 4)

phase4_path = source_path.gsub('.json', '-phase4.json')
data = JSON.parse(File.read(phase4_path))

puts "Sessions: #{data['data']['sessions'].size}"
puts "Events: #{data['data']['sessions'].sum { |s| s['events'].size }}"
```

---

## File Organization

### Solvers
`app/strategies/import/solvers/`
- `phase1_solver.rb` - Meeting & sessions
- `team_solver.rb` - Teams (Phase 2)
- `swimmer_solver.rb` - Swimmers & badges (Phase 3)
- `event_solver.rb` - Events (Phase 4)
- `result_solver.rb` - Results summary (Phase 5a)

### Populators
`app/strategies/import/`
- `phase5_populator.rb` - DB table population (Phase 5b)

### Phase 5 steps
`app/strategies/import/phase5_steps/`
- `individual_binder.rb`, `relay_stager.rb`, `relay_binder.rb`, `rank_assigner.rb`, `program_ranks.rb` (+ `rank_plan.rb`, `rank_guard.rb`, `rank_notes.rb`), `staging_context.rb`

### Committers
`app/strategies/import/committers/`
- `main.rb` - Phase 6 orchestrator
- `individual_overwrite.rb`, `relay_overwrite.rb`, `relay_programs.rb`, `relay_results.rb`, `lap_sweeper.rb`, `program_sweeper.rb`, `result_update_rules.rb`, ... (one file per entity or collaborator)

### Services
`app/services/`
- `phase_file_manager.rb` - Phase JSON read/write
- `phase3/relay_enrichment_detector.rb` - Relay swimmer detection
- `phase3/relay_merge_service.rb` - Merge auxiliary phase3 files

### Views
`app/views/data_fix/`
- `review_sessions_v2.html.haml` - Phase 1 UI
- `review_teams.html.haml` - Phase 2 UI
- `review_swimmers_v2.html.haml` - Phase 3 UI
- `review_events_v2.html.haml` - Phase 4 UI
- `review_results_v2.html.haml` - Phase 5 UI

---

**For implementation examples**, see [PHASES.md](./PHASES.md)  
**For relay-specific details**, see [RELAY_IMPLEMENTATION.md](./RELAY_IMPLEMENTATION.md)  
**For current status**, see [README.md](./README.md)

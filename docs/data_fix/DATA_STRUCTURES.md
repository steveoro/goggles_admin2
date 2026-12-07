# Data-Fix: Data Structures Reference

Comprehensive reference for most data structures used in the Data-Fix pipeline, from source JSON through phase files to database tables.

**Last Updated**: 2025-11-24
**Version**: 3.0

---

## Source Data Formats

### Layout Type 4 (LT4) - Microplus Format

The primary source format used by the Microplus timing system.

#### Individual Result Structure

- events[] -> 1 object per event, containing event details, gender and category, each in dedicated fields
- in each event: results[] -> 1 object per result, usually containing lap data
- in each result: laps[] -> 1 object per lap data, present only if eventLength (in meters) > 50

Hierarchical structure can be examined using our custom script `bin/json_tree_viewer.py`.
Example output:

```
$ bin/json_tree_viewer.py crawler/data/results.new/242/2025-06-24-Campionati_Italiani_di_Nuoto_Master_Herbalife-800SL-l4.json

# (Output corrected as the script mistakes hyphenated names as field-separated keys; in any case it works perfectly as a quick reference to the tree structure in the datafile)

[root]
     +--- competitionType
     +--- dates
     +--- events
     |   +--- [0]
     |       +--- eventCode
     |       +--- eventDescription
     |       +--- eventGender
     |       +--- eventLength
     |       +--- eventStroke
     |       +--- relay
     |       +--- results
     |           +--- [0]
     |               +--- category
     |               +--- heat
     |               +--- heat_position
     |               +--- lane
     |               +--- laps
     |               |   +--- [0]
     |               |       +--- delta
     |               |       +--- distance
     |               |       +--- position
     |               |       +--- timing
     |               +--- nation
     |               +--- ranking
     |               +--- swimmer
     |               +--- team
     |               +--- timing
     +--- layoutType
     +--- manifestURL (optional)
     +--- meetingName
     +--- meetingURL
     +--- place
     +--- seasonId
     +--- swimmers
     |   +--- "<fld1>|<fld2>|<fld3>|<fld4>|<fld5>" (ex.: "F|MARCA|Rossi|1949|Swimmo Sporting Club")
     |       +--- category
     |       +--- firstName
     |       +--- gender
     |       +--- lastName
     |       +--- team
     |       +--- year
     +--- teams
     |   +--- "<fld1>" (ex.: "Swimmo Sporting Club")
     |   |   +--- name
     +--- title
```

---

#### Category Recompute Source Rules

The Phase 1 recomputation action requires the LT4 root `swimmers` value to be a non-empty array of swimmer hashes. It recalculates each individual `category` from `year_of_birth`, gender, reviewed Phase 1 `header_date`, and season, then updates uniquely matched non-relay `events[].results[].category` values. Relay/aggregate categories and ambiguous or incomplete matches are left unchanged.

Before writing changes, the current working source is preserved as `<basename>.orig.json`; subsequent runs use `<basename>.orig-2.json`, `<basename>.orig-3.json`, and so on without overwriting earlier backups. Successful rewrites remove only Phase 3–5 files and source-scoped `data_import_*` rows.

#### Relay Result Structure

Same hierarchical structure as LT4 individual results, with the only major difference being that the swimmer key may not have the leading gender when only relay results are crawled (i.e., the gender prefix field is omitted from the swimmer key).

These "incomplete" swimmer dictionaries may be integrated during the data-fix procedure using information from the swimmers section from other data-files crawled from the same competition (e.g.,from individual results data files).

```
$ bin/json_tree_viewer.py crawler/data/results.new/242/2025-06-24-Campionati_Italiani_di_Nuoto_Master_Herbalife-4X50MI-l4.json
[root]
     +--- competitionType
     +--- dates
     +--- events
     |   +--- [0]
     |       +--- eventCode
     |       +--- eventDescription
     |       +--- eventGender
     |       +--- eventLength
     |       +--- eventStroke
     |       +--- relay
     |       +--- results
     |           +--- [0]
     |               +--- category
     |               +--- heat
     |               +--- heat_position
     |               +--- lane
     |               +--- laps
     |               |   +--- [0]
     |               |       +--- delta
     |               |       +--- distance
     |               |       +--- swimmer
     |               +--- ranking
     |               +--- relay
     |               +--- relay_name
     |               +--- team
     |               +--- timing
     +--- layoutType
     +--- manifestURL (optional)
     +--- meetingName
     +--- meetingURL
     +--- place
     +--- seasonId
     +--- swimmers
     |   +--- "<fld1>|<fld2>|<fld3>|<fld4>" (ex.: "FRISCO|Frengo|1938|Johnny Swimmer Klub" - if the gender is missing or unknown, the total number of fields is 4)
     |   |   +--- firstName
     |   |   +--- gender
     |   |   +--- lastName
     |   |   +--- team
     |   |   +--- year
     |   +--- "<fld1>|<fld2>|<fld3>|<fld4>|<fld5>" (ex.: "F|FRISCO|Frenga|2002|G.P. Super Cup" - when the gender is known, 5 fields in total)
     |       +--- firstName
     |       +--- gender
     |       +--- lastName
     |       +--- team
     |       +--- year
     +--- teams
     |   +--- "<fld1>" (ex.: "G.P. Nuoto Mira")
     |   |   +--- name
     +--- title
```

---

### Layout Type 2 (LT2) - FIN result crawler

Usually created by the FIN result crawler, these are also generated from parsing PDF result files.

Note that the legacy data-fix process usually handles the following raw structure, but after each step, it appends to the same data file its own arrays of serialized entities as additional keys under the same root object. This inevitable will alter the source file making it extremely large and difficult to manage for competitions with many events and results.

(Example: step 2 will add to the root object the "team" key - note the singular - pointing to the dictionary of serialized team entities reviewed by the operator; step 3 will add the "swimmer" dictionary, and so on...)

#### LT2 - Individual Result Structure

- sections[] -> 1 section per event, section header with event details, gender and category
- rows[] -> 1 row per result, usually lap data is missing

*Concrete example:*

```json
{
  "sections": [
    {
      "title": "200 m Stile Libero - M45",
      "fin_sigla_categoria": "M45",
      "fin_sesso": "M",
      "rows": [
        {
          "pos": "1",
          "name": "ROSSI MARIO",
          "year": "1978",
          "team": "CSI OBER FERRARI",
          "timing": "2'05.45",
          "score": "812,45",
          "laps": [
            {"distance": "50m", "timing": "28.45"},
            {"distance": "100m", "timing": "30.12"},
            {"distance": "150m", "timing": "31.88"},
            {"distance": "200m", "timing": "35.00"}
          ]
        }
      ]
    }
  ]
}
```

**Field Reference**:

- `title`: Event description (Italian format)
- `fin_sigla_categoria`: FIN category code (e.g., "M45", "U25")
- `fin_sesso`: Gender code ("M", "F", "X" for mixed)
- `pos`: Ranking position or status ("SQ", "RT", "NP")
- `name`: Swimmer full name (UPPERCASE)
- `year`: 4-digit year of birth; on some sub-formats, this field might be missing or even called "year_of_birth"
- `team`: Team name (as appears on results)
- `timing`: Final time in format "M'SS.hh" or "SS.hh"
- `score`: FIN standard points (optional); on some sub-formats this field might be called "std_score"
- `laps`: Array of split times

Each swimmer result "row" can have an optional "sex" field, which is usually inherited from the parent section header ("fin_sesso")

#### LT2 - Relay Result Structure

```json
{
  "sections": [
    {
      "title": "4x50 m Misti - M320",
      "fin_sigla_categoria": "M320",
      "fin_sesso": "X",
      "rows": [
        {
          "pos": "1",
          "relay": true,
          "team": "DLF Nuoto Livorno",
          "timing": "4'07.25",
          "swimmer1": "CORTI Delia",
          "year_of_birth1": "1938",
          "gender_type1": null,
          "swimmer2": "PAGLI Linda",
          "year_of_birth2": "1950",
          "gender_type2": "F",
          "swimmer3": "FRATTINI Emilio",
          "year_of_birth3": "1946",
          "gender_type3": "M",
          "swimmer4": "BECCHETTI Romolo",
          "year_of_birth4": "1946",
          "gender_type4": null,
          "laps": [
            {
              "distance": "50m",
              "delta": "1'46.01",
              "swimmer": "CORTI|Delia|1938|DLF Nuoto Livorno"
            },
            {
              "distance": "100m",
              "delta": "1'02.46",
              "swimmer": "F|PAGLI|Linda|1950|DLF Nuoto Livorno"
            },
            {
              "distance": "150m",
              "delta": "40.49",
              "swimmer": "M|FRATTINI|Emilio|1946|DLF Nuoto Livorno"
            },
            {
              "distance": "200m",
              "delta": "38.29",
              "swimmer": "BECCHETTI|Romolo|1946|DLF Nuoto Livorno"
            }
          ]
        }
      ]
    }
  ]
}
```

**Relay-Specific Fields**:

- `relay`: Boolean flag (always `true` for relay rows)
- `swimmer1` through `swimmer8`: Relay leg swimmer names
- `year_of_birth1` through `year_of_birth8`: Birth years for each leg
- `gender_type1` through `gender_type8`: Gender codes (may be null)
- `laps[].swimmer`: Pipe-separated format with 2 variants:
  - **With gender**: `"GENDER|LAST|FIRST|YEAR|TEAM"` (5 tokens)
  - **Without gender**: `"LAST|FIRST|YEAR|TEAM"` (4 tokens)
- `laps[].delta`: Lap time (not cumulative)

**Important Notes**:

- Gender in lap data may be prefixed (e.g., `"F|PAGLI|Linda..."`) or missing
- The system handles both 4-token and 5-token lap swimmer formats
- Relay category codes like "M320" represent sum of ages (4 swimmers × ~80 years avg)

#### LT2 - Team ranking & stats sections (PDF-derived files only)

The PDF parser (`PdfResults::L2Converter`) may add two non-event sections, recognizable by a flag:

```json
{ "title": "Overall Team Ranking", "ranking": true,
  "rows": [{ "pos": "1", "team": "Roma Nuoto Master ssd", "ind_score": "35209.930", "overall_score": "35209.930" }] }
{ "title": "Overall Stats", "stats": true,
  "rows": [{ "stats_label": "Numero di società iscritte", "stats_value": "47" }] }
```

- `ind_score` may be `null` (some formats print only the overall points).
- Neither section holds results: `DataFix::SourceResolver#source_result_free?` / `#source_has_result_rows?` ignore them.
- `Import::Adapters::Layout2To4` turns neither into an event: ranking rows are copied as-is (raw strings) into the
  LT4 root `teamRankings` array and their team names join the `teams` dictionary; stats sections are dropped.
- The FIN crawler doesn't emit them (FIN/Microplus LT4 sources carry no team ranking).

#### LT4 - `teamRankings` (optional)

```
[root]
     +--- teamRankings            (only when the LT2 source had a "ranking" section)
     |   +--- [0]
     |       +--- pos             (String, e.g. "1")
     |       +--- team            (team key, as in the "teams" dictionary)
     |       +--- ind_score       (String or null, e.g. "35209.930")
     |       +--- overall_score   (String, e.g. "35209.930")
```

Phase 2 converts these rows into `phase2.json` → `data.team_scores`
(`{ "team_key", "rank" (Integer), "ind_score" (Float), "overall_score" (Float) }`, see `Import::TeamScoreExtractor`
and PHASES.md, Phase 2), which Phase 6 commits as `meeting_team_scores` rows.

A source written by the profile extraction (`_meta.source: 'pdf_profile'`) always has `teamRankings`, possibly empty, with rows `{ "pos", "team", "overall_score" }`: no other source is then read for the ranking.

#### LT4 - keys of a PDF profile source (`_meta.source: 'pdf_profile'`)

A native LT4 file written by `PdfResults::Extraction` (`results.new/<season>/<pdf base>-lt4.json`, see `docs/pdf_processing/result_extraction.md`) has the keys of any LT4 source plus these. `DataFix::SourceResolver` takes it as canonical, like every `-lt4.json`.

| Key | Where | What Data-Fix does with it |
|---|---|---|
| `_meta.source` (`'pdf_profile'`), `writer_version`, `profile`, `profile_version`, `pdf_sha256`, `generated_at`, `warnings` | root | Information only (the warnings are the extraction's flags in words, at most 200). `source` marks the file as the extraction's own: a forced re-extraction replaces only such a file, after backing it up as `<base>-lt4.orig[-N].json`. |
| `teamRankings` | root | Phase 2 copies it to `data.team_scores` (see above). |
| `ranks: 'heat' \| 'event'` | event | The printed ranks are positions in the heat or across the whole event, so the results of the event carry no `ranking`. Phase 5 ranks the staged rows of each program (category + gender) by time on every build: equal times share a rank; disqualified, no-time and out-of-race rows get rank 0. Without the key (category ranks, any other source) the printed ranks are kept only when they match the times (see `_meta.ranks` below). |
| `disqualification_notes` | result | The printed DSQ reason. Phase 5 stages it in `notes` (at most 500 characters), the committers copy it to `disqualification_notes` (255) of the result. For individual and relay results. |
| `status` | result | The printed outcome marker, as printed ("NP", "Ass.", "RT", "Squal.", "NC"). Phase 5 reads it with `Import::ResultOutcome`: a retired or disqualified row is flagged `disqualified`, a no-show or not-classified row is not and keeps the marker as its note. A PDF extracted before this key existed carries no marker: re-extract it before preparing it again. |
| `out_of_race` | result | `true` for a swim printed out of competition. Phase 5 stages it as `out_of_race` when the key is present. |
| `source_badge` | individual result | The FIN athlete code some systems print (DBMEETING). Kept in the file only: Data-Fix reads no athlete code. |
| swimmer key `\|LAST\|FIRST\|YEAR\|TEAM` | `swimmers` | The PDF prints no gender (mixed events, some layouts) and the writer never guesses it: the key starts with `\|` and has four fields. Step 3 resolves the gender (DB match, or the operator's choice); the choice reaches the staged results and their programs. An unresolved one blocks Phase 3 (`new_swimmer_incomplete`) and Phase 5 (`preflight_gender_unresolved`). |
| `laps[]` of a relay result: `{ distance, delta, swimmer }` | relay result | One entry per printed relay swimmer (`distance` is the end of the leg). Phase 5 stages the relay swimmers and relay laps from them (`data_import_relay_swimmers`, `data_import_relay_laps`); `delta: ''` (a leg time not printed) is staged empty, not as 0'00.00. A relay swimmer who swam no individual event is in `swimmers` too. |
| `category` of a result | result | The printed code when it is one of the season, else computed by the writer from the year of birth; a relay's category is the sum of ages as printed (`'100'`, `'80X'`; `80X` is FIN's label of the 80-99 band). Phase 5 resolves it to a category code of the season (`Import::RelayCategory`). |

#### Phase 5 file `_meta` blocks

Besides the program list, `phase5.json` keeps these blocks in `_meta` (none of them is an operator edit):

- `ranks` (written by `Import::Phase5Steps::ProgramRanks`, read through `RankNotes`): `version`, `staging` (token of the staging run the printed ranks belong to), `recomputed` (the first programs whose ranks were recomputed, each with its `program_key`, `relay`, the changed `rows` as `import_key`, `name`, `time`, `printed`, `computed`, and `rows_count`) and `recomputed_count`, `unverified` (the same entries for programs left unchecked because the DB holds valid results the source lacks, plus `missing_count` and `missing_ids`) and `unverified_count`, `programs` (`{ kind => { program key => { status, missing } } }`), `printed` (`{ kind => { import key => printed rank } }`).
- `individual_result_overwrite` and `relay_result_overwrite` (the reconciliation of stored results and of stored relays): `correction_enabled`, `purge_enabled` and `snapshot` with `version` 5 and one candidate per stored row. Individual candidates add `merge_target_disqualified`, `merge_target_timeless` and `provable_duplicate`; `review_reasons` include `gender_change`, `session_change` and `outcome_change`. Relay candidates have `target_state` (`target_unbound`, `target_bound`, `target_conflict`, `target_missing`), `pairing_step` (`time`, `tied_time`, `swimmers`, `leftover`), `provable_duplicate`, `review_reasons` (`multiple_imported_targets`, `multiple_stored_relays`, `category_widening`, `gender_change`, `outcome_change`, `timing_delta`, `swimmers_differ`), `action` (`keep`, `correct`, `delete`) and `merge`.
- `populate` (stats of the build): among others `binding_version`, `ambiguous_bindings(_count)`, `relay_bindings`, `relay_results_matched`, `ambiguous_relay_bindings(_count)`, `relay_swimmer_conflicts(_count)` and `relay_categories` (`printed`, `computed`, `undivided`, `unresolved`, `inconsistent`, `gender_unresolved`, `not_staged`, with the lists of the first unresolved and inconsistent relays).

#### Phase 3 fields of a swimmer bound by the meeting roster

A swimmer entry of `phase3.json` bound by `Import::Solvers::MeetingRoster` has `match_kind: 'meeting_roster'` and `roster_net` (`meeting` or `team`); a printed name cut short adds `name_cut_in_source: true` and `source_name` (the printed name). An unmatched entry with several roster hits or a gender conflict has `roster_conflict` (`several` or `gender`) and its `fuzzy_matches` carry `from_meeting_roster: true` and `name_match` (`exact` or `prefix`).

---

**Event Codes**:

- Individual: `"<distance><stroke>"` (e.g., "200SL", "100DO")
- Relay (same-gender): `"S4X<leg_distance><stroke>"` (e.g., "S4X50MI")
- Relay (mixed): `"M4X<leg_distance><stroke>"` (e.g., "M4X50SL")

**Stroke Codes**:

- `SL`: Freestyle (Stile Libero)
- `DO`: Backstroke (Dorso)
- `RA`: Breaststroke (Rana)
- `FA`: Butterfly (Farfalla / Delfino)
- `MI`: Medley (Misti)

**Pre-Matched Fields**:

- `event_type_id`: Matched EventType record
- `meeting_event_id`: Pre-matched MeetingEvent (if exists)

---

## Temporary Database Tables

Phase 5 populates temporary tables for review. These tables are defined in `goggles_db` gem v0.8.11+.

### Individual Results

#### `data_import_meeting_individual_results`

**Purpose**: Stores individual result headers (one per swimmer per event)

```ruby
{
  import_key: "regit-1-200SL-ROSSI|MARIO|1978",
  phase_file_path: "/path/to/source.json",
  
  # Resolved IDs from phases 1-4
  meeting_id: 12345,
  meeting_session_id: 5678,
  meeting_program_id: 2345,
  
  # Swimmer/Team from phase 3
  swimmer_id: 789,
  badge_id: 999,
  team_id: 123,
  team_affiliation_id: 456,
  
  # Result details
  rank: 1,
  play_off: false,
  out_of_race: false,
  disqualified: false,
  standard_points: "812.45",
  meeting_points: 950.5,
  
  # Timing
  minutes: 2,
  seconds: 5,
  hundredths: 45,
  
  # Display fields
  swimmer_name: "ROSSI MARIO",
  team_name: "CSI OBER FERRARI",
  category_code: "M45",
  
  # Metadata
  created_at: "2025-11-15 10:00:00",
  updated_at: "2025-11-15 10:00:00"
}
```

**Key Fields**:

- `import_key`: Unique identifier for O(1) lookups
- `meeting_program_id`: Links to specific event+category+gender combination
- `swimmer_id` + `badge_id`: Fully resolved swimmer identity
- `disqualified`: only when the source states a disqualification (SQ, RT); a no-show (NP, Assente) is not flagged
- `notes`: the note copied to `disqualification_notes`: the printed DSQ reason, or the printed marker of a no-show ("NP")

#### `data_import_laps`

**Purpose**: Stores individual lap splits (4-8 per result)

```ruby
{
  data_import_meeting_individual_result_id: 111,
  
  # Lap details
  length_in_meters: 50,
  lap_order: 1,
  reaction_time: "0.67",
  
  # Timing
  minutes: 0,
  seconds: 28,
  hundredths: 45,
  
  # Cumulative timing
  minutes_from_start: 0,
  seconds_from_start: 28,
  hundredths_from_start: 45,
  
  # Metadata
  created_at: "2025-11-15 10:00:00",
  updated_at: "2025-11-15 10:00:00"
}
```

**Lap Order**:

- Starts at 1
- Increments for each lap
- Length typically 50m or 100m depending on pool

**Timing Fields**:

- Individual lap time: `minutes`, `seconds`, `hundredths`
- Cumulative time: `minutes_from_start`, `seconds_from_start`, `hundredths_from_start`

### Relay Results

#### `data_import_meeting_relay_results`

**Purpose**: Stores relay result headers (one per team per relay event)

```ruby
{
  import_key: "regit-1-S4X50MI-DLF Nuoto Livorno-F",
  phase_file_path: "/path/to/source.json",
  
  # Resolved IDs
  meeting_id: 12345,
  meeting_session_id: 5678,
  meeting_program_id: 2346,
  
  # Team
  team_id: 124,
  team_affiliation_id: 457,
  
  # Result details
  rank: 1,
  play_off: false,
  out_of_race: false,
  disqualified: false,
  standard_points: "925.00",
  meeting_points: 1000.0,
  
  # Timing
  minutes: 4,
  seconds: 7,
  hundredths: 25,
  
  # Display fields
  team_name: "DLF Nuoto Livorno",
  category_code: "M320",
  
  # Metadata
  created_at: "2025-11-15 10:00:00",
  updated_at: "2025-11-15 10:00:00"
}
```

**Key Differences from Individual**:

- Team-based (no swimmer_id/badge_id)
- Multiple swimmers linked via separate table
- Category code represents sum of ages

#### `data_import_relay_swimmers`

**Purpose**: Links swimmers to relay results (4 swimmers per relay)

```ruby
{
  data_import_meeting_relay_result_id: 222,
  
  # Swimmer identity
  swimmer_id: 17724,
  badge_id: 98765,
  
  # Leg details
  relay_order: 1,
  stroke_type_id: 3,
  
  # Timing (for this leg only)
  minutes: 1,
  seconds: 46,
  hundredths: 1,
  
  # Cumulative timing
  minutes_from_start: 1,
  seconds_from_start: 46,
  hundredths_from_start: 1,
  
  # Metadata
  reaction_time: "0.42",
  length_in_meters: 50,
  created_at: "2025-11-15 10:00:00",
  updated_at: "2025-11-15 10:00:00"
}
```

**Relay Order**:

- 1-4 for 4x50m, 4x100m, 4x200m relays
- Determines leg sequence

**Stroke Type ID**:

- For medley relays, each leg has different stroke
- For freestyle relays, all legs use same stroke

#### `data_import_relay_laps`

**Purpose**: Stores lap splits within each relay leg

```ruby
{
  data_import_relay_swimmer_id: 333,
  
  # Lap details
  length_in_meters: 50,
  lap_order: 1,
  
  # Timing (for this lap)
  minutes: 0,
  seconds: 52,
  hundredths: 30,
  
  # Cumulative timing (within this leg)
  minutes_from_start: 0,
  seconds_from_start: 52,
  hundredths_from_start: 30,
  
  # Metadata
  created_at: "2025-11-15 10:00:00",
  updated_at: "2025-11-15 10:00:00"
}
```

**Note**: For 50m relays, typically only 1 lap per swimmer

---

## Production Database Entities

### Individual Result Chain

```
Meeting
  └── MeetingSession
        └── MeetingEvent (+ EventType)
              └── MeetingProgram (+ CategoryType + GenderType)
                    └── MeetingIndividualResult (+ Swimmer + Badge + Team)
                          └── Lap (1-8 per result)
```

### Relay Result Chain

```
Meeting
  └── MeetingSession
        └── MeetingEvent (+ EventType with relay=true)
              └── MeetingProgram (+ CategoryType + GenderType)
                    └── MeetingRelayResult (+ Team)
                          └── MeetingRelaySwimmer (+ Swimmer + Badge + StrokeType)
                                └── RelayLap (1+ per swimmer)
```

---

## Import Keys

Import keys provide O(1) lookups in temporary tables. Format:

### Text keys - Individual Results

```
"<meeting_code>-<session_order>-<event_code>-<swimmer_key>"
Example: "regit-1-200SL-ROSSI|MARIO|1978"
```

### Text keys - Relay Results

```
"<session_order>-<event_code>-<category>-<gender>/<team_key>-<time>"[#<n>]
Example: "1-S4X50MI-120-159-F/DLF Nuoto Livorno-4'07.25"
```

The second and later relays of a source with the same key (one team, same program and time) end with `#2`, `#3`..., in source order, so that none is lost in staging.

### Text keys - Relay Swimmers and Laps

```
"<relay_import_key>-swimmer<relay_order>"
"<relay_import_key>-lap<relay_order>"
Example: "1-S4X50MI-120-159-F/DLF Nuoto Livorno-4'07.25-swimmer1"
```

---

## Quick Reference

### File Paths

```
Source JSON:     crawler/data/results.new/<season_id>/<filename>.json
Phase 1:         crawler/data/results.new/<season_id>/<filename>-phase1.json
Phase 2:         crawler/data/results.new/<season_id>/<filename>-phase2.json
Phase 3:         crawler/data/results.new/<season_id>/<filename>-phase3.json
Phase 4:         crawler/data/results.new/<season_id>/<filename>-phase4.json
Phase 5:         data_import_* DB tables
SQL Log:         crawler/data/results.new/<season_id>/<index>-<filename>.sql
Completed:       crawler/data/results.done/<season_id>/<filename>.json
```

### Status Codes

| Code | Meaning | Flag |
|------|---------|------|
| Rank 1-999 | Normal placement | `out_of_race: false` |
| "SQ", "Squalificato", "DSQ" | Disqualified | `disqualified: true`, rank 0; the printed reason (if any) is the note |
| "RT", "RIT", "Ritirato" | Retired (did not finish) | `disqualified: true`, rank 0, the marker is the note; an individual result also gets the disqualification code GK ("Non ha terminato la gara") |
| "NP", "Non partito" (also cut short: "Non part"), "ASS", "Assente", "DNS" | Did not start | `disqualified: false`, no time, rank 0, the marker is the note |
| "NC", "Non classificato", "FG", "NT" | Not classified | `disqualified: false`, rank 0, the marker is the note (with a time: `out_of_race: true`) |
| any other non-numeric rank | Unknown | `disqualified: true`, rank 0 (as before) |

A result is flagged `disqualified` only when the source states a disqualification (`Import::ResultOutcome`): an explicit `disqualified: true`, a `disqualification_code`, a `disqualification_notes` text, or one of the markers above read as disqualified. The markers are read from the PDF extraction's `status`, the rank, a timing that holds no time and `heat_position`; the most severe wins. A row without a time and without any marker is not disqualified and has no note. Rank 0 holds for any row without a time; see PHASES.md, *Ranks*.

### Gender Codes

| Code | Description | Used In |
|------|-------------|---------|
| "M" | Male | Individual events |
| "F" | Female | Individual events |
| "X" | Mixed | Relay events only |

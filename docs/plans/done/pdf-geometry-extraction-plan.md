# goggles_admin2: result PDFs by word coordinates and layout profiles

**Status:** in progress on `feature/pdf-geometry-extraction` (started 2026-12-05).

| Phase | Wave | Status |
|---|---|---|
| 0 branch + this plan | 0 | done |
| P0 scoring harness, `Records` structs | 1 | done |
| P1 geometry layer | 1 | done |
| P2 recognisers (`Tokens`, `Titles`) | 1 | done |
| P3 profile engine + `fin` profile | 2 | done |
| P4 LT4 writer, source link, validation | 2 | done |
| P9 duplicate PDFs | 2 | done |
| P5 entry point, first end-to-end run | 3 | done (0.10.113) |
| P6 job + Sources UI | 4 | done (0.10.114) |
| P7 `ficr` profile, benchmark against crawler truth | 4 | done (0.10.116) |
| P8 `dbmeeting`, `niagara` profiles | 4 | done (0.10.115) |
| P10 LLM-drafted profiles + review page | 5 | done (0.10.117) |
| P11 docs, skill, automation switch, legacy decision | 5 | done (0.10.119) |
| P12 corrections from the PDFs (after the plan; operator decision 2026-12-06) | 6 | step 1 (report) done (0.10.118); continued in `docs/plans/done/reimport-corrections-plan.md` |

## Context

Some meetings publish their results only as a PDF. Today `PdfScanJob` → `PdfResults::ScanRunner` runs `pdftotext -layout`, then `PdfResults::FormatParser` tries 120 hand-written YAML regexp grammars (16 families, 32k lines) and `L2Converter` writes a layoutType-2 JSON that Data-Fix converts to LT4 (`DataFix::SourceResolver` + `Import::Adapters::Layout2To4`).

The operator's pains:

1. Long swimmer or team names wrap onto two or three text lines; handling them takes regexp trial and error and hand edits of the `.txt` file.
2. Each page-layout variant (50m, 800m, relay, team ranking…) needs its own grammar file.
3. One document can need a whole family of grammars; the scan stops at the first page no family member parses.
4. The layouts of the current season are still unparsed: 7 of the 14 unique PDFs in `crawler/data/pdfs/262` have no results anywhere.

What the investigation found (2026-12-05):

- Every PDF in `pdfs/262` has an exact text layer, and `pdftotext -tsv` (poppler 24.02) gives each word with its coordinates. The wrapping and the collisions come from the `-layout` flattening, not from the PDFs.
- The LT2 → LT4 path loses data. Relay swimmers and relay laps are never staged (`layout2_to4.rb:146,375`, `phase5_populator.rb:1369`); `score` is written where Phase 5 reads `standard_points`; lane, heat rank and the DSQ label are dropped; abbreviated months lose the date; a null gender becomes 'M'.
- None of the 120 grammars has a regression fixture.
- The FICR and Go&Swim PDFs of season 262 also have crawler LT4 output in `crawler/data/results.done/262/`: ground truth for scoring an extractor.

Outcome wanted: a new layout costs one small profile (drafted by an LLM, reviewed by the operator) instead of a grammar family; no `.txt` editing; mixed page layouts in one document just work; PDF results reach Data-Fix complete.

## Approaches considered

1. **Coordinates extract, the LLM describes layouts (chosen).** Deterministic extraction from word coordinates; about five small profiles; the LLM drafts a profile for an unseen layout. No digit is ever retyped by a model, and CPU-only Ollama is enough.
2. **The LLM transcribes every row to JSON.** No profiles, but about 1M tokens per season, hours per large PDF on CPU, and silent digit or row errors.
3. **`ibm/granite-docling` on page images.** It re-reads text the PDF already holds exactly, its generic tables still need mapping to events, laps and relays, and it was not tested here.

## Decisions taken with the operator

1. Approach 1.
2. Work on a feature branch created from `main` in the main working folder (no separate worktree).
3. Extraction is an operator click. An automatic mode comes in the last phase, behind its own kill switch, off by default.

4. (2026-12-06) Where a result PDF and a crawled file disagree, **the PDF is the source of truth**. Once the plan is done, the meetings imported before the category fix are corrected from their PDFs and the updates pushed (P12).

## Defaults taken

- One commit per phase on the branch; no push and no merge to `main` without asking.
- First-cut profiles: `fin` (heat sheets and the Lazio "riepilogo": the 6 unsolved FIN files), `dbmeeting`, `niagara`, and `ficr` only as a benchmark against crawler truth. `goandswim` and the older families are written on demand.
- The `FormatParser` path stays as a collapsed "legacy scan"; retiring it is a later decision.
- Output is native LT4 at `results.new/<season>/<pdf base>-lt4.json` (`SourceResolver` treats `-lt4.json` as canonical, `source_resolver.rb:21-22`), with `_meta.source: 'pdf_profile'`, the profile id and version, the PDF sha256 and the warnings. It never overwrites without `force`, and then backs the old file up as `.orig`.
- LLM engines: `PdfManifests::ClientFactory` (devin default, Ollama optional).
- LLM repair suggestions for single failing rows are deferred: most failing rows are errors printed in the PDF itself, so the checks flag them for the operator.
- The word TSV is not cached on disk (0.15-1.3 s per PDF, piped through `Open3`).
- The DSQ label goes to the staging `notes` column in Phase 5 (to verify against the destination column in P5).

## Findings the engine is built on

Measured on Calvino (FIN heat), Firenze (DBMEETING), Belluno (Niagara), Lazio (riepilogo) and Verolanuova (FICR):

- **Lines.** Cluster words by vertical centre: the spread inside a row is at most 1.4pt and the nearest other row is at least 8.4pt away. Neither `top` nor `bottom` works alone. Tolerance: about 0.35 × the median word height.
- **Reading order.** The TSV order is not row order (FICR, Microsoft Print to PDF): always sort.
- **Cells.** Gaps cannot separate cells (lane-to-name gap 4.4pt, header word spacing 4.1pt). Assign each word to the band it overlaps most.
- **Bands.** Header label extents are only a seed (a name starts at 48.4 under `COGNOME` at 52.0). Refine each band from the first data rows; the edge with the lower variance tells the alignment.
- **Bands persist.** Niagara prints the header once per event and x changes per event: keep the current bands until the next header row.
- **The header gives x, not y.** A record is every line from one rank anchor to the next. Where labels stack in one band (name over team), the first occupied line belongs to the upper label.
- **Spill.** A token in a typed band that fails that type goes to the nearest text band on its left, with a flag (Niagara's long team names run across lap columns).
- **Laps.** Solve by position and by arithmetic (`cum[i] - cum[i-1] = delta[i]`); Niagara has an unlabelled delta column, DBMEETING prints junk deltas such as `(116,30)`.
- **Rotated margin text.** Drop words whose height exceeds 1.8 × their width.
- **Collisions.** `PATRICK1966` is two words with overlapping boxes, not one.
- **TSV parsing.** Split on tab with a limit of 12, keep level 5 only, and do not use a CSV parser (`"DBMEETING"` carries literal quotes).
- **Missing data.** Category and gender are often absent: the writer computes the category from the year and leaves the gender empty.

## Contracts

Everything lives under `app/strategies/pdf_results/` in the `PdfResults` namespace. The phases of one wave build against these signatures; a change to them goes through the coordinator.

### Geometry (P1)

```ruby
PdfResults::Geometry::Word = Data.define(:page, :left, :top, :width, :height, :text)
#   page: 1-based page number; #right, #bottom, #center_y, #rotated? (height > 1.8 * width)

PdfResults::Geometry::WordSource.call(pdf_path, first_page: nil, last_page: nil) # => Array<Array<Word>>, one per page
PdfResults::Geometry::WordSource.parse_tsv(string)                               # same result, used by fixtures

PdfResults::Geometry::Line        # #page, #words (sorted by left), #center_y, #text (words joined by one space)
PdfResults::Geometry::LineBuilder.call(words)                                    # => Array<Line>, top to bottom

PdfResults::Geometry::Band = Data.define(:key, :field, :left, :right, :align, :lap_length)
#   key: the header label as printed; field: Symbol from the profile; align: :left | :right | nil; lap_length: Integer or nil

PdfResults::Geometry::ColumnBands.detect(lines, labels:, lap_label: nil)
#   labels: { "COGNOME E NOME" => { field: :name, align: :left }, ... } (multi-word labels allowed)
#   lap_label: Regexp with a named group `len`, or nil
#   => nil when no header row is found, else a ColumnBands with:
#   #bands, #header_lines, #refine(data_lines) => ColumnBands, #assign(line) => { Band => [Word] }, #unassigned(line) => [Word]
```

### Recognisers (P2)

```ruby
PdfResults::Tokens   # module of pure functions on strings; no DB access except through an injected categories cache
#   .timing?(text) / .timing_hundredths(text) => Integer or nil   ("4'43.38", "01:34.51", "10.22.01", "00'57\"63", "30.51")
#   .timing_lt4(text) => String in the crawler LT4 format ("4'43.38", "34.18")
#   .year(text) => Integer or nil (two-digit years resolved), .rank(text) => Integer or nil
#   .status(text) => String or nil ("SQ", "NP", "RT", "ASS", "RIT", "nc" ...), .score(text) => Float or nil ("814,15", "(777,52)")
#   .lap_label(text) => Integer or nil ("50 m", "100m"), .category(text) => normalised code or nil ("M45", "20M", "MASTER 20F", "240-279", "80X")
#   .type_of(text) => :timing | :year | :rank | :status | :score | :text

PdfResults::Titles
#   .event(text) => { length: "400" | "4x50", stroke: "SL", gender: "F" | "M" | "X" | nil, relay: Boolean, code: "400SL" } or nil
#   .meeting_date(text) => "YYYY-MM-DD" or nil, .pool_length(text) => "25" | "50" | nil
```

### As built in wave 1 (binding for the later phases)

Geometry:
- Use `ColumnBands.detect_all(lines, labels:, lap_label:)` (every header block of a page), then `#refine(lines down to the next header)`. `detect` returns seed bands; `refine` skips header lines and returns `self` when no row has a word in the first band. Bands carry over to pages without a header (Niagara continuation pages).
- `Band#key` is the label as written in the profile (matching ignores case and spaces); a repeated label is keyed `POS#2`, and a profile entry `"POS#2"` overrides field or alignment for that occurrence. Lap bands: key = printed text, field `:lap`, `lap_length` set.
- Stacked labels (name over team): `#bands` lists the top label of each column, `#stack(band)` the labels below it, `#label_bands` all of them (use it for `header_has:` checks). `#assign(line)` returns every band (empty array when nothing matches); `#unassigned(line)` the rest; `#band_for(word)`.
- `WordSource` already drops rotated margin text (whole pdftotext lines); do not filter again. `WordSource::Error` on a missing PDF or a failing pdftotext.
- Alignment comes from the share of cells within 1pt of the median edge (nil when undecided), not from raw variance.
- Labels match case-insensitively, so the FIN label set also matches Niagara headers: profile detection must rely on page or footer text.

Recognisers:
- `Tokens.status` returns `DSQ`, `DNS`, `DNF` or `NC`. `Tokens.category_and_gender(text, relay: false)` returns `[code, gender]`; FICR `A20` is `M20` (crawler truth), `U20` and `U25` stay as printed: the writer resolves a code missing from the season's table by age.
- `Tokens.type_of` precedence: timing, year, status, rank (1-2 digits), score, text.
- `Titles.event` codes use an uppercase X for relays (`4X50SL`, mixed `4X50MI`), as the crawler LT4 files do; `length` stays `"4x50"`. Call it only on title-position lines: a data row starting with a distance and a stroke word would resolve too.
- `Scoring`: the "Extra results" measure is the share of candidate results with no truth counterpart (0% is good).

What the record reader must handle (seen on the fixtures):
- Anchors: Calvino NON CLASSIFICATI relay rows have only the lane; Niagara prints `-` as the rank of a disqualified row; FICR prints `NP` in the rank band.
- Lines per record vary: Lazio p6 has three (rank, name, nation / team, year / time, points); FICR wraps the team onto a third line, to append to the lower label; a Calvino relay is one relay row plus four swimmer rows in the same columns.
- DSQ notes sit on their own line (Calvino p7 in the STAFFETTA column, Belluno p15 under FINALE).
- Spill is not solved by geometry: on Belluno p32 `SSD` lands in the 50m band and the unlabelled delta column (x 475.7-493.2) always comes back from `#unassigned`.
- Niagara relay pages (Belluno p9) have a five-line header whose labels are centred far from the data: P8 needs a profile label or an engine rule there.

### As built in wave 2 (binding for the later phases)

Dry run of the `fin` profile on the six FIN PDFs (206 pages): anchors equal records on every page (5,143), word coverage 100% except Flegreo p62 (99%), one unknown line in all.

Reader (P3):
- `RecordReader.call(pages, profile:)`; `ProfileRegistry.detect(lines)` decides on page and footer text. `LapSolver.call(cumulative:, deltas:, unassigned:, final:, event_length:)`.
- The profile schema is closed (`Profile::Invalid` names the unknown key path); `Profile.from_hash` validates a hash; every regexp runs with a 0.25 s timeout.
- A record can span a page break; laps exclude the final distance; a value is never computed (a missing cumulative stays nil with a `:lap_missing` flag).
- Heat sheets and "riepilogo" listings of the same event are merged into one result (the summary's rank wins, the heat-sheet rank becomes `heat_rank`). A multi-heat event without a summary gets the document flag `:heat_ranks`: its ranks are positions in the heat.
- Values stay as printed: `heat` can be "unica" or "5 SX", `heat_rank` "3..", relay `category` the age sum ("100", "80X"); `gender` is nil when the PDF prints a nation and the event is mixed (Campania: all 126 swimmers).
- The meeting date is nil when the PDF prints no year.

Writer and validation (P4):
- Call order: `Validation.call(document)` first, then `Lt4Writer.call(document, season_id:, link:, pdf_sha256:, categories:)`, so the flags become `_meta.warnings` (capped at 200).
- `SourceLink.call(pdf_path:, data_root:)` reads `pdfs/<season>/downloads.json` first, then the crawled JSON with the same base name in `results.new`, `results.done`, `results.backup/<season>/cleanup-*`.
- A missing gender is never guessed: the swimmer key starts with `|`. A category is computed from the year when the printed code is absent or not one of the season.
- Relay laps: one entry per printed swimmer (`distance` = leg end, `delta: ''` when the split is unknown, `swimmer` key), which is what Phase 5 stages relay swimmers from.
- Validation report: string keys; `flags` by code, `errors`, `warnings`, `ok`, `flagged` (first 50).

Gaps in Data-Fix found by P4, for P5 (`app/strategies/import/phase5_populator.rb` unless noted):
1. The DSQ label has no destination: `notes` is never staged (:1150-1160) and the committers do not map it to `disqualification_notes`.
2. Lane, heat and heat position have no column in staging or in the result tables: not staged.
3. A relay leg with an unknown split is staged as 0'00.00 (:1386, :1438) instead of nil.
4. `Phase5::DataIntegrator` (`partial_phase3_swimmer_key`, `extract_swimmer_ages_from_result`) mishandles swimmer keys starting with `|`, so a gender resolved in Phase 3 never reaches the result.
5. A non-start (`DNS`) is staged as a disqualification by the zero-timing rule (:1132-1135): unchanged, as for every other source.

### As built in wave 3 (binding for the later phases)

- `PdfResults::Extraction.call(pdf_path:, data_root:, profile: nil, pages: nil, force: false, output_dir: nil)` returns `Result(status, message, lt4_path, profile_id, report)` with status `:ok`, `:no_profile`, `:exists` or `:failed`, and never raises. Output `results.new/<season>/<pdf base>-lt4.json`; with `force` the old file is kept as `-lt4.orig[-N].json`, and only a `_meta.source == 'pdf_profile'` file is ever replaced.
- Printed ranks: `Validation::RankScope` decides per event whether they count within category + gender, within the heat, or across the whole event (most FIN summaries do the latter). For `heat` and `event` the writer drops `ranking` and marks the event `ranks: 'heat' | 'event'`; Phase 5 then ranks each staged program by time on every build (ties share a rank; DSQ, no-time and out-of-race rows get 0). Other sources are untouched.
- The DSQ label goes LT4 `disqualification_notes` → staging `notes` → `disqualification_notes` (255) of the committed result.
- A gender-less swimmer (`|LAST|FIRST|YEAR|TEAM`) gets its gender in Step 3 (DB match, or the operator's choice); unresolved ones block Phase 3 (`new_swimmer_incomplete`) and Phase 5 (`preflight_gender_unresolved`).
- First real run (2026-12-05, development DB, not committed): Campania (176 results, 1,577 laps; 119 of 126 swimmers matched, 7 to resolve) and Calvino (517 results, 28 relays, 112 relay swimmers; Phase 5 clean, parity 545/545).
- Still open: a relay leg without a split is nil in staging but 0 after the commit (the model requires a time); lane, heat and heat position have no column.
- Fixed after the first run: on 50 m heat sheets the nation is printed at the end of the name column, before the year; it is now moved to its field by type, so heat and summary rows merge (Lalla Cecchi 728 → 498 results, Sardinia 606 → 404, no `rank_order` warnings left). `out_of_race` is staged by Phase 5 when the LT4 result carries the key.
- Left flagged: Flegreo p.62, where the footer is printed over a relay swimmer row (no data lost: the heat-sheet copy of that relay has all four swimmers).

### As built in P8 (binding for the later phases)

- Profiles: `fin.yml` (51 lines), `dbmeeting.yml` (55), `niagara.yml` (43). Scratch runs: Firenze 53 pages, 957 results, 56 ranking rows, coverage 100%; Belluno 40 pages, 1,280 results, 83 relays with 332 swimmers, coverage 99.99%; anchors equal records on every page; ten field-by-field spot checks against `pdftotext -layout` all match; the six FIN outputs are unchanged.
- Schema additions: field `region` (read, then dropped); `record.continuation.laps: {token: regexp}` (named groups `len`, `timing`, optional `delta`) for laps packed one per word; `sections.ranking: {match:, table:}` for a team ranking table (fields `rank`, `team`, `score`, `ignore`).
- Engine rules added without a profile key: a line made only of lap tokens continues the open record; a reprinted event title or category heading does not close a record split by a page break (profiles with a lap token only); `LapSolver::Paired` checks each printed delta against its own lap and never moves or corrects it; a run of words with a letter in or after the timing column of a row with a status is its DSQ note; a run without a letter never joins a text column; `fc` / `FG` mark out of race; a word just before a text band starts a cell of that band (Niagara relay names sit far left of their centred label).
- Open: Data-Fix reads no FIN athlete code (`source_badge` is kept on the result only); Niagara prints no gender for individuals in mixed events (502 Belluno swimmer keys), left to the Step 3 match; a DBMEETING `nc` row keeps its printed time with `disqualified: true`.

### As built in P7: the benchmark against crawler truth

- `profiles/ficr.yml` (46 lines, no new schema key). Scores of the four FICR PDFs of season 262 against the crawler LT4 files (Verolanuova, Saronno, Solidarietà, Sporting): result recall 99.85 / 100 / 100 / 100%; final time 100 / 100 / 99.79 / 99.62%; laps 100% in all four (3,282 laps); team 100%; name prefix 100%; DSQ recall 7/7, 7/7, 10/10, 8/8; relays 18/18, 84/84, 18/18 with the same time; word coverage 100%.
- Below target, and why: category 78-83% and rank 0-49%, because the crawler file carries the FICR site's grouping (age by calendar year, both genders ranked together, NP and DSQ rows ranked) while the PDF prints FIN season categories; checked on the local DB, where the committed results of these meetings carry the PDF's category and rank (Data-Fix recomputes them). Name exact 88% at Verolanuova: FICR cuts names at about 20 characters. So the crawler truth is valid for presence, times, laps, teams and DSQ, not for category and rank.
- `Scoring` now matches events by code only (the truth files every FICR event under gender X), relays by relay name, counts relays apart, and adds gender, laps recall and DSQ recall; `rake pdf_results:score` prints the targets.
- Engine rules the benchmark forced (general, no profile key): bracketed deltas; a value the timing column rejects goes to the label stacked under it; a time printed only under the full-distance lap label becomes the final time of a status row; a relay leg time is read once; a right-aligned note is a note only when it reaches into the timing column; a text-only line aligned with the text above is a wrapped team, not a DSQ note; a relay swimmer row needs a swimmer-field value in its own column; `EventBook` merges two listings of a swim only when their printed laps agree, and keeps a swim printed twice once; a blank-rank row tied on time with the row above takes its rank; `anchor: [rank, lane]` anchors tie rows printed without a rank.
- Risks it leaves: a layout printing left-aligned notes at the team column under NP rows would read them as team text; blank-rank ties are only anchored when the profile also anchors on the lane.
- For Data-Fix (not done): FICR-style files without gender headings (Solidarietà) give gender-less rows; cut names need prefix matching.

### As built in P10: drafted profiles

- `ProfileDraft.call(pages, id:)` (deterministic: label dictionary, repeated lines, headings, lap columns) → `ProfileTrial.call(pages, hash)` (real `RecordReader` + `Validation`; score = records ÷ rank lines and coverage, less errors + 0.1 × warnings over results, capped) → optional `ProfileAssist.call(pages, draft:, id:)` (engines of `PdfManifests::ClientFactory`; prompt ≤ about 20k characters with the schema guide, the shipped profiles, the draft, its trial and one or two pages as lines with cells; answer validated by `Profile.from_hash`, one corrective retry) → the better of the two. `ProfileDraftRun` chains them; `PdfProfileDraftJob` (queue `background` with an engine, `pipeline` without) stores the outcome in `Ops::Snapshot` `pdf_profile_draft:<sha1>` (`ProfileDraftState`).
- `ProfileStore.save!` writes `profiles/<id>.yml` (id `/\A[a-z][a-z0-9_]{1,30}\z/`, ≤ 80 lines, round trip checked, atomic rename; an existing id only with `overwrite` and a higher version) and reloads `ProfileRegistry`; the jobs reload it before each run.
- Review page `GET sources/pdfs/profile?path=` (`Sources::PdfProfilesController`: show, status, draft, try, save; navigation child `:sources_pdf_profile`).
- Measured with the family's profile hidden (draft only, records ÷ hand-written profile): Calvino, Firenze, Belluno, Verolanuova, Campania, Lazio, Sporting, Lalla Cecchi, Flegreo 100%; Sardinia 99.9%, Saronno 99.5%, Solidarietà 99.0%. LLM runs (5 real calls): Devin on Calvino valid at once, equal to the draft; Devin on De Akker (no profile) coverage 84% → 96%; Devin on Verolanuova valid but worse than the draft (category regexp without the full heading), so the draft was kept; Ollama `gemma4:e4b` on CPU invalid twice in 284 s.
- Open: `Titles.event` does not take a title printed after a mark (Go&Swim ". 50 STILE LIBERO MASTER 80 FEMMINILE - Serie …"), which is what holds De Akker and Coopernuoto at 68-76; `Profile::Invalid` names the refused key, not where it belongs (the corrective prompt adds a hint); the placement hint was not retried on a real Ollama model.

### As built in P11: automatic extraction, docs, legacy path

- Switch `auto_pdf_extract` in `DataFix::Automation` (`OPT_IN`: on only when stored true; never part of "paused"). `SeasonBoard::PdfExtractPlanner` (first step of `PipelinePlanner`) → `Scheduler.pdf_extract!` → `PdfExtractJob` with `origin: 'auto'`. Rules, in order: LT4 exists; legacy output exists; duplicate download; pending; settled (same size and mtime, any earlier outcome); no board row (FIN id through `SourceLink`); results in the DB; results on disk; row state not one of structure_committed, structure_ready, manifest_pending, crawled_no_manifest, link_not_crawled; busy; archived results; budget (2 outstanding); profile detection last (2 per pass, remembered in `Ops::Snapshot` `pdf_auto_extract:<sha1>`, an unreadable PDF retried after a day).
- The activity entry keeps kind `:extract` (the row is busy) with a `pdf` mark; marked entries have their own inbox item, row flag and no effect on the 20 h manifest interval.
- Dry read-only run on season 262 with the switch simulated on: Firenze and Belluno would be queued, Flegreo, Sardinia and Lazio next (budget); the others have results in the DB, on disk, or an LT4 already.
- Open: a later FIN crawl bringing results for a meeting already extracted from its PDF gives the row two results sources; `PipelineIndex.active_source` prefers a source already in review.
- Docs: `docs/pdf_processing/result_extraction.md` is the reference. The skill `goggles-pdf-format` (outside the repository) was updated to point there.
- Legacy path: `FormatParser`, the 120 YAML formats and `L2Converter` stay, as the collapsed "Legacy scan" card. Retiring them is a later decision: the condition is one full season imported through profiles without a fallback to the legacy scan. Unrelated stale text found: `docs/data_fix/PHASES.md` still calls relay staging and commit "TODO".

### Records (P0 creates `records.rb`; P3 produces them, P4 consumes them)

```ruby
module PdfResults::Records
  Flag         = Struct.new(:code, :message, :page, :severity, keyword_init: true)            # severity: :warn | :error
  Lap          = Struct.new(:length, :timing, :delta, :solved, keyword_init: true)            # metres; raw strings as printed
  RelaySwimmer = Struct.new(:name, :year, :gender, :category, :nation, keyword_init: true)
  Result       = Struct.new(:page, :rank, :status, :dsq_reason, :name, :relay_name, :year, :gender, :nation,
                            :category, :team, :timing, :score, :lane, :heat, :heat_rank, :badge_code,
                            :laps, :swimmers, :words, :flags, keyword_init: true)
  Event        = Struct.new(:title, :length, :stroke, :gender, :relay, :results, keyword_init: true)
  Meeting      = Struct.new(:name, :date, :place, :pool_length, keyword_init: true)
  PageStat     = Struct.new(:page, :profile_id, :words, :assigned_words, :anchors, :records, keyword_init: true)
  TeamRank     = Struct.new(:rank, :team, :score, keyword_init: true)
  Document     = Struct.new(:meeting, :events, :team_rankings, :pages, :profile_id, :profile_version, :flags, keyword_init: true)
end
```

- All values are strings exactly as printed (wrapped cells already joined with one space); normalisation happens in the writer. `Result#words` holds every `Geometry::Word` the record was built from, so the grounding check can prove each value comes from the page.
- `Result#category` is the code printed for the row or its section, or nil; `gender` is nil when the PDF does not say.

### Profile schema (P3)

A closed set of keys; a spec fails on an unknown key or on a profile longer than 80 lines. Sample (`profiles/fin.yml`):

```yaml
id: fin
name: "FIN regional results (heats and riepilogo)"
version: 1
detect:
  header_labels: [POS, "COGNOME E NOME", NAZ, ARRIVO]
  page_text: [Risultati]
  footer_text: ["FEDERAZIONE ITALIANA NUOTO"]
meeting:
  name_lines: 2
  pool: 'V\. (?<pool>25|50)m'
header:
  labels:
    POS:              {field: rank}
    CR:               {field: lane}
    CRS:              {field: lane}
    BATT:             {field: heat}
    "COGNOME E NOME": {field: name, align: left}
    STAFFETTA:        {field: relay_name, align: left}
    ANNO:             {field: year}
    NAZ:              {field: nation_or_category}
    "SOCIETA'":       {field: team, align: left}
    ARRIVO:           {field: timing, align: right}
    PUNTI:            {field: score}
    Record:           {field: ignore}
  lap_labels: '^(?<len>\d{2,4}) ?m$'
sections:
  event:    {match: event_title}
  category: {match: '^MASTER (?<cat>\d{2,3}[MF])$'}
  heat:     {match: '^(?:ACCORP\.\S+ )?Serie (?<heat>\d+|unica)(?: di \d+)?(?: [SD]X)?$'}
  unranked: {match: '^NON CLASSIFICATI$', sets: {disqualified: true}}
ignore: ['^Pubblicata: ', '^Elaborazione dati a cura', '^Page \d+$']
record:
  anchor: [rank, lane]
  status_in: timing
  continuation: {laps: delta_row, text: append, note: dsq_reason}
relay:
  when: {header_has: STAFFETTA}
  swimmer_rows: {count: 4, fields: [name, year, nation_or_category]}
defaults:
  gender: from_event_or_category
  category: from_naz_else_compute
```

What keeps profiles small: no cell-content regexps (types come from `Tokens`), no per-distance variants (lap bands come from the page header), regexps only for detection, section titles, ignore lines and one lap token, and a mandatory fixture and spec per profile. No Ruby hook classes until a family proves it needs one.

### LT4 output (P4)

Root: `layoutType: 4`, `meetingName`, `meetingURL`, `resultsPdfURL`, `dates`, `place`, `poolLength`, `seasonId`, `swimmers` (keyed `G|LAST|FIRST|YEAR|TEAM`, relay-only swimmers included), `teams`, `events`, `teamRankings`, `_meta`.

- Individual result: `ranking, swimmer, gender, team, timing, category, heat, heat_position, lane, disqualified, disqualification_notes, standard_points, nation, laps[{distance, timing, delta}]`.
- Relay result: the same plus `relay: true`, `relay_name`, `laps[{distance, delta, swimmer}]`.

## Reuse

`Parser::Timing.from_l2_result` (`app/strategies/parser/timing.rb:45`), `Parser::Score`, `Parser::EventType.from_l2_result` / `.normalize_event_title` (`event_type.rb:42,104`), `Parser::SessionDate.from_eu_text` (`session_date.rb:66`), `PdfResults::CategoriesCache#normalize_category_code` / `#find_category_for_age`, `Import::CategoryComputer.compute_category` / `.compute_relay_category`, `Import::SwimmerNameSplitter.split_complete_name`, `PdfManifests::Lt4Builder::{STROKE_CODES,VALID_DISTANCES,LABEL_STROKE_RE}`, `PdfResults::ScanState`, `Sources::Cleanup::Mover.same_content?`. From `L2Converter` port only `event_title_is_a_relay?` (`:126`) and the two-digit-year rule (`:1624`); do not depend on the class.

## Rules for every phase

- Every Ruby file starts with `# frozen_string_literal: true`; new copy gets `en` and `it` keys.
- `bundle exec rubocop -a` is clean on the files of the phase.
- An agent runs only its own specs (the MySQL test DB is shared). The coordinator runs the full suite between waves, bumps `lib/version.rb` (next: 0.10.113), writes the `CHANGELOG.md` entry and commits.
- Never a bare `bin/rails db:prepare` or `db:migrate`.
- Specs never write into the real `crawler/data`; fixtures go under `spec/fixtures/pdf_results/`.
- At most 3 agents at once.

## Phases

### P0: scoring harness and `Records` (wave 1, Sonnet)

- **Goal:** a way to score an extraction before any engine code exists, and the shared structs.
- **Scope:** `records.rb`; `scoring.rb` (`PdfResults::Scoring.call(candidate_hash, truth_hash) => report`); `lib/tasks/pdf_results.rake` with `pdf_results:score candidate= truth=` and `pdf_results:fixture pdf= page= out=` (writes a TSV excerpt of one page); `spec/fixtures/pdf_results/`.
- **Steps:** structs from the contract; LT4-vs-LT4 comparer matching events by code and gender, results by swimmer name prefix + year + team, with the measures of the verification table; the two rake tasks.
- **Specs:** the comparer on two hand-made LT4 hashes (identical, one missing result, one wrong time, a truncated name).
- **Exit:** a truth file scores 100% against itself.
- **Out of scope:** any parsing.

### P1: geometry layer (wave 1, Opus)

- **Goal:** words → lines → column bands, as in the contract.
- **Scope:** `geometry/{word,word_source,line,line_builder,column_bands}.rb`; TSV excerpt fixtures (Calvino p1 and p7, Firenze p1, Belluno p1, p15 and p32, Lazio p1 and p6, Verolanuova p3).
- **Steps:** TSV parser; rotated-word filter; centre clustering; header-row detection with multi-word labels and fragment merge (FICR headers wrap into four visual lines); bands seeded by labels, refined by data; assignment by largest overlap.
- **Specs:** one per finding above, on the fixtures.
- **Exit:** each fixture gives the expected line count and band list.
- **Risk:** refinement drifting on sparse pages; refine only from rows that have a value in the first band, fall back to the seed.

### P2: recognisers (wave 1, Sonnet)

- **Goal:** `Tokens` and `Titles`, as in the contract.
- **Steps:** token table; event title to code through the existing `Parser::EventType` and the `Lt4Builder` tables; meeting date and pool.
- **Specs:** table-driven, reusing `spec/fixtures/parser/event_titles-*.yml` where it fits.
- **Exit:** every event title and category string seen in the season-262 PDFs resolves.

### P3: profile engine and the `fin` profile (wave 2, Opus)

- **Goal:** `Records::Document` from pages.
- **Depends on:** P1, P2.
- **Scope:** `profile.rb`, `profile_registry.rb`, `record_reader.rb`, `lap_solver.rb`, `profiles/fin.yml`.
- **Steps:** closed schema; detection per page; section walk; anchor blocks; stacked-label order; type-aware spill; continuation rules; relay blocks; lap solver.
- **Specs:** schema spec; fixture → records for 400m, 800m, relay, DSQ and riepilogo pages.
- **Exit:** every rank anchor on the fixture pages becomes a record.
- **Risk:** the schema growing; the size and key spec.

### P4: LT4 writer, source link, validation (wave 2, Opus)

- **Goal:** the LT4 file and the report, built against hand-made `Records`.
- **Scope:** `lt4_writer.rb`, `source_link.rb`, `validation.rb`.
- **Steps:** root dictionaries with relay-only swimmers; category computed when absent; gender-less keys; `_meta`; header prefill from the crawled LT2 with the same base name (`results.new`, `results.done`, `results.backup/<season>/cleanup-*`); the checks (grounding, lap sums, monotonic laps, rank order, year, anchors vs records, word coverage).
- **Specs:** the writer output loads in `Import::Solvers::SwimmerSolver` and the event solver; one spec per check.
- **Exit:** a synthetic relay stages four relay swimmers in a Phase 5 spec.

### P9: duplicate PDFs (wave 2, Sonnet)

- **Goal:** no more byte-identical PDFs under drifting names.
- **Scope:** crawler download ledger `pdfs/<season>/downloads.json` (`crawler/server/results-crawler.js:575-604`, `crawler/server/utility.js:385-405`, mocha test); clean-up rule `:duplicate_pdf` (`app/services/sources/cleanup/plan.rb:40-42,240-246`, `mover.rb:38-44`); `sources_cleanup.{en,it}.yml`.
- **Steps:** download to `.part`, hash, compare with the ledger, drop the temp file and record an alias when identical; the clean-up keeps the copy with scan state or JSON, else the oldest, and moves the rest with their `.txt` and `.log`.
- **Exit:** the two Campania files show as one keep and one move in the dry run.

### P5: entry point and first end-to-end run (wave 3, Opus)

- **Goal:** the FIN PDFs from the console to Data-Fix.
- **Depends on:** P3, P4.
- **Scope:** `extraction.rb` (`PdfResults::Extraction.call(pdf_path:, data_root:, profile: nil, pages: nil, force: false)`), `rake pdf_results:extract`, the Phase 5 DSQ note, `app/services/season_board/source_probe.rb:69`.
- **Steps:** wire the pieces; back up before any overwrite; run Campania, Calvino, Lalla Cecchi, Flegreo, Sardinia and Lazio.
- **Exit:** the thresholds for unsolved PDFs; Calvino prepares to review in Data-Fix.
- **Risk:** gender-less individual keys in Phase 3; test Campania first.
- **Added after wave 2:** the gaps 1, 3 and 4 above; category ranks for heat-only PDFs (flag `:heat_ranks`), computed from the timings once event, category and gender are known; the meeting date from the link, else from the PDF file name (`YYYY-MM-DD-…`).

### P6: job and Sources UI (wave 4, Sonnet)

- **Goal:** the default button.
- **Operator-visible outcome:** "Extract" on the PDF page, a report card (profile, pages, records, coverage, flags), "Open in Data-Fix", a tab badge, an inbox item when no profile matches, events.
- **Scope:** `PdfExtractJob` (`pipeline`, priority 10, inherits `ApplicationJob`, never raises); `app/controllers/sources/pdfs_controller.rb`; `config/routes.rb:77-80`; `app/views/sources/pdfs/show.html.haml`; `Sources::PdfExtractionReportComponent`; `app/services/sources/index/pdfs.rb:26-34`; `Inbox::Sources::PdfNeedsProfile` (`config/initializers/inbox.rb`); `ScanState` fields `engine`, `profile`, `lt4_path`, `report`; `config/locales/sources.{en,it}.yml`; `spec/config/queue_names_spec.rb`, `spec/automation_boundary_spec.rb`.
- **Exit:** the guard specs are green; extract → report → Open in Data-Fix works in the browser.

### P7: `ficr` profile, benchmark (wave 4, Opus)

- **Goal:** prove the engine against crawler truth.
- **Scope:** `profiles/ficr.yml`, scoring runs on the four FICR PDFs.
- **Exit:** the truth thresholds.
- **Risk:** FICR truncates names at 20 characters; score by prefix.

### P8: `dbmeeting` and `niagara` profiles (wave 4, Opus)

- **Goal:** the remaining unsolved families.
- **Steps:** one profile and one fixture spec each; prefer an engine rule to a hook.
- **Exit:** Firenze and Belluno extract with at least 97% word coverage.

### P10: LLM-drafted profiles (wave 5, Opus design, Sonnet UI)

- **Goal:** a draft profile for a PDF no profile matches.
- **Scope:** `profile_draft.rb` (deterministic draft from a label-synonym dictionary), `profile_assist.rb` (through `PdfManifests::ClientFactory`), a review page (`Shell::Navigation` contextual child), save into `profiles/`.
- **Steps:** the draft; a prompt with one or two pages as line and cell structure, the draft and the report; schema validation of the answer (JSON, never code); preview with score; save.
- **Exit:** with `fin.yml` hidden, the draft for Calvino recovers at least 95% of the hand-written profile's records.
- **Risk:** Ollama on CPU with `num_ctx` 16384; page excerpts capped at about 6k tokens.

### P11: docs, skill, automation switch (wave 5, Sonnet)

- **Scope:** `docs/pdf_processing/*` (mark the grammar guide as legacy), `docs/operator_guide.md`, `docs/data_fix/DATA_STRUCTURES.md`, `CLAUDE.md`, `AGENTS.md`, the `goggles-pdf-format` skill; the switch `auto_pdf_extract` (off) in `DataFix::Automation`, through `SeasonBoard::Scheduler` only; a note on retiring `FormatParser`.

### P12: corrections from the PDFs (after P11; commit and push only on the operator's go)

Decided by the operator on 2026-12-06: the PDF is the source of truth, and the meetings imported from crawler files before the category fix are corrected from their PDFs, then pushed.

Scope measured on the local DB (read-only, script `db_vs_pdf.rb` of the P7 session; pairing by event, birth year, final time and name prefix; rows without a time, NP and DSQ, not compared):

| Meeting (id) | Paired results | Category differs | Rank differs |
|---|---|---|---|
| Verolanuova (20135) | 618 | 2 | 0 |
| Saronno (20137) | 1,269 | 2 | 7 |
| Solidarietà (20151) | 471 | 2 | not printed per category |
| Sporting (20144) | 525 | 0 | 3 |

So the DB already follows the PDFs for 2,867 of 2,883 rows. The 6 category differences are all swimmers at a five-year boundary (born 1957, 1962, 1967, 1972) filed one category too low in a single event; the 10 rank differences are off by one.

**Step 1 done (0.10.118):** `PdfResults::DbComparison` + `rake pdf_results:compare_db (lt4= | pdf=) meeting_id= [limit=] [out=]` (read-only, `while_preventing_writes`). Run on the five meetings with a profile and committed results (reports of the session in its scratch folder; re-run the task to get them again):

| Meeting (id) | Individual PDF / DB / paired | Relays PDF / DB | What differs |
|---|---|---|---|
| Verolanuova (20135) | 650 / 650 / 650 | 18 / 18 | NP/SQ category 10; relay category 14, relay rank 15, relay swimmers missing 17; DSQ notes 7; laps of 1 result missing |
| Saronno (20137) | 1,307 / 1,307 / 1,307 | 84 / 83 | NP/SQ category 19; relay category 66, relay rank 81, relay swimmers missing 83; 1 relay lost; DSQ notes 7 |
| Solidarietà (20151) | 498 / 496 / 496 | 18 / 18 | NP/SQ category 5; relay category 12, relay swimmers missing 17; DSQ notes 11; RISI SARA 200FA stored not disqualified with her 100 m split as the time (mir 1435006) |
| Sporting (20144) | 549 / 548 / 548 | none | NP/SQ category 5; 9 results of ITA 12001 SSD under the other gender; one program with two rank 1; DSQ notes 8; 4 empty laps only in the DB |
| Lalla Cecchi (20147) | 498 / 465 / 465 | none | 805 laps of 241 results missing (imported without laps); 33 not-classified / retired / DSQ rows not in the DB |

- Every paired final time agrees except RISI; every lap on both sides agrees (3,282).
- Convention, not error: the DB stores NP rows as disqualified (Data-Fix rule) and ranks NP/DSQ rows after the timed ones and breaks ties (`Recompute::Ranks`), while the PDF prints no rank for them and a shared rank for ties, and Phase 5's computed ranks use 0 for DSQ and shared ranks for ties. The two rank conventions conflict: to decide before any rank correction.
- Pipeline bug found: the Phase 5 relay import key is program + team + timing (`phase5_populator.rb`), so two relays of one team with the same time in one program collide and one is lost (Saronno 4X50MI, NUOTATORI DEL CARROCCIO 2'53.55).
- Season-262 PDFs with a profile and no results in the DB yet: Campania, Lazio, Calvino, Firenze, Belluno, Flegreo, Sardinia. Without a profile, results in the DB: De Akker, Coopernuoto (Go&Swim).
- What a re-import does: matched individual results are updated in place (program, swimmer, team, badge, rank, time, flags; notes and points only when the source has them), missing laps / relay swimmers / rows are created, nothing is deleted. A result under the wrong gender would NOT be matched (gender is part of the key): a duplicate. Relays bind by program + team only: moving them to their category creates duplicates. So: Lalla Cecchi laps → re-import is safe; categories, gender, RISI, notes, empty laps → targeted operations by id through the Outbox; relays → a new relay operation, or purge + full re-import.

Remaining steps: (1) ~~a read-only report~~ "PDF against DB" per meeting (`rake pdf_results:compare_db pdf= meeting_id=`), listing every differing row, also for NP / DSQ rows and relays; (2) the operator reviews it; (3) the correction itself, either as a Data-Fix re-import of the PDF LT4 (check first that it updates the existing rows instead of duplicating them: FICR cuts names at about 20 characters, and Solidarietà prints no gender) or as a small generated SQL script through the Outbox; (4) push. Extend to the other meetings of the season that have a PDF.

## Verification

```bash
bin/rails pdf_results:extract pdf="crawler/data/pdfs/262/2026-11-01-17°_Memorial_F._Calvino-res.pdf"
bin/rails pdf_results:score candidate="<extracted -lt4.json>" \
  truth="crawler/data/results.done/262/2026-10-25-25Trofeo_Master_Citta_di_Verolanuova-lt4.json"
bundle exec rspec spec/strategies/pdf_results spec/jobs/pdf_extract_job_spec.rb spec/requests/sources
bundle exec rspec spec/automation_boundary_spec.rb spec/config/queue_names_spec.rb spec/i18n_parity_spec.rb spec/services/shell/navigation_spec.rb
```

Unsolved PDFs (no truth): records equal rank anchors on every page; word coverage at least 98% per page; lap-sum failures under 1% (FIN, Niagara); zero ungrounded values; Calvino p7 gives five relay results with four swimmers each.

Against crawler truth (Verolanuova: 667 results, 312 swimmers, 61 teams):

| Measure | Threshold |
|---|---|
| Result recall | ≥ 99% |
| Final time, exact | ≥ 99.5% |
| Category and rank | ≥ 99% |
| Swimmer name, prefix match | ≥ 99% |
| Swimmer name, exact | ≥ 90% |
| Team, exact after wrap rejoin | ≥ 97% |
| Cumulative laps present on both sides | ≥ 99% |
| DSQ flag | 7 of 7 |

In the app (from P6): Sources › PDFs › a 262 PDF › Extract → report card → Open in Data-Fix → the prepare reaches review; the FIN board row moves to results ready.

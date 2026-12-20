# Deferred minors sweep, implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** close every item of `docs/plans/deferred-minors.md` (the Minor findings of the reviews of 0.20.21-0.20.36), fixed or ruled out on the record.

**Architecture:** five deliveries by area, one version each, committed on `main` and not pushed until Steve is back (his decision of 2026-12-20: "I'm all for going through the whole deferred list"). Each delivery: TDD per item, the focus groups of its area (`bundle exec rspec --tag <group>`, `spec/support/focus_groups.rb`; Steve's rule of 2026-12-20, from 0.20.38 on), rubocop, one final review by a fresh opus agent with ONE fix pass for its Critical and Important findings, CHANGELOG entry and version bump. Each fixed line leaves `deferred-minors.md`; a line not fixed stays there with the ruling that keeps it.

**Spec:** `docs/plans/deferred-minors.md` (each line states the defect and, often, the fix).

## Global Constraints

- Every Ruby file starts with `# frozen_string_literal: true`; rubocop targets Ruby 3.1.4 (no anonymous `*` / `**` forwarding).
- Specs never touch the real `crawler/data` nor reach external sites; swimmer names in new specs from FFaker NameIT (TSV fixtures too).
- The MySQL test DB is shared: one suite at a time, targeted runs with `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3`. The whole suite (`SKIP_SYSTEM=1 bundle exec rspec`) runs once at the end of the sweep (or as a day's last run), not per delivery.
- A reader change (profiles, tokens, record reader) is checked with `bin/rails pdf_results:regress` on every season with a baseline before its commit.
- Never commit `crawler/crawler-status.json`.

## Deliveries

| Version | Area | Sections of deferred-minors.md |
|---|---|---|
| 0.20.37 | PDF rake tasks | `pdf_results:regress` (T1), `pdf_results:compare_crawl` (T2) |
| 0.20.38 | PDF reader | F4, F6 + F3, F1, F2, `goandswim` |
| 0.20.39 | crawls and crawl fallback | D1, D2, Go&Swim crawler, D4, D5 |
| 0.20.40 | external watchers | E1, E2 + E3 |
| 0.20.41 | Data-Fix | cut-name swimmers (0.20.35), team keys (0.20.36) |

Each later delivery gets its task list here when it starts (the code it touches is read then, not now).

## Review Focus (0.20.37)

1. A rake argument that used to work (`limit=all`, `limit=5`, no `limit`, `out=` into an existing folder) must keep working.
2. A baseline written by 0.20.36 (absolute PDF paths in failed messages) compared with 0.20.37 must not show every failed PDF as changed.
3. `pdf_results:score` prints the Scoring report too: a lap only the candidate has must not change any percentage.
4. A crawl LT4 whose results sit only in relays is a crawl with results.
5. Event genders: a code printed with a gender on both sides that differ must still be noted.

---

## 0.20.37: the PDF rake tasks

### Task 1: rake arguments checked before any reading

**Files:** create `app/strategies/pdf_results/rake_args.rb`, spec `spec/strategies/pdf_results/rake_args_spec.rb`; modify `lib/tasks/pdf_results.rake` (regress, compare_db, compare_crawl); rake specs of the three tasks.

**Interfaces:** `PdfResults::RakeArgs.limit(text, default:)` → Integer (positive digits), `nil` ('all'), `default` (blank); raises `ArgumentError` otherwise ("-1", "0", "x"). `PdfResults::RakeArgs.out_path(text)` → `nil` (blank) or the expanded path; raises `ArgumentError` when its folder does not exist.

- [ ] RED: `rake_args_spec` (each case above); rake specs: `limit=-1` on regress, compare_db, compare_crawl exits 1 with the usage before any extraction; `out=<missing folder>/x.json` on compare_db and compare_crawl exits 1 before any extraction.
- [ ] GREEN: the three tasks call RakeArgs first; an `ArgumentError` prints the usage line plus its message and exits 1.

### Task 2: `pdf_results:regress` guards

**Files:** `lib/tasks/pdf_results.rake`, `spec/tasks/pdf_results_regress_rake_spec.rb`.

- [ ] RED: a corrupt baseline file exits 1 naming the season, before any extraction; `save=1` on a season with no PDF keeps the existing baseline byte for byte, prints "no PDF" for that season and exits 1 at the end.
- [ ] GREEN: every baseline parsed (JSON) before the first PDF is read; save skips an empty season.
- [ ] desc: "About 10 minutes for three seasons" (measured about 9).

### Task 3: `pdf_results:regress` report

**Files:** `app/strategies/pdf_results/regress/{summary,diff,formatter}.rb` and their specs.

- [ ] RED: `Summary.clean_message` keeps only the file name of an absolute `.pdf` path; a stored summary with `/x/pdfs/242/a.pdf` in its message against a current one with `/x/pdfs.done/242/a.pdf` is `:unchanged`; a new PDF not read prints `x.pdf (new): failed - <message>` (also `no_profile`); `cancel_equal` on 20,000 rows takes well under a second (linear: one tally per side).
- [ ] GREEN: Summary stores the cleaned message; Diff compares cleaned messages (old baselines included); Formatter's new-PDF line; `cancel_equal` with two tallies.

### Task 4: `Extraction` refuses `season_id:` without `output_dir:`

**Files:** `app/strategies/pdf_results/extraction.rb`, `spec/strategies/pdf_results/extraction_spec.rb`.

- [ ] RED: `Extraction.call(pdf_path:, season_id: 242)` with no `output_dir` → status `:failed`, message names both arguments, nothing written.
- [ ] GREEN: the check first in `#call`.

### Task 5: `pdf_results:compare_crawl` report

**Files:** `app/strategies/pdf_results/crawl_comparison.rb`, `app/strategies/pdf_results/scoring/comparer.rb`, `lib/tasks/pdf_results.rake`, specs `crawl_comparison_spec`, `scoring_spec`, `pdf_results_compare_crawl_rake_spec`.

- [ ] RED:
  - a crawl file with no result in any event (a manifest LT4; an LT2 file) → the task exits 1 with "holds no results" before any extraction;
  - gender notes leave out the events without results and the blank genders ("50SL: PDF  / crawl F, M" is gone); a code whose genders differ on both sides is still noted;
  - a lap only the PDF has counts as "Crawl empty" of the laps field; Scoring's laps percentage does not change;
  - a name pair equal by `DbComparison::Names.match_one` (a FICR cut name of 15+ characters, a cut on a word boundary) counts as equal, not as a name difference; "rossi maria" / "rossi mariangela" stays a difference;
  - a relay pair with a different time and a lap difference print as in the formatter (`relay time` and `laps` lines, "lap 100").
- [ ] GREEN: the check in the task; `genders` over events with results, blank genders dropped, a code noted only when both sides have one; `Comparer#score_laps` counts the candidate-only laps as `no_truth`; CrawlComparison moves the Names-equal name mismatches to equal.

### Task 6: docs and release

- [ ] CHANGELOG 0.20.37, `lib/version.rb` PATCH '37', the rake task descs, `docs/pdf_processing/result_extraction.md` lines on the two tasks if they mention the changed behaviour, the T1/T2 lines removed from `deferred-minors.md`.
- [ ] Related groups (`spec/strategies/pdf_results`, `spec/tasks/pdf_results_*`), then the full suite alone, rubocop on the changed files.
- [ ] `pdf_results:regress` on every season (the reader is unchanged: 0 changed expected, apart from the cleaned messages).
- [ ] Final review (opus), one fix pass, commit on main.

---

## 0.20.38: the PDF reader

Reference: the baselines saved at 0.20.37 (`tmp/pdf_regress/*.json`, every season with PDFs, reader unchanged since 0.20.36). Each task that touches the reader ends with `pdf_results:regress` on the seasons it can change (`only=` while iterating), the whole set before the commit; every changed row is explained in the ledger.

### Review Focus (0.20.38)

1. A team or relay name whose real tail is a capital word plus a capitalised one ("Amici Nuoto VVF Modena", "Team Lombardia Nuoto MGM Sport") must keep its tail.
2. Two swims of one listing with the same name, year and time (FICR's over-80 repeat) must still be merged; two different swimmers whose names start alike must not.
3. A heat heading without a gender ("Serie 05", "» segue Serie 06") reads as before.
4. A lap line with no status reads as before; a status on the anchor line is still the record's status.
5. A relay with all its years printed pairs each year with its swimmer as before.

### Task 7: FICR heat headings with the gender (F4)

**Files:** `app/strategies/pdf_results/profiles/ficr.yml` (version 6), a ficr reader spec.
- [x] RED: "Serie 02 Femmine" / "Serie 01 Maschi" lines give their rows the heat and are no unknown lines.
- [x] GREEN: the `heat` pattern takes an optional gender word. Regress: Baldesio 2026 (166 lines) and every ficr PDF.

### Task 8: a riepilogo with BATT / CRS columns keeps a lane-only row in its "Non classificati" section (F4)

**Files:** TSV fixture of Sicilia 2025 p. 75 (record-holder names replaced with FFaker names), a fin reader spec. Test only: pins the current reading.

### Task 9: whole names and repeats (F6 + F3)

**Files:** `app/strategies/pdf_results/record_reader/event_book.rb`, `swim_key.rb`, `tokens.rb` specs.
- [x] RED: a relay name whose longer copy ends with one of the relay's swimmers ("<team> <SURNAME Name>") keeps the team form; two copies equal apart from case keep the existing copy's casing; two different swimmers of one listing, one name the start of the other, same year and time, are both kept; unit specs for `Tokens.same_or_cut_name?` and `SwimKey`.
- [x] GREEN: `whole_of` refuses a tail that is a swimmer of the record (withdrawn by the final review: on the real Flegreo page the glued swimmer is the relay's fourth, printed with no year, never read as a leg; fixed instead in `SwimmerRows`, a name-only line aligned with the swimmer rows, with a spec on that page); equal sizes keep the existing name; `repeat_of` (same listing) needs the exact name (a listing prints every name at one width; the cut-name rule stays for the earlier listings).
- [x] The status read in a heat-position cell: decided when the code is read (a fallback status or a flag), with its spec.

### Task 10: flags of merged copies and the stacked cells (F2)

- [x] RED/GREEN: `EventBook#merge` keeps one flag per [code, message].
- [x] Unit specs for `LineCells` and `FieldSheet` (test only).

### Task 11: Niagara lap lines (F1)

- [x] RED/GREEN: a status token on a lap line ("SQU" under FINALE) is not read under the header bands (`RecordBuilder#lap_row_bands`).
- [x] The 800 m Pos band and `Laps#next_level`: fixed when a spec can show the wrong reading, else a ruling (output correct today, no corpus case).
- [x] Spec gaps: the extended gap ending on a status line (ASS / RIT), no extension once the record has a time.

### Task 12: `goandswim` (0.20.29)

- [x] The bracketed first-leg time and the stray De Akker "53"36": no lap delta from either (RED/GREEN on fixtures of the two pages).
- [x] Relay years in print order, a relay without "~" rows, the third title line of the Emilia-Romagna regionals: fixed when the layout gives a generic rule, else a ruling.

### Task 13: docs and release

- [x] CHANGELOG 0.20.38, version PATCH '38', profile version notes, `result_extraction.md`, the reader lines out of `deferred-minors.md`; regress on every season; focus groups `pdf_parsing`, `data_import` and `guards`, rubocop; final review (opus), one fix pass, commit on main.

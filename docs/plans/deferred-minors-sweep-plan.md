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
| 0.20.41 | PDF reader (added 2026-12-20, Steve's ruling) | a time printed on a 50 m swim of a meeting with 50 m splits |
| 0.20.42 | Data-Fix and spec focus groups | cut-name swimmers (0.20.35), team keys (0.20.36), spec focus groups |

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

- [x] RED: `rake_args_spec` (each case above); rake specs: `limit=-1` on regress, compare_db, compare_crawl exits 1 with the usage before any extraction; `out=<missing folder>/x.json` on compare_db and compare_crawl exits 1 before any extraction.
- [x] GREEN: the three tasks call RakeArgs first; an `ArgumentError` prints the usage line plus its message and exits 1.

### Task 2: `pdf_results:regress` guards

**Files:** `lib/tasks/pdf_results.rake`, `spec/tasks/pdf_results_regress_rake_spec.rb`.

- [x] RED: a corrupt baseline file exits 1 naming the season, before any extraction; `save=1` on a season with no PDF keeps the existing baseline byte for byte, prints "no PDF" for that season and exits 1 at the end.
- [x] GREEN: every baseline parsed (JSON) before the first PDF is read; save skips an empty season.
- [x] desc: "About 10 minutes for three seasons" (measured about 9).

### Task 3: `pdf_results:regress` report

**Files:** `app/strategies/pdf_results/regress/{summary,diff,formatter}.rb` and their specs.

- [x] RED: `Summary.clean_message` keeps only the file name of an absolute `.pdf` path; a stored summary with `/x/pdfs/242/a.pdf` in its message against a current one with `/x/pdfs.done/242/a.pdf` is `:unchanged`; a new PDF not read prints `x.pdf (new): failed - <message>` (also `no_profile`); `cancel_equal` on 20,000 rows takes well under a second (linear: one tally per side).
- [x] GREEN: Summary stores the cleaned message; Diff compares cleaned messages (old baselines included); Formatter's new-PDF line; `cancel_equal` with two tallies.

### Task 4: `Extraction` refuses `season_id:` without `output_dir:`

**Files:** `app/strategies/pdf_results/extraction.rb`, `spec/strategies/pdf_results/extraction_spec.rb`.

- [x] RED: `Extraction.call(pdf_path:, season_id: 242)` with no `output_dir` → status `:failed`, message names both arguments, nothing written.
- [x] GREEN: the check first in `#call`.

### Task 5: `pdf_results:compare_crawl` report

**Files:** `app/strategies/pdf_results/crawl_comparison.rb`, `app/strategies/pdf_results/scoring/comparer.rb`, `lib/tasks/pdf_results.rake`, specs `crawl_comparison_spec`, `scoring_spec`, `pdf_results_compare_crawl_rake_spec`.

- [x] RED:
  - a crawl file with no result in any event (a manifest LT4; an LT2 file) → the task exits 1 with "holds no results" before any extraction;
  - gender notes leave out the events without results and the blank genders ("50SL: PDF  / crawl F, M" is gone); a code whose genders differ on both sides is still noted;
  - a lap only the PDF has counts as "Crawl empty" of the laps field; Scoring's laps percentage does not change;
  - a name pair equal by `DbComparison::Names.match_one` (a FICR cut name of 15+ characters, a cut on a word boundary) counts as equal, not as a name difference; "rossi maria" / "rossi mariangela" stays a difference;
  - a relay pair with a different time and a lap difference print as in the formatter (`relay time` and `laps` lines, "lap 100").
- [x] GREEN: the check in the task; `genders` over events with results, blank genders dropped, a code noted only when both sides have one; `Comparer#score_laps` counts the candidate-only laps as `no_truth`; CrawlComparison moves the Names-equal name mismatches to equal.

### Task 6: docs and release

- [x] CHANGELOG 0.20.37, `lib/version.rb` PATCH '37', the rake task descs, `docs/pdf_processing/result_extraction.md` lines on the two tasks if they mention the changed behaviour, the T1/T2 lines removed from `deferred-minors.md`.
- [x] Related groups (`spec/strategies/pdf_results`, `spec/tasks/pdf_results_*`), then the full suite alone, rubocop on the changed files.
- [x] `pdf_results:regress` on every season (the reader is unchanged: 0 changed expected, apart from the cleaned messages).
- [x] Final review (opus), one fix pass, commit on main.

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

---

## 0.20.39: crawls and crawl fallback

Reference: the regress baselines saved at 0.20.38 (no reader change is planned here; a regress runs only if one happens). Verification per task: its own specs (mocha for `crawler/`, `cd crawler && npm test`), then the focus groups `crawls`, `data_import`, `pdf_parsing` and `guards` before the commit.

### Review Focus (0.20.39)

1. A FICR crawl with swimmers and a meeting date is normalised exactly as before (same categories, same mark, same phases left stale).
2. A FICR crawl row with a `Conc` keys, merges and gets its laps as before (only rows without `Conc`, or a history without `NumConc`, change).
3. A provider URL valid today (`valid_url?`) names the same provider; FIN and Microplus URLs keep theirs.
4. `link!` on a free crawl still links it, rebases the steps and records the event.
5. A board row whose PDF and crawl choice did not change keeps its state, fingerprint and buttons.

### Task 14: category rule for provider crawls (D1)

**Files:** `app/services/data_fix/source_resolver.rb`, `app/services/data_fix/category_recomputer.rb`, `app/services/sources/crawl_kinds.rb`, `docs/plans/ficr-crawl-fallback-design.md`, their specs.
- [x] RED/GREEN: the normalisation log line counts the skipped categories (`skipped=<n>`).
- [x] RED/GREEN: a crawl with no swimmers (relays only) is not recomputed (`CategoryRecomputer.swimmers?(data)`): no `InvalidSource` warning on each request, the file untouched.
- [x] RED/GREEN: `CrawlKinds.provider_of` names the provider from the URL's host (a FICR `meetingURL` with a raw space is still FICR); `valid_url?` unchanged.
- [x] Docs: the design doc's spike hypothesis "a swimmer printed twice in the PDF" gets the spike's answer (not so); the "no change needed" deferred line leaves.

### Task 15: FICR crawler keys and `compare_crawl imported=1` (D2)

**Files:** `crawler/server/ficr-crawler.js`, `crawler/test/ficr-crawler.test.js`, `app/strategies/pdf_results/crawl_comparison/imported.rb`, `lib/tasks/pdf_results.rake`, `spec/tasks/pdf_results_compare_crawl_rake_spec.rb`.
- [x] RED/GREEN (mocha): `competitorKey` without `Conc` includes the team (two homonyms of two teams, same year, are two rows).
- [x] RED/GREEN (mocha): the history fallback without `NumConc` gives no laps when the swimmer has two results in the event (a warning instead); `NumConc` and `Conc` compared as strings.
- [x] RED/GREEN (mocha): the individual `addResult` key with `Conc` includes the swimmer; without `Conc`, the heat (ruling if a case says otherwise).
- [x] Mocha gaps: rows without `Conc`, a history matching no result, the `staffetta` redirect.
- [x] RED/GREEN: `Imported` on a crawl with no swimmers keeps the crawl's categories (no backtrace); without a meeting date the rake says the categories are the crawl's, not "by its rule"; a row whose category stays blank gets no rank (Phase 5 would compute it from the year of birth); the rake spec covers `imported=1`.
- [x] CHANGELOG 0.20.28 wording: ruled in the 0.20.39 entry (the Solidarietà DSQ printed without a time), not rewritten.

### Task 16: Go&Swim crawler (0.20.29)

**Files:** `crawler/server/goandswim-crawler.js`, `crawler/test/goandswim-crawler.test.js`.
- [x] RED/GREEN (mocha): a status "N" row with a time is not ranked and gives a warning (ruling on its time).
- [x] Mocha: an individual "Fuori Gara" row keeps its time, flagged out of race, never ranked.

### Task 17: crawl link (D4)

**Files:** `app/services/sources/crawl_link.rb`, `app/services/season_board/pdf_extract_planner/row_rules.rb`, the cleanup rules, `crawler/server/*` (output writer), one provider constant, their specs.
- [x] RED/GREEN: `link!` refuses a source with a pending prepare or commit run, like `Cleanup::Safety#busy_base_refusal`; a JSON it cannot read gives `Refused`, not a 500.
- [x] RED/GREEN: `link!` refuses a file that is not a crawl LT4 (`*-lt4.json` of the season folder, no phase file).
- [x] RED/GREEN: a linked crawl archived in `results.done` without a commit does not count as `:results_archived`.
- [x] The clean-up of the FIN entry's result-free LT2 blocked by a linked crawl in review: fixed or ruled when read.
- [x] Crawler: a re-crawl under another file name keeps the link; a request with an id keeps `fin_event_link`; `writeOutput` tested (mocha).
- [x] One constant for `%w[ficr goandswim]` (`Sources::CrawlKinds::PROVIDER_KINDS`); `crawl_link_spec`'s FIN case excluded by provider.

### Task 18: PDF vs crawl choice (D5, M1-M7)

**Files:** read when the task starts (`DataFix` Step 1 card, `SeasonBoard` state and fingerprint, Sources Results tab, Health meetings).
- [x] M1 Step 1 card: a "Switch to the PDF" button; M2 an ok reading whose LT4 is gone is not trusted; M4 the board fingerprint sees the choice changes; M5 the card's crawl JSON memoized; M6 Sources Results tab and Health meetings use the choice; M7 the FIN results crawl seen by the lookup. Each RED/GREEN, or a ruling when no spec can show it.

### Task 19: docs and release

- [x] CHANGELOG 0.20.39, PATCH '39', the D1/D2/Go&Swim/D4/D5 lines out of `deferred-minors.md` (or kept with their rulings); focus groups `crawls`, `data_import`, `pdf_parsing`, `guards`, mocha, rubocop; final review (opus), one fix pass, commit on main.

## 0.20.40: external watchers

The E1 (0.20.32) and E2 + E3 (0.20.33-0.20.34) sections of `docs/plans/deferred-minors.md`. Specs never reach the sites (WebMock / fake `http:`). Focus groups: `--tag external_watch --tag guards` (i18n parity), plus `spec/services/data_fix/crawl_comparison_summary_spec.rb` and `spec/components/data_fix/source_choice_component_spec.rb` (crawls).

### Review Focus (0.20.40)

1. A site answer with listings is matched, stored and reused exactly as before (same verdicts, same 10-minute reuse).
2. An edition written with `°` (Arabic or Roman) and the seasonal words already listed give the same signals as before.
3. A run with board rows re-scores the undecided listings as before; confirmed / dismissed / crawled ones are never re-scored.
4. A planner pass with a readable ops DB queues the same crawls as before (one per row, budget, never twice a listing that was crawled or failed).
5. The inbox shows the same questions when fewer than MAX_ITEMS doubtful listings exist.

### Task 20: edition and seasonal words (E1 names.rb)

**Files:** `app/services/external_watch/names.rb`, `spec/services/external_watch/names_spec.rb`

- [x] RED/GREEN: `Names.edition('II^ Trofeo Abruzzo') == 2`, `'XVIIIº Memorial' == 18`, `'IIIª Coppa' == 3`, `'XXI° Trofeo' == 21` (as today), `'Trofeo Città di X' == nil`.
- [x] RED/GREEN: `Names.seasonal_words` takes the inflected forms (`invernali`, `estivi`, `estive`, `estivo`, `primaverile`, `primaverili`, `autunnale`, `autunnali`, `natalizia`, `natalizie`, `natalizi`) and `Names.words` no longer lists them; `pasquale` stays a distinctive word (a first name: "Memorial Pasquale ...").

### Task 21: site readers and timeouts (E1 sites, http)

**Files:** `app/services/external_watch/sites/{ficr,go_and_swim}.rb`, `app/services/external_watch/http.rb`, their specs

- [x] RED/GREEN: Go&Swim `[]` is a failed SiteResult ("empty list"); a non-empty list where no entry has a season key like `26-27` is failed ("unexpected season keys"); a list with other seasons only stays ok with 0 listings.
- [x] RED/GREEN: a FICR entry whose Place dates disagree with `Data` gets the widest span of the two (first = min, last = max): the matcher sees both days (an event longer than MAX_SURE_DAYS is probable at most).
- [x] RED/GREEN: `Http::OPEN_TIMEOUT == 10`, `Http::READ_TIMEOUT == 15`, passed to `Net::HTTP.start`.

### Task 22: the run (E1 run.rb)

**Files:** `app/services/external_watch/run.rb`, `spec/services/external_watch/run_spec.rb`

- [x] RED/GREEN: a stored answer with 0 listings is not reused (a new request).
- [x] RED/GREEN: with no FIN rows (empty board), a stored undecided listing keeps its verdict and candidates; a new listing is stored unmatched (re-scored at the next run).
- [x] RED/GREEN: a save error on the second site leaves the first site's summary (with its counts) and gives the second an error; `Summary#ok?` false.

### Task 23: planner, inbox, controller, switch help (E2)

**Files:** `app/services/external_watch/crawl_planner.rb`, `app/jobs/source_crawl_job.rb`, `app/services/inbox/sources/external_matches.rb`, `app/controllers/external_listings_controller.rb`, `config/locales/{season_board,pipeline_automation}.{en,it}.yml`, specs

- [x] RED/GREEN: the planner queues nothing when the trace cannot be read (ops read error): fail closed.
- [x] RED/GREEN: an automatic provider crawl refused at start (switch off) records `external_watch.auto_crawl_released` for its listings (site + url, not crawled/dismissed); the planner counts a listing attempted only when its last `auto_crawl_queued` is newer than its last `auto_crawl_released`. A DB-restore skip of an automatic provider crawl does the same (`skipped_by_db_restore`, ops DB only).
- [x] RED/GREEN: the inbox shows the doubtful listings of open rows even when the MAX_ITEMS newest are on rows with results (filter before the limit).
- [x] RED/GREEN: an invalid crawl request (e.g. a listing URL the site's kind refuses) flashes "crawl_invalid" naming the problems, never "already queued or running".
- [x] `auto_external_crawl` help (en/it): the crawls follow each check: the daily one (switch above) or the board's Check button.

### Task 24: the comparison card (E3)

**Files:** `app/services/data_fix/crawl_comparison_summary.rb`, `app/components/data_fix/source_choice_component.rb`, `config/locales/data_fix_pipeline.{en,it}.yml`, specs

- [x] RED/GREEN: the card's "fields" names come from i18n (`data_fix.source_choice.comparison.fields.<field>`, falling back to the field name); Italian labels in `it`.
- [x] RED/GREEN: a comparison that raises is cached as nil (the second call does not compare again).
- Ruling candidates: the full text report stays in English (it is the `pdf_results:compare_crawl` report, shared with the terminal); the crawl file parsed twice on a cold cache stays (each read cached per file version).

### Task 25: docs and release

- [x] CHANGELOG 0.20.40, `lib/version.rb` PATCH '40', the E1 / E2 + E3 lines removed from deferred-minors (or kept with their ruling), docs (`docs/season_board.md` external watchers section).
- [x] Focus groups `--tag external_watch --tag guards --tag crawls`, rubocop on the changed files; commit; final review (opus); one fix pass; commit.

## 0.20.41: PDF reader, a value printed on a 50 m swim of a meeting with 50 m splits

Steve's ruling of 2026-12-20 (the Emilia-Romagna 2025 regionals, 25 m pool, timing plates on one side only): when a PDF shows that its splits are taken every 50 m, a time printed on a 50 m swim is not a lap. The longer swims already get 50 m laps (`Laps#respace!`, even spacing: a 100 m printing 1 split gets it at 50 m). In the 15 GoAndSwim PDFs of seasons 242-262, every 100 m swim with splits prints exactly one; only Emilia 2025 prints a time on 9 of its 50 m swims (all 50 m butterfly, each 0.07-4.15 s faster than the final, which ranks and points follow). No per-row warning for 50 m laps in a 25 m pool (every row of every 25 m GoAndSwim PDF); no lap-length button until a mixed case shows up (none in the 15 PDFs).

Data-Fix minors move to 0.20.42.

### Review Focus (0.20.41)

1. A PDF whose 100 m swims print 3 splits (25 m step), or no splits, or a mix: the 50 m swims keep their laps exactly as before.
2. Relays: never touched (their legs, not the 50 m individual swims).
3. A PDF with fewer than MIN_EVIDENCE 100 m swims with splits: unchanged.
4. Every other PDF of `pdfs/` and `pdfs.done/` reads exactly as before (`pdf_results:regress` against the 0.20.38 baseline).
5. The dropped time stays visible: a warning on the row naming it (validation report, Data-Fix Step 1 warnings).

### Task 26: FiftySplits pass

**Files:** create `app/strategies/pdf_results/record_reader/fifty_splits.rb`; modify `app/strategies/pdf_results/record_reader.rb` (after `NameOrTeam.settle`), `app/strategies/pdf_results/profiles/goandswim.yml` (version 3, note), `docs/pdf_processing/result_extraction.md`; test `spec/strategies/pdf_results/record_reader/fifty_splits_spec.rb`.

**Interfaces:** `PdfResults::RecordReader::FiftySplits.settle(events) -> events` (Records::Event list, results changed in place); `MIN_EVIDENCE = 5`; flag code `:lap_not_a_split` (severity :warn), message naming the printed time(s).

- [x] RED: with 5+ individual 100 m results each holding exactly one lap at 50 m, a 50 m individual result with laps loses them and gets one `:lap_not_a_split` warning naming the printed time; a 50 m result without laps gets nothing.
- [x] RED: unchanged when one 100 m result holds 3 laps (25 m step), when fewer than MIN_EVIDENCE 100 m results hold laps, for a relay of 4x50 m, and when there is no 100 m event.
- [x] GREEN, then `pdf_results:regress seasons=182,192,202,212,222,232,242,252,262` against the 0.20.38 baseline: only the 9 Emilia 2025 rows change (laps dropped, warning), plus the goandswim version bump.
- [x] Focus groups `--tag pdf_parsing --tag guards`; rubocop; CHANGELOG 0.20.41, PATCH '41'; commit; final review (opus); one fix pass.

## 0.20.42 notes: Data-Fix minors and spec focus groups (mapped 2026-12-20 at 66667d58, read-only; task list to write when the delivery starts)

Every line of `deferred-minors.md` "Data-Fix" and "Spec focus groups" is still true at HEAD. Per line: where, smallest fix, the spec that fails first.

1. **Two-year keys, same name and year on the cards** — `DataFix::SharedSwimmerIds#twins?` (`shared_swimmer_ids.rb` ~239-249) compares the key years before the card names. Fix: compare the card years (`year_of_birth` when positive, else the key's). Spec: `spec/services/data_fix/verdicts/phase3_spec.rb`, describe "two new swimmers of one team whose names may be one swimmer (0.20.35)": two rows, keys with 2004 / 2005, cards both 2004 → `new_swimmer_twins` blocks. Bump `VERDICT_VERSION` (`pipeline.rb`, now 8).
2. **`better_new_twin` scans every entry** — `annotate_same_swimmers!` / `same_swimmer_of` / `better_new_twin` (`shared_swimmer_ids.rb` ~137-233), `identity` not memoized; m × n `same_swimmer?` calls (n ≈ 2,000 → the ~25 %). Fix: bucket the entries by normalized last name (`identity[0]`, exact for both rules; the year is not: a missing year matches any), keep each entry's list index (order pinned: bound first, longest name, ties to the earlier index). Guard spec in `shared_swimmer_ids_spec.rb`: 60 distinct last names → `same_swimmer?` called at most 60 times (about 3,540 today).
3. **`TeamAliases` quadratic** — `analyse` (`combination(2)`, ~135) and `twin_pairs_of` (~148-158; `joinable?` runs before the cheap `question?`). Fix: swap to `question? && joinable?`, keep `norm.delete(' ')` once per key; exact bucketing: new keys by the first 8 characters of the space-less norm (a 15+ character norm has 8+), bound keys by `team_id`, answered pairs from `alias_of`. The groups must stay identical (the `p2_aliases` digest). Guard: 60 distinct new keys → `cut_of` at most 60 times.
4. **`store_apart!` on a bound card** — `twin_answers.rb` ~50: write the mirror only `unless other['swimmer_id'].to_i.positive?` (team cards keep it). Cosmetic; or close it as won't-fix.
5. **Alias counted as new; empty Verify** — `CommitSummary` (`commit_summary.rb` ~50) splits without dropping unbound aliases (do as `verdicts/phase2.rb` ~31); `_team_scores_card.html.haml` ~24-35 and `_team_form_card.html.haml` ~20-24 should follow `same_team_as` (set by `annotate!`). Specs: `commit_summary_spec.rb` (two new keys, one cut → `new: 1`), `teams_controller_team_scores_spec.rb`, `team_twins_spec.rb` (Verify URL carries the whole key). The swimmers row counts `same_swimmer_as` the same way (outside the line).
6. **Equal once normalised** — `TeamAliases#cut_of` (~197-203) returns nil for equal norms. Fix: `:same` when the space-less norms are equal, accepted by `automatic?` for two new keys (no length limit); `question?` then also asks bound + new. Changes `p2_aliases` on existing files (Phases 3 and 5 go stale, `team_groups_outdated` until rebuilt); bump `VERDICT_VERSION`. Spec: `team_aliases_spec.rb` `.aliases`: 'Roma-Nuoto Master' / 'ROMA NUOTO MASTER' → one alias.
7. **Preflight on an alias name** — `Import::CommitPreflight#team_name_hits` (~137-155): `next if team['team_id'].present? || aliases.key?(team['key'])`. Spec: `commit_preflight_spec.rb` 'the exact-name check', a joined pair with names + a DB team named as the cut key → no `existing_team_name`.
8. **Focus groups** — `spec/support/focus_groups.rb`: drop `microplus` (also its comment and CLAUDE.md), add an explicit `fin` file map (`record_reader_spec.rb`, `record_reader/line_cells_spec.rb`), no source tag for `spec/system/`. Spec: three new rows in `spec/focus_groups_spec.rb`.
9. **Hook not proven** — `spec/focus_groups_spec.rb` last example: apply the configured hooks to a metadata hash (`RSpec.configuration.apply_derived_metadata_to`, rspec-core private API) for a `spec/services/data_fix/` path → `data_import: true`; an explicit `data_import: false` stays false.

## 0.20.42: Data-Fix minors and spec focus groups (task list written 2026-12-21 at 22b67b56)

Steve's go of 2026-12-21 ("I agree with your rulings, I've already pushed the commits, we can go on"). One `VERDICT_VERSION` bump (8 → 9) for Tasks 27 and 30 together. Line 4 of the notes (`store_apart!` on a bound card) is closed by a ruling, no code: the mirror keeps the two cards symmetric (`apart?` reads either card, `clear!` drops both), and a card unbound later still says "two swimmers".

### Review Focus (0.20.42)

1. The team groups after the bucketing are the ones of the pair loops: a join refused by the order of the joins (A–B and B–C automatic, A–C "two teams") must refuse the same one.
2. A swimmer key without a year next to a card with one: the card year decides.
3. Two new team keys equal once normalised but under CUT_LENGTH ("CN UISP" / "C.N. Uisp"): one team, no question.
4. A bound alias card: "Verify via swimmers" reads the swimmers of the canonical key; a new alias card shows no Verify button (as before).
5. The commit summary counts: the teams row and the swimmers row agree with the Phase 2 / Phase 3 verdict counts ('new').

### Task 27: two-year keys, same name and year on the cards (notes 1)

**Files:** `app/services/data_fix/shared_swimmer_ids.rb` (`twins?`), `app/services/data_fix/pipeline.rb` (VERDICT_VERSION 9); test `spec/services/data_fix/verdicts/phase3_spec.rb`, `spec/services/data_fix/shared_swimmer_ids_spec.rb`.

- [x] RED: Phase 3 verdict, keys `...|2004|team` and `...|2005|team`, both cards `year_of_birth` 2004 and the same complete name → `new_swimmer_twins` blocks; `twins?` with a key without a year and a card year equal to the other → a pair; cards with two different years (keys equal) → no pair.
- [x] GREEN: `twins?` compares the card years (`year_of_birth` when positive, else the key's).

### Task 28: `annotate_same_swimmers!` looks only at the entries with the same last name (notes 2)

**Files:** `app/services/data_fix/shared_swimmer_ids.rb` (`annotate_same_swimmers!`, `same_swimmer_of`, `better_new_twin`); test `spec/services/data_fix/shared_swimmer_ids_spec.rb`.

**Interfaces:** unchanged public API; the candidates of a new entry are the entries whose key has the same normalised last name (`identity[0]`), each with its list index (order: the bound one first in list order, then the longest name, ties to the earlier index); `alias_of` still looked up among all entries.

- [x] RED: 60 new swimmers with 60 distinct last names → `same_swimmer?` called at most 60 times (about 3,540 today).
- [x] GREEN; the existing examples of `shared_swimmer_ids_spec` and the Phase 3 verdict stay green.

### Task 29: `TeamAliases` pair loops by buckets (notes 3)

**Files:** `app/services/data_fix/team_aliases.rb` (`analyse`, `twin_pairs_of`); test `spec/services/data_fix/team_aliases_spec.rb`.

**Interfaces:** candidate pairs = bound keys with the same `team_id`, keys whose space-less norm starts with the same 8 characters (any non-nil `cut_of` needs the shorter norm of CUT_LENGTH 15+ characters: 8+ without spaces), and the `alias_of` pairs; joined and listed in the order of `combination(2)` (by list index), `question?` before `joinable?`.

- [x] RED: 60 new keys with distinct names → `cut_of` called at most 60 times; Review Focus 1 (three keys, join order) pinned.
- [x] GREEN; `team_aliases_spec`, Phase 2 verdict and `team_twins_spec` stay green.

### Task 30: two new keys equal once normalised (notes 6)

**Files:** `app/services/data_fix/team_aliases.rb` (`cut_of`, `automatic?`); test `spec/services/data_fix/team_aliases_spec.rb`.

- [x] RED: `.aliases` of 'Roma-Nuoto Master' / 'ROMA NUOTO MASTER' (both new) → one alias; 'CN UISP' / 'C.N. Uisp' (under CUT_LENGTH) → one alias; a bound key and a new key equal once normalised → a twin pair (question), no alias.
- [x] GREEN: `cut_of` returns `:same` when the space-less norms are equal; `automatic?` takes `:same` for two new keys (no length limit).

### Task 31: alias keys in the commit summary, Verify on an alias card (notes 5)

**Files:** `app/services/data_fix/commit_summary.rb` (`rows`), `app/views/data_fix/_team_scores_card.html.haml`, `app/views/data_fix/_team_form_card.html.haml`; tests `spec/services/data_fix/commit_summary_spec.rb`, `spec/requests/data_fix/teams_controller_team_scores_spec.rb`, `spec/requests/data_fix/team_twins_spec.rb`.

- [x] RED: commit summary teams row with a bound key, a new key and its cut (new) → existing 1, new 1; swimmers row with a new swimmer and its cut name → new 1; team scores card: a score row on an alias key shows the canonical's team, no "missing team" badge; a bound alias card's Verify URL carries the canonical key.
- [x] GREEN: the teams row drops the unbound alias keys (as `verdicts/phase2.rb`), the swimmers row the new entries with `same_swimmer_as` (`annotate_same_swimmers!` on copies, `team_ids_for` the Phase 2 teams); the two partials follow `same_team_as`.

### Task 32: the exact-name preflight skips alias keys (notes 7)

**Files:** `app/strategies/import/commit_preflight.rb` (`team_name_hits`); test `spec/strategies/import/commit_preflight_spec.rb`.

- [x] RED: 'the exact-name check': a joined pair (whole + cut, both new) and a DB team named as the cut key → no `existing_team_name`.
- [x] GREEN: `next if team['team_id'].present? || aliases.key?(team['key'])`.

### Task 33: focus groups (notes 8, 9)

**Files:** `spec/support/focus_groups.rb`, `spec/focus_groups_spec.rb`, `CLAUDE.md` (source list).

- [x] RED: `record_reader_spec.rb` and `record_reader/line_cells_spec.rb` → `pdf_parsing fin`; `spec/system/fin_watch_alert_spec.rb` → no source tag; `:microplus` gone from SOURCES; the configured hooks applied to a `spec/services/data_fix/` path give `data_import: true`, and an explicit `data_import: false` stays false.
- [x] GREEN.

### Task 34: docs and release

- [x] CHANGELOG 0.20.42, `lib/version.rb` PATCH '42', the Data-Fix and Spec focus groups lines removed from deferred-minors (the `store_apart!` line closed by its ruling), docs (`docs/data_fix/PHASES.md` if it names the rules changed).
- [x] Focus groups `--tag data_import --tag guards`, rubocop on the changed files; commit; final review (opus); one fix pass; commit.

---

## Round 2: the minors left by 0.20.37-0.20.43 (operator's decision of 2026-12-21: "We can tackle any code-related deferred minor first")

Every line still in `docs/plans/deferred-minors.md` is code (none is a stored-data fix). Same rules as round 1 (Global Constraints above), one version per area, most data-sensitive first:

| Version | Area | Sections of deferred-minors.md |
|---|---|---|
| 0.20.44 | Data-Fix and FINA/LEN ranks | Data-Fix (left by 0.20.42), Ranks of the FINA and LEN seasons (left by 0.20.43) |
| 0.20.45 | PDF reader and PDF rake tasks | PDF rake tasks, PDF reader (0.20.41 regression run, 0.20.38 final review) |
| 0.20.46 | crawls and external watchers | FICR and Go&Swim crawls (0.20.39 final review), External watchers (0.20.40 final review) |

### Review Focus (0.20.44)

1. A yearless relay key whose card has no year still takes the id of the whole key (0.20.12 / 0.20.35 behaviour).
2. Two keys printed with two years whose cards give the same year still ask the 0.20.42 question; nothing folds them silently.
3. A bound swimmer (DB row) keeps its own year in the commit's fold, whatever the key says.
4. A source ranking each team once commits the same team scores as before.
5. A FIN source never shows the FINA/LEN alert; a FINA source with current ranks shows the count.

### Task 35: card years in the same-swimmer rule

`SharedSwimmerIds.same_swimmer?(key_a, key_b, team_ids:, cut:, years: [card_a, card_b])`: the years can only keep two keys apart (`years_differ?`: the key's printed year, else its card year, both known and different; final review: a card year never overrides a printed one). Used by `same_swimmer_of` and the `same_swimmer_cut` check (`card_years`), by `bound_cut_pairs` (`card_identity`) and by `Committers::Swimmer#same_swimmer_key` (`@year_by_key`, the committed year). Tests: `shared_swimmer_ids_spec` 'the years of the cards', the cut describe, `swimmer_same_as_spec` 'with a yearless relay key'. `VERDICT_VERSION` 11.

### Task 36: one team score per team

`Committers::Main#commit_team_scores` keeps the first score of each team id; a later one goes through `skip_team_score!` ("same team as '<key>' (rank <n>)"). Test: `main_spec` 'commits the first score of a team only'.

### Task 37: the FINA/LEN alert

`RankNotes#printed_kept?`; the alert gets `kept_count: nil` for a block that is not, and is not rendered on a result-free source; `international_count` (zero / one / other), `international_rebuild`; the two nits. Tests: the alert view spec, the international request spec, `program_ranks_spec`.

### Task 38: docs and release

PHASES.md (card years, team scores), CHANGELOG, version 0.20.44, the fixed lines out of `deferred-minors.md`.

### Review Focus (0.20.45)

1. A PDF that stays where it is gives the same failure message, path cleaned, before and after; a message about a program's path is never cut.
2. A DBMEETING 100 m or longer row keeps its laps; a 50 m row with no "Punti" value reads as before.
3. A FIN row with "NP" or "SQ" in its second POS column is no longer read as that status; a FICR one still is.
4. A FICR PDF without programme pages reads exactly as with version 6 (`pdf_results:regress`: only the profile version changes).
5. A page holding both a result table and the word "Programma Manifestazione" in another line: none in the corpus (the pattern is the whole line).

### Task 39: PDF rake tasks

`Extraction::MESSAGE_LIMIT` (2,000), `Regress::Summary.call(result, data_root:)` (`clean_message`: data-root folder, then `PDF_FOLDER_RE` without spaces in the file name, then 300 characters), `CrawlComparison#counted`, the `same_name?` comment. Tests: `extraction_spec` (a long message equal in both folders), `regress/summary_spec`, `crawl_comparison_spec`.

### Task 40: PDF reader minors

`Assembler#heat_rank_status` only with `heat_rank` in `status_in` (`ficr.yml` gains it, output unchanged); `missing_member_years` one warning per relay; `LineCells` and `EventBook#keep_one` comments. Tests: `assembler_spec`, `validation_spec`.

### Task 41: the DBMEETING points column

`dbmeeting.yml` version 3: `Punti: {field: ignore}`. Fixture `dbmeeting_punti_50m.tsv` (Master Christmas 2025, page 33, four 50 m backstroke rows, FFaker names). Test: `record_reader_dbmeeting_spec` 'a 50 m page printing the Punti column'.

### Task 42: pages holding no results

Profile key `skip_pages` (schema, `Profile#skip_pages`, `ProfileAssist::SchemaGuide`, `RecordReader#skipped_line` / `#skip_page`), `ficr.yml` version 7 with `'^Programma Manifestazione$'`. Fixture `ficr_programme_p90.tsv` (Baldesio 2026, page 90, FFaker names, random codes). Tests: `profile_spec`, `record_reader_ficr_programme_spec`.

### Task 43: docs and release

`result_extraction.md` (`skip_pages`), CHANGELOG, version 0.20.45, the fixed lines out of `deferred-minors.md`; `pdf_results:regress` on every season before the commit.

### Review Focus (0.20.46)

1. An operator crawl whose crawler cannot start fails as before and releases nothing; an automatic Microplus or calendar crawl releases nothing.
2. An automatic provider crawl refused as invalid, or failing after the crawler API call, keeps its attempt used.
3. `CrawlLink#link!` still answers "being built" for a lease, a pending prepare or a commit in progress.
4. A crawl LT4 whose `meetingURL` is printed after a long `_meta`, or cut at the head's end, is still matched by the crawler's scan.
5. The crawl facts cached before 0.20.46 (key without a version) are simply not found again: no error.

### Task 44: the attempt of an automatic provider crawl

`SourceCrawlJob#wait_for_crawler!` (`ensure_crawler!` + `wait_until_idle!`; on `Failure`, `release_external_listings` when automatic, then re-raise). Tests: `source_crawl_job_spec` 'an automatic FICR crawl that fails' (3), and the DB-restore release through `perform_now` with `lock_with_run`.

### Task 45: two Sources / Data-Fix minors

`Sources::CrawlLink#busy_refusal` and `sources.crawl_link.refused.ops_unavailable` (en/it); `DataFix::SourceChoiceComponent::CRAWL_FACTS_VERSION` in the `crawl_facts` cache key. Tests: `crawl_link_spec`, `source_choice_component_spec`.

### Task 46: the season board doc

`docs/season_board.md`: a PDF LT4 of unknown error count is not chosen and offers no switch; "Extract again" writes the count.

### Task 47: the crawler's scan of the season folder

`crawler/server/utility.js` `headOf` + `HEAD_URL_RE` in `linkOfSameMeeting`. Tests: `crawler/test/fin-event-link.test.js` 'the scan of the season folder' (3).

### Task 48: release

CHANGELOG, version 0.20.46, the fixed lines out of `deferred-minors.md`; groups `--tag crawls --tag external_watch`, `npm test`.

## Round 3: the minors left by 0.20.44-0.20.48 (operator's "keep going" of 2026-12-21, after 0.20.48)

Same rules as rounds 1 and 2 (Global Constraints above). The "0)" ranks of the Toscana regionals 2020 (left by F10) wait on the operator's ruling on what "0)" means; every other line is code.

| Version | Area | Sections of deferred-minors.md |
|---|---|---|
| 0.20.49 | Season board and Data-Fix | Season board by year pair (0.20.48 final review), Data-Fix (0.20.44 final review) |
| 0.20.50 | PDF reader | Left by F10 (0.20.47) but the "0)" ranks, Left by the 0.20.45 final review |

### Review Focus (0.20.49)

1. A FIN source of the board season keeps Open, its board-row badge and the Sources refusal of Prepare; only another season's FIN source gets Prepare.
2. A Prepare from the board leaves the Sources season as it was; a Prepare from the Sources page still remembers its season.
3. A row of another season with one waiting file reads as in 0.20.48; only a second file joined to the same row becomes its own row.
4. A commit summary of a source whose teams are each printed once counts its team scores as before.
5. A team score whose team is missing (no Phase 2 entry) is still listed and counted as before.

### Task 49: a pair without the board is not "past"

`season_board.pairs.subtitle_other` (replaces `subtitle_past`, en/it); `season_board.pairs.current` it: "attuale" (no more the *pending* label). Tests: `year_pairs_spec` 'subtitles a later pair without calling it past', a locale check.

### Task 50: Prepare from the board, seen from Sources

`Sources::SeasonSelection.call(param, store: true)`; `Sources::BaseController#set_season` stores nothing when `return_to=season_board`; `#board_return_path` (the board on the pair of the season, `year:`) used by `ResultsController#redirect_with` and `#refused_path`. Tests: `results_spec` 'a Prepare from the board leaves the Sources season as it was', 'a refused path from the board goes back to the board'.

### Task 51: another season's FIN source in Sources and the Outbox

`SeasonBoard::ActionPaths.fin_row_path(fin_event_id, season_id:)` (the board row for the board season or no season, else the board on the pair of that season); `Sources::Index::Results` gives a FIN source of another season **Prepare** and that badge; `Outbox::ScriptRowComponent` uses `fin_row_path` with the script's `season_id`. Tests: `action_paths_spec`, the Sources results index spec, `script_row_component_spec`.

### Task 52: SeasonRows joins

A second waiting entry joined to a row becomes its own source row; FIN ids join through `DbIndex#calendars_by_fin_id` (linked calendar first); the Phase 1 lookup falls back to `source.phase_paths[1]`. Tests: `season_rows_spec` (3).

### Task 53: one team score per team in the summary

`DataFix::TeamScores` (rows with `same_as`, `kept_count`, the commit's rule: Phase 2 team id, else the canonical key of `same_team_as`); the Step 2 card and the commit summary count the kept scores and mark the others. Tests: `team_scores_spec`, `commit_summary_spec`, the card view spec.

### Task 54: the bound key's DB year in the same-swimmer fold

Spec only: `swimmer_same_as_spec` 'keeps the DB year of a bound key whose card year is blank' (mutation-checked).

### Task 55: docs and release

CHANGELOG, version 0.20.49, the fixed lines out of `deferred-minors.md`.

### Review Focus (0.20.50)

1. Every DBMEETING relay of the corpus still reads its four members and leg times (`pdf_results:regress`: the 336 relays of 0.20.47 unchanged).
2. A DBMEETING individual row ending on an unclosed "(" no longer swallows the next row; a wrapped leg time ("(00" / "26 10)") still joins its relay.
3. A wrapped leg time across a page break joins the open relay, not a bogus record.
4. A zero-member relay of a non-separator profile (FIN, FICR, Niagara, Go&Swim) stays a warning.
5. A FICR PDF with programme pages reads its records exactly as in 0.20.45 but for the warning text.

### Task 56: the bracket wrap needs a closing bracket first

`PageWalker#bracket_wrap?` also requires the current line's first bracket to be ")". Test: `record_reader_dbmeeting_spec` (an individual row ending on "(657,31" followed by a new row; the plan named the relays spec, 0.20.52).

### Task 57: a leg time wrapped across a page break

`PageWalker#bracket_wrap?` reads the open record's last line when the line above is the page header (or none). Test: the relays spec, a member line ending on "(00" last on a page.

### Task 58: zero members in separator mode is an error

`Validation` gives `ResultChecks` the profile's separator mode (`ProfileRegistry.find(document.profile_id)`); a relay reading no member there is a `relay_swimmers` error. Tests: `validation_spec`.

### Task 59: a skipped page closes the open record

`RecordReader#skip_page` closes the open record (`PageWalker.close`) and its warning reads "page skipped: <line>". Tests: `record_reader_ficr_programme_spec`.

### Task 60: the DBMEETING "Punti" after "P.Tab"

Fixture from one page of a PDF printing "Punti" after "P.Tab" (`rake pdf_results:fixture`, FFaker names). Test: `record_reader_dbmeeting_spec`.

### Task 61: regress and crawl comparison nits

`Regress::Diff` passes the data root to `Summary.clean_message`; `CrawlComparison::REPORT_VERSION` 3. Tests: `regress/diff_spec`, `crawl_comparison_summary_spec`.

### Task 62: docs and release

`result_extraction.md`, CHANGELOG, version 0.20.50, the fixed lines out of `deferred-minors.md`; `pdf_results:regress` on every season before the commit.

## Round 4: the minors left by the reviews of 0.20.50 and 0.20.51 (operator's decision of 2026-12-21: "close the remaining open minors first")

Same rules as the earlier rounds (Global Constraints above). One delivery, 0.20.52, PDF reader: the sections "Left by the 0.20.50 final review" and "Left by the 0.20.51 final review" of `deferred-minors.md`.

### Review Focus (0.20.52)

1. Every DBMEETING relay of the corpus still reads its members and leg times (`pdf_results:regress` on every season with a baseline: no PDF changed).
2. The rest of a leg time ("26 10)", "27 34) - NAME ...") still joins its relay on the same page and across a page break: only a line printing a timing is refused.
3. A relay row printed after a member line left open ("... (00") opens a record of its own, on the same page as on the next one.
4. A profile trial and the extraction give the same `relay_swimmers` severity for the same profile.
5. A ranked row with an extra word in its rank cell is never flagged out of race; an "fc" or "0)" cell with one is.

### Task 63: a line printing a timing is never the rest of a leg time

`PageWalker#leg_tail?` is false for a line holding a timing word (`Tokens.timing`): a relay row "2) <code> TEAM ... 02.05.29" after a member line ending on an unclosed "(" opens its record, on the same page and on the next one. Test: `record_reader_dbmeeting_relays_spec` (page 23 cut: the tail line dropped, a relay row first on the next page under the title, the category heading and the header).

### Task 64: a profile trial validates with its candidate profile

`Validation.call(document, profile: nil, ...)`: the separator mode comes from `profile` when given, else from the registry profile of `document.profile_id`; `ProfileTrial` passes its candidate. Tests: `validation_spec`, the trial spec.

### Task 65: two specs pin the outcome

The page-break spec prints the category heading again on the next page; the FICR skipped-page spec reads a continuation line after the programme page and expects it unread by the record of the page before (mutation check: no close in `skip_page`).

### Task 66: an out-of-race rank cell with a stray word

`Assembler#rank_marker` also tests the first word of the rank cell ("fc", "0)"). Test: `record_reader_dbmeeting_relays_spec` (a word added after "0)" in the rank cell), a ranked row with an extra word stays unflagged.

### Task 67: the Toscana 2020 p. 66 examples and `Tokens.zero_rank?`

The p. 66 example renamed; an in-memory variant with the "0)" made unreadable keeps the 0.20.47 case (a wrapped tail under a relay row that opened no record); `tokens_spec` pins `zero_rank?` ("0)", " 0) " true; "0", "00)", "10)", "0°" false). Mutation checks.

### Task 68: comments, docs and release

The `PageWalker` class comment (leg-tail resume, bracket wrap), `profile/schema.rb`, the `Assembler` class header, `result_extraction.md` ("Status, notes, out of race"), the "Fixed so far" line of `deferred-minors.md` (rounds 3 and 4), Task 56's test file in this plan; CHANGELOG, version 0.20.52, the fixed lines out of `deferred-minors.md`; `pdf_results:regress` on every season with a baseline before the commit.

# Deferred minors (reviews of 0.20.21-0.20.36)

The Minor findings of the final reviews of the PDF reader track, the crawl fallback and the external watchers, left unfixed by the review rule (Critical and Important fixed, Minor deferred). Moved here from the plans' working ledgers (git-ignored) on 2026-12-20 so they survive. Pick any for a sweep; none loses data today.

## PDF reader and its rake tasks

### `pdf_results:regress` (T1, 0.20.21)

- Diff#cancel_equal is quadratic (after_rows.count per row): ~10 s on the 7397-row Lombardia PDF per compare.
- a failed summary's message carries the absolute PDF path, so archiving a damaged PDF between save and compare shows it as changed.
- Extraction accepts season_id: without output_dir: (no caller does today; a future one could write an LT4 of an archived PDF into results.new).
- a new PDF that failed or matched no profile prints only "x.pdf (new): 0 rows", without its status.
- limit=-1 crashes the report after the whole run (negative array size).
- the baseline is parsed only after the season's PDFs are read: a corrupt baseline crashes after minutes.
- save=1 on a season with no PDFs (missing data root) writes an empty baseline over a good one.
- the task desc says 15-20 minutes; measured about 9.

### Small FIN/FICR oddities (F4, 0.20.22)

- no fixture pins a riepilogo with BATT/CRS columns not ending a section at a lane-only row (Sicilia 2025 p. 75).
- ficr heat headings "Serie 02 Femmine" (Baldesio 2026, 166 lines) not read — backlog F4 note.

### Second FICR layout, Gonzaga (F6 + F3, 0.20.23)

- a glued letters-only tail still wins as the whole name (a Flegreo 2024 relay whose team cell ends with a swimmer's surname and name).
- two names equal apart from case may take the other copy's casing (sort_by order of equal sizes).
- repeat_of with cut-name keys could drop the second of two distinct swimmers of one listing with the same year and time when one name starts the other; no direct unit specs for Tokens.same_or_cut_name? / SwimKey.
- a status read in a heat-position cell is dropped without a trace (could serve as a status fallback).

### Niagara 1500 m (F1, 0.20.24)

- a lap line holding a status ("SQU" under FINALE, Verona 3° p29) is read under the header bands (it has letters); LapSolver restores the laps, output correct today — skip status tokens of the timing band in RecordBuilder#lap_row_bands, with a spec.
- the 800 m lap row keeps a Pos band the layout widens to the 400m label (31.2-175.6, verona26_p22); the 400 m word still goes to 400m (overlap 20.0 vs 11.1) — drop non-closing typed columns from lap rows, or don't extend bands there.
- Laps#next_level counts lap lines, not line positions: a team line without deltas followed by lap rows would read every later line one level off (none in the corpus, same as 0.20.23 on the 800 m).
- spec gaps: the extended gap ending on a status line (ASS / RIT), "SQU" on a lap line, no extension once the record has a time.

### Swims read twice, rest (F2, 0.20.25)

- duplicate out_of_race flags on merged copies both printing "FC" (two swimmers of the Friuli 2025 PDF): dedupe by [code, message] in EventBook#merge.
- no LineCells / FieldSheet unit spec; the reader-level specs on reprinted fixtures cover the stacked case now.

### `pdf_results:compare_crawl` (T2, 0.20.26)

- no check that the crawl file holds results: a manifest LT4 or the LT2 .json gives an all-zero report and blank gender notes (Indoor manifest next to the FICR crawl).
- gender notes print an empty PDF gender as nothing ("50SL: PDF  / crawl F, M", every event of a FIN/FICR riepilogo PDF without genders) and count events without results.
- a PDF lap the crawl lacks is never counted (Scoring walks the truth laps), so laps "Crawl empty" is always 0; "Compared" counts laps, not pairs (now documented).
- names the FICR PDF cuts short count as name differences, lower-cased (Saronno 49, Verolanuova 76, Sporting 17; Lalla Cecchi 8): compare by prefix as DbComparison::Names does.
- out= into a missing folder and limit=-1 end in a backtrace (same as compare_db).
- no CrawlComparison example for relays or the lap difference text.

### `goandswim` profile (0.20.29)

- the Emilia-Romagna regionals print a three-line meeting title; its third line ("ROMAGNA 2026") is an unknown line on every page (warnings only, no row lost) — an ignore rule per meeting title is not generic.
- relay years are paired with the swimmers in print order (a missing year would shift the rest).
- a relay printed without "~" rows would glue its swimmer text into relay_name (not seen in the 17 PDFs).
- a bracketed first-leg time read as an extra lap delta (`lap_unplaced` noise on relays; Coopernuoto 5).
- De Akker 50 RA: a stray "53"36" becomes a 25 m lap.

## FICR and Go&Swim crawls, crawl fallback

### Category rule for provider crawls (D1, 0.20.27)

- the normalisation log line does not count the skipped categories (a FICR swimmer without a year of birth keeps FICR's band silently, the file is marked).
- Final (D1): minor (no change needed after fix 1): PHASES.md/CHANGELOG "rebuilt only when a category changed" — accurate now, wording extended with the fix.
- Final (D1): minor (deferred to the D2 docs pass): design line 28 still says SICA was printed twice in the PDF (the spike says not).
- a FICR crawl with no swimmers makes CategoryRecomputer raise InvalidSource on every request (rescued, logged, never marked).
- provider_of uses the full valid_url? (a FICR meetingURL with raw spaces would not be recognised); a host-only check would be sturdier. All files on disk are percent-encoded.

### FICR crawler parity, `compare_crawl imported=1` (D2, 0.20.28)

- competitorKey without Conc keys by name+year only (homonyms in two teams share a label; results don't merge, the swimmer key has the team).
- the history fallback by swimmer can put laps on the wrong swim for a swimmer with two entries in one event and no NumConc; NumConc compared with === (ints in every recorded payload).
- the individual addResult key conc|Conc|heat lacks the swimmer (Conc looks meeting-wide; two same-code FICR events merged into one LT4 event could collide); the no-Conc key lacks the heat (pre-existing).
- Imported without dates skips the recompute but the rake still prints "categories by its rule"; a blank category that survives is ranked as its own group (Phase 5 would compute it from the year of birth).
- Imported raises CategoryRecomputer::InvalidSource on a crawl with no swimmers (relays only): the rake dies with a backtrace.
- mocha gaps (rows without Conc, a history matching no result, the staffetta redirect) and spec/tasks/pdf_results_compare_crawl_rake_spec.rb not extended for imported=1.
- CHANGELOG "times equal but for two wrong times" leaves out the Solidarietà DSQ printed without a time (in ficr_parity.md).

### Go&Swim crawler (0.20.29)

- Go&Swim crawler: a status N row with a time is kept as ranked; no individual "Fuori Gara" test.

### Crawl link and `auto_crawl_fallback` (D4, 0.20.30)

- an archived (results.done, not committed) linked crawl counts for RowRules :results_archived and stops the automatic PDF extraction
- link! checks only the lease (not a pending commit/prepare run; Cleanup::Safety#busy_base_refusal would); an unexpected error (half-written JSON) gives a 500
- link! accepts any provider-headed JSON of the season folder, phase files included (crafted POST only)
- a linked crawl in review blocks the clean-up of the FIN entry's result-free LT2 (in_review/edited)
- crawler: a re-crawl under another file name loses the link; a request with an id drops fin_event_link; writeOutput untested
- %w[ficr goandswim] repeated in 4 places; crawl_link_spec's FIN case excluded by file name, not provider

### Source rule, PDF vs crawl choice (D5, 0.20.31)

- M1 the Step 1 card has no Switch to the PDF button (its review link builds the PDF's Phase 1 next to the crawl review).
- M2 an ok reading is trusted without checking its LT4 still exists (row stalls with no flag).
- M4 the board fingerprint misses choice changes without an event (queued/started extraction, profile bump): display stale up to 10 min.
- M5 the Step 1 card re-parses the crawl JSON on every stepper render (memoize via SourceResolver).
- M6 Sources Results tab and Health meetings still use the 0.20.30 pick (bare DiskIndex without the choice).
- M7 the card/Phase 1 meta can claim the crawl when the row also has a FIN results crawl (lookup does not see it).

## External watchers

### Listings and matcher (E1, 0.20.32)

- names.rb Roman numerals followed by ^ º ª ("II^ Trofeo Abruzzo") are not read (missed edition: safe direction).
- SEASONAL misses inflected forms (invernali, estivi, primaverili, natalizia, ...), so they count as distinctive words.
- an empty site answer (Go&Swim [] or a season-key format change) is ok? with 0 listings and reused for 10 minutes.
- a board with no FIN rows re-scores every undecided listing to unmatched (flags flicker).
- FICR Place dates that disagree with Data are used silently (such a listing ends unmatched).
- a save error in the second site reports sites: [] although the first site was stored; rescue per site.
- the default worker has 1 thread; 30 s open + 30 s read timeouts can hold it ~3 minutes; use 10-15 s.

### Automatic crawl and PDF vs crawl card (E2 + E3, 0.20.33-0.20.34)

- inbox limit before the open-rows filter can starve questions (external_matches.rb ~29).
- planner trace fails open on an ops read error; trace written at queue time, a refused/skipped job uses up the one attempt.
- misleading "already queued" flash when the crawl request is invalid (external_listings_controller ~41).
- comparison card field names and report in English in the Italian UI; no code version in the cache key; a failing comparison is not cached; crawl file parsed twice on a cold cache.
- auto_external_crawl help does not say crawls follow a check (with auto_external_watch off, only the operator's Check).

## Data-Fix

### Cut-name new swimmers (0.20.35)

- keys printed with two years, given the same name and year on their cards, do not block Phase 3 (the commit rolls back on `name_and_year`, a safe failure).
- `better_new_twin` scans every entry for each new swimmer: Step 3 about 25% slower on a 2,000-swimmer meeting (memoize the identity per key, or group by last name and year first).

### Team keys printed two ways (F5, 0.20.36)

- Step 2 speed on hundreds of new team keys: the pair loops of `DataFix::TeamAliases` stay quadratic (norms computed once per read).
- `TwinAnswers.store_apart!` writes `not_twin_of` on a bound swimmer card too (harmless, symmetric).
- the commit summary's teams row and the team scores card count an alias key as new; "Verify via swimmers" is empty on an alias card.
- two new keys equal once normalised (case or punctuation only) are neither joined nor asked (two teams).
- the exact-name commit preflight check still looks up an alias key's name (a false "would duplicate team" if a DB team has the cut name).


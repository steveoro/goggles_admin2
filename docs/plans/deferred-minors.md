# Deferred minors (reviews of 0.20.21-0.20.36)

The Minor findings of the final reviews of the PDF reader track, the crawl fallback and the external watchers, left unfixed by the review rule (Critical and Important fixed, Minor deferred). Moved here from the plans' working ledgers (git-ignored) on 2026-12-20 so they survive. Pick any for a sweep; none loses data today.

The sweep (`docs/plans/deferred-minors-sweep-plan.md`) removes each line it fixes; a line it keeps carries the ruling that keeps it. Fixed so far: `pdf_results:regress` (T1) and `pdf_results:compare_crawl` (T2) in 0.20.37, the PDF reader in 0.20.38.

## PDF rake tasks

### Review of 0.20.37 (the sweep's first delivery)

- `Extraction#failed` cuts a message at 300 characters before `Regress::Summary` cleans its PDF path: a failure message over 300 characters of a PDF moved between `pdfs/` and `pdfs.done/` is cut at another point and shows as changed (the one real case, Christmas Swim 2024, has 264).
- `Summary::PDF_FOLDER_RE` also cuts an absolute path that is not the PDF when ".pdf" follows with no slash between ("/usr/bin/pdftotext failed on x.pdf"), and misses folders with spaces and relative paths; both sides are cleaned alike, so it never makes a false change.
- the empty-field note of `compare_crawl` says "(the PDF has one in 1086)" for laps, where 1086 counts laps, not pairs.
- the `CrawlComparison#same_name?` comment names only cut names; `Names.match_one` also takes names equal apart from spaces ("DE LUCA" / "DELUCA").

## PDF reader

Fixed in 0.20.38 (F4, F6 + F3, F1, F2, `goandswim`). Kept by a ruling, with a spec where one could be written:

- a status on a Niagara lap line ("SQU" under FINALE) is still read under the header bands: no wrong reading could be reproduced (the real page and the status injected on the 1500 m and 800 m fixtures read the status and every lap), so the reading is pinned and `RecordBuilder#lap_row_bands` stays as it is.
- the 800 m lap row's Pos band widened to the 400m label and `Laps#next_level` counting lap lines: no corpus case, nothing a spec could show wrong.
- GoAndSwim relay years stay paired with the swimmers in print order (the years column does not sit on the swimmers' lines); a relay with some members' years printed and others none now gets a `year` warning.
- a GoAndSwim relay printed without "~" rows (not in the PDFs on disk) and the third title line of the Emilia-Romagna regionals (warnings only): no generic rule from the layout.

Left by the 0.20.38 final review:

- `Assembler#heat_rank_status` reads a status in the heat-position cell whatever the profile's `status_in` (fin's second POS column too), and an "NP" there overrides the `NC` of a "Non Classificati" section; no row of the corpus does either.
- the relay `year` warning names the last member even when an earlier member's year is the one missing (years paired in print order).
- `LineCells#drop_laps` sits between `#fields` and `#all_fields`: the comment above it belongs to `#all_fields`.
- `EventBook#keep_one` drops the flags of the repeated copy (before 0.20.38 too).
- 12° Trofeo Canottieri Baldesio 2026: the 100 m "Master Misti" events read 198 rows with no heat and no gender (pages 90-92 among others; the same before 0.20.38).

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


## Spec focus groups

Left by the 0.20.38 final review (`spec/support/focus_groups.rb`):

- `:microplus` tags no spec; `:fin` misses `record_reader_spec.rb` and `record_reader/line_cells_spec.rb` (FIN fixtures, no "fin" in the file names) and takes the system spec `fin_watch_alert_spec.rb` (needs Chrome; `SKIP_SYSTEM=1` skips it).
- the last example of `spec/focus_groups_spec.rb` passes even without the `define_derived_metadata` hook installed.

# Deferred minors (reviews of 0.20.21-0.20.36)

The Minor findings of the final reviews of the PDF reader track, the crawl fallback and the external watchers, left unfixed by the review rule (Critical and Important fixed, Minor deferred). Moved here from the plans' working ledgers (git-ignored) on 2026-12-20 so they survive. Pick any for a sweep; none loses data today.

The sweep (`docs/plans/deferred-minors-sweep-plan.md`) removes each line it fixes; a line it keeps carries the ruling that keeps it. Fixed so far: `pdf_results:regress` (T1) and `pdf_results:compare_crawl` (T2) in 0.20.37, the PDF reader in 0.20.38, the crawls and the crawl fallback in 0.20.39, the external watchers in 0.20.40, the Data-Fix lines and the spec focus groups in 0.20.42.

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

### Found by the 0.20.41 regression run

- `dbmeeting` reads the value printed between the time and the score of a 50 m row (the rank points "10,00", "8,00", ... of the Master Christmas 2025; the "0,00" of out-of-race rows in the Toscana regionals) into the lap band, as a 25 m lap. Since 0.20.41 `RecordReader::FiftySplits` drops them (all 7 such PDFs show the 50 m split evidence), but a DBMEETING PDF without 100 m swims would still read them: give the profile the points column, with a DBMEETING fixture (a 50 m row printing "10,00": dropped with the 50 m split evidence, kept without), which 0.20.41 does not have (final review). None reached the DB (the committed meetings have no 25 m lap on a 50 m swim).

Left by the 0.20.38 final review:

- `Assembler#heat_rank_status` reads a status in the heat-position cell whatever the profile's `status_in` (fin's second POS column too), and an "NP" there overrides the `NC` of a "Non Classificati" section; no row of the corpus does either.
- the relay `year` warning names the last member even when an earlier member's year is the one missing (years paired in print order).
- `LineCells#drop_laps` sits between `#fields` and `#all_fields`: the comment above it belongs to `#all_fields`.
- `EventBook#keep_one` drops the flags of the repeated copy (before 0.20.38 too).
- 12° Trofeo Canottieri Baldesio 2026: the 100 m "Master Misti" events read 198 rows with no heat and no gender (pages 90-92 among others; the same before 0.20.38).

## FICR and Go&Swim crawls, crawl fallback

### Crawl link and `auto_crawl_fallback` (D4, 0.20.30)

Fixed in 0.20.39, but one line kept by a ruling:

- a linked crawl in review blocks the clean-up of the FIN entry's result-free LT2 (`Cleanup::Safety#entry_refusal` checks every base of the entry): kept, the conservative side (the LT2 moves once the crawl's review ends or it is committed; no data at risk, one redundant file left in `results.new` meanwhile).

### Left by the 0.20.39 final review

- `Sources::CrawlLink#link!` answers "the source is being built" also when the ops DB cannot be read (`busy_base_refusal` reason `:ops_unavailable`): give that reason its own text.
- `crawler/server/utility.js` `withFinEventLink` reads every `*-lt4.json` of the season folder in full (`linkOfSameMeeting`) even when the crawl request carries a FIN id: read only the head, or skip the scan when an id is given (negligible today: 54 sources, 13 MB at most).
- (pre-existing) `docs/season_board.md` says a row whose PDF LT4 has an unknown error count "waits for Switch to the PDF on the row", but the row never offers it (`:pdf_turned_good` needs a known error count, as `ResultsHandover` does): let the forced handover take an unknown count, or correct the doc.

## External watchers

Fixed in 0.20.40, but three lines kept by a ruling:

- the comparison card's full text report (the `<details>` under the card) stays in English: it is the `pdf_results:compare_crawl` report, shared with the terminal; its summary line, field names included, follows the page language.
- the crawl file is parsed twice on a cold cache (the card's facts and the comparison, each cached per file version): once per file change, not per page.
- the "Needs you" source reads every doubtful listing of the season (a few dozen at most) before keeping the first 10 open questions.

### Left by the 0.20.40 final review

- An automatic FICR / Go&Swim crawl that fails before reaching the provider (the local crawler does not start, or reports a stuck "running") uses up the listing's one attempt: release it on a `SourceCrawlJob::Failure` raised before `start_crawl!` (never after the crawler API call: the crawler may have started).
- `spec/jobs/source_crawl_job_spec.rb` checks the DB-restore release by calling the private `skipped_by_db_restore`: run the job with `perform_now` and `DbRestore::Lock` held, to cover the `around_perform` wiring and the deserialized arguments.
- (0.20.39 code) the cache key of `SourceChoiceComponent#crawl_facts` has no code version: a card can be served from cache after a code change until the crawl file changes.

## Data-Fix

Fixed in 0.20.42, but one line kept by a ruling:

- `TwinAnswers.store_apart!` writes `not_twin_of` on a bound swimmer card too: kept, the two cards stay symmetric (`apart?` reads either card, `clear!` drops both) and a card unbound later still says "two swimmers".

### Left by the 0.20.42 final review (older behaviour, outside its lines)

- `SharedSwimmerIds#same_swimmer?` (the "same swimmer" marks and the commit's fold) and `bound_cut_pairs` read the years of the keys, while the Step 3 questions read the years of the cards (0.20.42): a yearless relay key whose card the operator gave another year is folded onto the swimmer of the key's name without a question.
- A source ranking both an alias team key and its canonical key gives two team score rows for one team: the commit updates one `MeetingTeamScore` twice, the second printed rank wins.

## Ranks of the FINA and LEN seasons

### Left by the 0.20.43 final review

- The Step 5 alert of a FINA/LEN source says "0 programs" while the source still holds a `_meta.ranks` block written before 0.20.43 (its cards still say "Ranks recomputed" until Step 5 is rebuilt, which the `ranks_stale` verdict line and the commit preflight already ask for), and on a result-free (manifest) FINA/LEN source, which has no ranks at all: show the alert only when the block is current and the source has results.
- The alert count is not pluralised ("1 programs here" / "1 programmi qui"): `one` / `other` keys.
- Spec and text nits: `rank_assigner_spec` (`populator_for`) leaves a `Dir.mktmpdir` behind on every run; the `results.ranks` howto in `health.it.yml` says both "Ricalcola le posizioni" and "Ricalcola posizioni" (the button is "Ricalcola posizioni").

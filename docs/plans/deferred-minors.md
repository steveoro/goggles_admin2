# Deferred minors (reviews of 0.20.21-0.20.36)

The Minor findings of the final reviews of the PDF reader track, the crawl fallback and the external watchers, left unfixed by the review rule (Critical and Important fixed, Minor deferred). Moved here from the plans' working ledgers (git-ignored) on 2026-12-20 so they survive. Pick any for a sweep; none loses data today.

The sweep (`docs/plans/deferred-minors-sweep-plan.md`) removes each line it fixes; a line it keeps carries the ruling that keeps it. Fixed so far: `pdf_results:regress` (T1) and `pdf_results:compare_crawl` (T2) in 0.20.37, the PDF reader in 0.20.38, the crawls and the crawl fallback in 0.20.39, the external watchers in 0.20.40, the Data-Fix lines and the spec focus groups in 0.20.42; round 2 (2026-12-21): the Data-Fix lines left by 0.20.42 and the FINA/LEN ranks lines in 0.20.44, the PDF rake tasks and the PDF reader lines in 0.20.45.

## PDF rake tasks

Fixed in 0.20.45: the four lines of the review of 0.20.37 (failure messages kept whole for `regress`, its PDF folder cleaning, the laps note of `compare_crawl`, the `same_name?` comment).

## PDF reader

Fixed in 0.20.38 (F4, F6 + F3, F1, F2, `goandswim`). Kept by a ruling, with a spec where one could be written:

- a status on a Niagara lap line ("SQU" under FINALE) is still read under the header bands: no wrong reading could be reproduced (the real page and the status injected on the 1500 m and 800 m fixtures read the status and every lap), so the reading is pinned and `RecordBuilder#lap_row_bands` stays as it is.
- the 800 m lap row's Pos band widened to the 400m label and `Laps#next_level` counting lap lines: no corpus case, nothing a spec could show wrong.
- GoAndSwim relay years stay paired with the swimmers in print order (the years column does not sit on the swimmers' lines); a relay with some members' years printed and others none now gets a `year` warning.
- a GoAndSwim relay printed without "~" rows (not in the PDFs on disk) and the third title line of the Emilia-Romagna regionals (warnings only): no generic rule from the layout.

### Found by the 0.20.41 regression run

Fixed in 0.20.45 (`dbmeeting` version 3 reads the "Punti" column).

### Left by the 0.20.38 final review

Fixed in 0.20.45: the status in the heat-position cell (only with `heat_rank` in `status_in`), the relay `year` warning (every member without a year), the `LineCells` comment, the Baldesio 2026 start lists (`skip_pages`, `ficr` version 7). Kept by a ruling:

- `EventBook#keep_one` drops the flags of the copy left out: they describe that copy's reading, not the row kept (unlike `#merge`, whose two copies make one row); written on the method.
- an "NP" in the heat-position cell still comes before the `NC` of a "Non Classificati" section: a row's own token comes before its section's status, as for the time and rank cells.

### Left by the 0.20.45 final review

- `RecordReader#skip_page` leaves the open record open: a continuation line at the top of the page after a programme would join the row before it (no corpus case; closing it with `PageWalker.close` would be the safe side).
- no fixture of the DBMEETING order with "Punti" after "P.Tab" (Toscana, Natali, Valdinievole, Il Piastrà); the one fixture prints it between "Tempo" and "P.Tab" (Christmas 2025).
- `Regress::Diff` calls `Summary.clean_message` without the data root: a baseline kept from before 0.20.37 (full paths) with a space in a file name shows one false message change.
- `CrawlComparisonSummary` keeps the old laps note ("one in N") in cache until a file changes (`CrawlComparison::REPORT_VERSION` not bumped): cosmetic.
- the `skipped` message of a whole page is the bare line text; a "page skipped:" prefix would read better on the report card.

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

Fixed in 0.20.44: the card years in the same-swimmer rule, one team score per team, and the FINA/LEN alert lines (count, outdated block, result-free source, nits).

### Left by the 0.20.44 final review

- the commit summary (counts table, team scores card) still counts both scores of a team printed two ways; the commit stores one (its report says so since the final review).
- no spec pins the year of a bound key's DB row in the commit's same-swimmer fold (`Committers::Swimmer`, `@year_by_key` on the existing-row path).

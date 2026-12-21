# Deferred minors (reviews of 0.20.21-0.20.36)

The Minor findings of the final reviews of the PDF reader track, the crawl fallback and the external watchers, left unfixed by the review rule (Critical and Important fixed, Minor deferred). Moved here from the plans' working ledgers (git-ignored) on 2026-12-20 so they survive. Pick any for a sweep; none loses data today.

The sweep (`docs/plans/deferred-minors-sweep-plan.md`) removes each line it fixes; a line it keeps carries the ruling that keeps it. Fixed so far: `pdf_results:regress` (T1) and `pdf_results:compare_crawl` (T2) in 0.20.37, the PDF reader in 0.20.38, the crawls and the crawl fallback in 0.20.39, the external watchers in 0.20.40, the Data-Fix lines and the spec focus groups in 0.20.42; round 2 (2026-12-21): the Data-Fix lines left by 0.20.42 and the FINA/LEN ranks lines in 0.20.44, the PDF rake tasks and the PDF reader lines in 0.20.45, the crawls and external watchers lines in 0.20.46.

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

### Left by F10 (0.20.47)

Fixed in 0.20.50: the bracket wrap (the line's first bracket must close; across a page break the open record's last line), the zero-member relay in separator mode (an error). Fixed in 0.20.51: the 12 relays ranked "0)" of the Toscana regionals 2020 are out-of-race rows with their time (guests of another region, the operator's ruling of 2026-12-21).

### Left by the 0.20.45 final review

Fixed in 0.20.50, all five lines: `skip_page` closes the open record and prefixes "page skipped:", a fixture of Il Piastrà 2026 ("Punti" after "P.Tab"), `Regress::Diff` cuts the data root, `CrawlComparison::REPORT_VERSION` 3.

### Left by the 0.20.50 final review

- a DBMEETING relay whose last line on a page ends on an unclosed "(" with no tail printed after it would take the next page's relay row of the same event ("2) ...", its first bracket closes too) as its rest: a fifth member and a `relay_swimmers` error, one row lost. No corpus case (a cut time always has its tail); a fix would refuse, on the cross-page path, a line that anchors a row with a timing.
- `Validation#inline_members?` reads the separator from the registry profile named by `document.profile_id`, not from the profile the document was read with: a profile trial (`ProfileTrial`, the review page) of a candidate with a new id and a separator scores a zero-member relay as a warning. Fix: an optional `profile:` for `Validation.call`, passed by the trial.
- tests: the page-break spec leaves out the category heading DBMEETING prints again under the title (it passes with it); the FICR skipped-page spec observes `PageWalker.close` instead of an unread line after the programme page.
- the `PageWalker` class comment does not describe the leg-tail resume nor the tightened bracket wrap; the sweep plan's "Fixed so far" line stops at 0.20.46; Task 56's test lives in `record_reader_dbmeeting_spec`, not in the relays spec the plan named.

### Left by the 0.20.51 final review

- `Anchor#banded?` opens a record when the first word of the rank cell is "0)" (or "fc"), while `Assembler#rank_marker` flags the row only when the whole cell is: a stray word in that cell would give an unflagged row, ranked among the others (no corpus case; test `@sheet.values[:rank].first&.text` too).
- the Toscana 2020 p. 66 example "reads no record from a wrapped time whose relay row was not read" now reads that relay row: its title is out of date and the 0.20.47 case (a wrapped tail under a relay row that opened no record) has no fixture left (an in-memory variant with an unreadable rank would keep it).
- no unit spec of `Tokens.zero_rank?` in `tokens_spec.rb` ("0)" and " 0) " true; "0", "00)", "10)", "0°" false).
- `result_extraction.md` ("Status, notes, out of race"), `profile/schema.rb` and the `Assembler` class header still name only `fc` / `FG` as the out-of-race markers of the rank column.

## FICR and Go&Swim crawls, crawl fallback

### Crawl link and `auto_crawl_fallback` (D4, 0.20.30)

Fixed in 0.20.39, but one line kept by a ruling:

- a linked crawl in review blocks the clean-up of the FIN entry's result-free LT2 (`Cleanup::Safety#entry_refusal` checks every base of the entry): kept, the conservative side (the LT2 moves once the crawl's review ends or it is committed; no data at risk, one redundant file left in `results.new` meanwhile).

### Left by the 0.20.39 final review

Fixed in 0.20.46: the `CrawlLink` refusal without the ops DB, the crawler's scan of the season folder (`withFinEventLink` reads only the head of another meeting's LT4), the `season_board.md` line on a PDF LT4 of unknown error count (the doc was wrong: such an LT4 is chosen but unchecked, so no switch is offered; Extract, then the forced "Extract again", writes the count; wording corrected by the final review).

## External watchers

Fixed in 0.20.40, but three lines kept by a ruling:

- the comparison card's full text report (the `<details>` under the card) stays in English: it is the `pdf_results:compare_crawl` report, shared with the terminal; its summary line, field names included, follows the page language.
- the crawl file is parsed twice on a cold cache (the card's facts and the comparison, each cached per file version): once per file change, not per page.
- the "Needs you" source reads every doubtful listing of the season (a few dozen at most) before keeping the first 10 open questions.

### Left by the 0.20.40 final review

Fixed in 0.20.46: an automatic FICR / Go&Swim crawl whose crawler cannot start or stays busy gives its listings their attempt back; the DB-restore release is tested through `perform_now`; the cache key of `SourceChoiceComponent#crawl_facts` has a code version.

## Data-Fix

Fixed in 0.20.42, but one line kept by a ruling:

- `TwinAnswers.store_apart!` writes `not_twin_of` on a bound swimmer card too: kept, the two cards stay symmetric (`apart?` reads either card, `clear!` drops both) and a card unbound later still says "two swimmers".

Fixed in 0.20.44: the card years in the same-swimmer rule, one team score per team, and the FINA/LEN alert lines (count, outdated block, result-free source, nits).

Fixed in 0.20.49: the left-overs of the 0.20.44 final review (one team score per team in the Step 2 card and the commit summary, `DataFix::TeamScores`; a spec on the DB year of a bound key in the same-swimmer fold).

## Season board by year pair

Fixed in 0.20.49: the subtitle of a pair without the board, the Italian current-pair marker, the Prepare from the board seen from Sources (season kept, refused path back to the board), a second waiting file tied to one row, the linked calendar of a duplicated FIN id, the Phase 1 found on disk, a FIN source of another season in Sources and in the Outbox.

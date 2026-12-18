# PDF reader track: design

Status: approved by the operator on 2026-12-18 (order, scope, the "Non classificati" rule, revised the same day after the corpus read); builder check done the same day (its questions answered in the F4 and F6 sections and under "Calls made while writing"). Size: a project of six independent deliveries, one version each. Evidence, counts and PDF names stay in `docs/plans/results-sources-backlog.md` (items T1, T2, F1-F4, F6); this document says what to build, in which order and how each delivery is judged done.

Delivered: T1 (0.20.21), F4 (0.20.22), F6 + F3 (0.20.23, pulled ahead of F1 by the 4° Trofeo Christmas Swim 2026; it also cleared every `duplicate_swim` of F2), F1 (0.20.24, with the 400 m lap of the 800 m), the `fin` name-cell "FC" of F2 (0.20.25), T2 (0.20.26). The reader track is done.

## Intent

The rest of season 262 brings the layouts the backlog items are about: the regional championships from late January to March 2027 (Veneto on the `niagara` profile, Sicilia, Friuli, Sardegna and Liguria on `fin`, Coppa FIN Calabria on `ficr`). The operator wants the result PDF reader to read them without hand fixes, because the PDF is the source of truth (it wins over a crawled file). Every reader change must prove, before it is committed, that it changes only the PDFs it was meant to change: that is what T1 is for.

One reader bug is already in production data: on the Campionato Indoor (meeting 20160, committed) the FICR "Non classificati" heading of heat 4 stays in force into heat 5, so three valid 1500 m swims (PANZA Egidio 25'00.77, NETTI Giovanni 25'01.73 and a third one) are stored as out of race with rank 0.

## Goals

- A regression tool (T1) that reads every result PDF on disk with the current code and compares it with a stored baseline, so each fix shows exactly which PDFs and rows it changes.
- "Non classificati" sections closed where they end (F4, below), their unmarked rows kept as the reader stores them (the operator's rule).
- The Niagara 1500 m pages read (F1); the swims read twice gone (F2); the two FICR layouts of Gonzaga and Calabria read (F3, F6).
- A PDF against crawl comparison (T2), the measure the later FICR fallback (K1-K6) needs.

## Non-goals

- The idea items: F5 (team keys cut at two widths), K1-K6, W1-W7, G1-G4, S1-S6. Each gets its own design pass later.
- O6: the operator's decision is taken (the FIN rank rule holds for every federation); it is an operator run of **Recompute ranks** on the 27 seasons, no code.
- Re-importing committed meetings. The tools say which differ; each correction run is the operator's click, one meeting at a time.
- A Go&Swim layout profile, or any new profile beyond the FICR variant F6 needs.

## Anti-goals

- A fix committed without a regress run, or with changes in PDFs it did not mean to touch.
- Any write under `crawler/data` by T1 or T2 (both read-only; the baseline lives under `tmp/`).
- A crawled file stored differently because of F4: the rule needs the PDF's sections, which a crawl does not have.
- A valid swim stored as disqualified because a section stayed open.

## Approaches

- **A. One delivery per item, T1 first (chosen by the operator, 2026-12-18).** Each fix is one version with its specs, a regress run showing only the intended changes, the CHANGELOG entry and, where an extraction must be made again, a profile version raise (the 0.20.16 staleness path then offers **Extract again and rebuild**). Committed on `main` like the 0.20.x fixes; the operator pushes.
- B. One branch with every fix, merged at the end. Rejected: the regional PDFs arrive from late January, so each fix is useful as soon as it is ready, and one version per fix keeps each regress diff readable.
- C. Fix the readers first and build T1 later. Rejected: T1 is what caught the 0.20.11 Niagara regression; every fix needs it.

## Order

1. **T1** `rake pdf_results:regress`, then save the baseline of seasons 242, 252 and 262.
2. **F4** sections and the "Non classificati" rule: it corrects production data (the Indoor), so it comes before the other readers.
3. **F1** Niagara 1500 m.
4. **F2** swims read twice (the two Buonconsiglio PDFs first: 869 of the 882 flags).
5. **F6 + F3** the FICR layouts (investigated together: both may be a second FICR listing type).
6. **T2** `rake pdf_results:compare_crawl`.

## Design

### T1. `rake pdf_results:regress`

- `bin/rails pdf_results:regress seasons=242,252,262 [save=1] [only=<text>]`.
- Reads every result PDF of `pdfs/<season>/` **and** `pdfs.done/<season>/` (the Files tab **Archive** moved many there, the Indoor and Calvino included). `PdfResults::Extraction` today takes the season only from a `pdfs/<season>/` path: regress must read the archived PDFs too, without changing what a normal extraction accepts or writes (builder's choice: a season override for this caller, or a temporary data root).
- Each PDF is extracted into a temporary folder (`output_dir:`), never into `results.new`.
- Per PDF it keeps a summary: status, profile id and version, report counts (events, results, relays, errors, warnings, flags by code), and one row per result: event code and gender, category, rank, heat and heat position, name (or relay name), team, year, timing, status, disqualified, out of race, points, lap count, relay swimmer count, and the page where known.
- `save=1` writes the baseline `tmp/pdf_regress/<season>.json` (one file per season). Without `save` it compares with the stored baseline and prints:
  - per season: PDFs read, unchanged, changed, new (no baseline entry), gone, failed;
  - per changed PDF: the flag counts that changed (`duplicate_swim 509 → 0`), then the removed and added rows, paired by event, page, year and time and grouped by the fields that changed; unpaired rows listed as removed or added.
- `only=<text>` restricts the run to the PDFs whose file name contains the text (a quick loop while fixing one PDF); a run with `only` never saves.
- Read-only otherwise. About 15-20 minutes for the three seasons (290 PDFs, 2-6 s each): the console shows one line per PDF.
- Done when: a save followed by a compare on unchanged code reports 0 changed PDFs; a spec covers the pairing and the output on two tiny summaries.

### F4. "Non classificati" sections and their rows

**Section end.** An unranked section ends at the next category, heat or event heading (`RecordReader::Context` already clears it on a category or heat section: the leaks come from headings the profile does not know), and at the first row that prints a rank of its own (engine rule, every profile: a ranked row is never "non classificato").
- `ficr`: no `heat` section today, so "Serie 05" does not end the "Non classificati" of heat 4 (the Indoor). Add the heat heading. This also fills the heat of FICR heat-sheet rows: expected in the regress diff, said in the CHANGELOG.
- `fin`: on the 3° Meeting Albatros SC p. 114 no heading follows the section: under "MASTER 160X" the relays are printed in heat blocks, each ranked from 1, separated only by a "Pubblicata: … ore 13:xx" line (ignored). The next block's "1 2 Aquarius Piscina Canosa … 2'59.81" prints a rank and a lane: the engine rule above ends the section there. In an unranked section of `fin` a single number in the rank column is the lane (`RecordBuilder`): the rule needs the row to print a rank as well as its lane, or a rank and a time (builder's call, checked with the regress). If the regress shows the engine rule changing rows it should not, fall back to a `fin`-only section break on "Pubblicata:" (a new schema key that only ends a section).

**The rule** (the operator's, 2026-12-18, as revised the same day after the corpus read of Task 8). A row's own marker always wins: "SQ" and its reasons are a DSQ, "NP" / "Assente" a no-show (not disqualified, since 0.20.0), "RT" retired, "FC" / "Fuori gara" out of race. A row of a "Non classificati" section with no marker of its own takes the section's `NC`, whatever the section holds: with a time it is out of race (time kept, no rank), without a time a swimmer entered who did not swim (not disqualified, rank 0, the "NC" marker kept as the note). This is what the reader already stored; F4 changes where a section ends, not what its rows are.
- *First version, withdrawn.* The first rule split the sections by what they hold: a section of one category held the category's DSQs (disqualified, time and points kept), a catch-all section (no category heading, or rows of several categories) its out-of-race swims and no-shows; lane 0 without a time was a no-show anywhere. The regress over the 289 PDFs of seasons 242-262 showed it wrong for FIN: every FIN PDF read prints its real disqualifications "SQ" (in the timing column, with the reason on the next line: 12 in the XV° Memorial Brunelleschi against 209 unmarked rows the first rule made DSQs); of 1682 unmarked rows without a time 1342 belong to swimmers with no timed swim anywhere in the meeting (absent, not disqualified); the timed unmarked rows are foreign swimmers ("HARVEY Isabel Danielle FC CAN") or a team's second relay (Quattro Star, 2'01.93, while its first relay ranks 3rd). The operator chose the catch-all handling for every section.
- a non-scoring class printed as its own category with ranks (U20, the old U25) is an ordinary category: no change.

**Where.** The section ends are the reader's (`RecordReader::Context#end_unranked!`, `PageWalker`, `Anchor#ranked?`, the `ficr` heat heading, the `fin` category headings with the gender in words); the outcome stays with `Lt4Writer::RowBuilder` and `Import::ResultOutcome` as they are. "FG" / "Fuori gara" stay in `Tokens::STATUS_MAP` under `NC` (no crawled file carries "FG"; a timed `NC` row is out of race anyway); "NT" stays `NC`.

**Committed data.** After the fix: `rake pdf_results:compare_db` (or the correction gate) on the five season-262 meetings imported from a PDF with such rows: Trofeo Lalla Cecchi, 11° Trofeo Flegreo, 9° Sardinia in Water, Campionato Indoor (20160), 1° Trofeo Master Fin Plus Ostia. Each meeting that differs is listed for the operator's re-import; the Indoor certainly does. Their five PDFs are archived in `pdfs.done/262`, which `compare_db pdf=` refuses today: it learns to read `pdfs.done` the same way T1 does (still extracting into a temporary folder). A re-import itself starts from the PDF moved back to `pdfs/262` (Files tab **Move back**): the operator's step.

**Versions.** `fin` and `ficr` versions raised (only `results.new` sources are marked outdated; 262 has none today).

Done when: the Indoor reads its three heat-5 swims ranked and not out of race; the Albatros relays (Aquarius Piscina Canosa, Mediterraneo Sport) are ranked; fixture pages of a one-category section, a heat section and a lane-0 row give the outcome above; the regress diff shows only the rows the leaks had caught, the heat of FICR heat-sheet rows and the rows under the headings `fin` did not read; the compare_db list is in the CHANGELOG entry.

### F1. Niagara 1500 m pages

As the backlog says: the header block takes the two rows of lap labels below it as lap bands of the 2nd and 3rd record rows (stacked laps), while the name, team and year bands keep the first two header rows (`Geometry::HeaderFinder`, `profiles/niagara.yml`, the record continuation of the lap rows). Fixtures: one 1500 m page of the Veneto layout and one of the Verona layout (FFaker names). Done when the four PDFs (five files) give their 1500 m results with names, teams, times and laps (Veneto 100, Bettiol 87, Verona 2° 32, Verona 3° 38) and the regress shows no other Niagara change.

### F2. Swims read twice

- Buonconsiglio (14° and 15°): diagnose on one heat-sheet / summary page pair before changing anything. The rule the backlog first suspected (one side without laps counts as agreeing) is already how `EventBook` compares laps; the difference is elsewhere (merge key, category, name).
- `fin` name cell: a category code glued at the end of the name ("CRISTAUDO Bruto Armando 81M", Sicilia 2026) is a category; an "FC" glued to the name (Friuli 2025) is the out-of-race marker.
- `ficr`: the same swim under "A20 Under" (NC) and under the Master category (13° Trofeo Estivo Puglia): check which listing is the swimmer's category before merging; under the F4 rule a non-scoring class printed as its own category is an ordinary category.
- Sardegna 2025 (3), Cultura 2026 (1), Piemonte 2026 (1): to check.
- Done when the eight PDFs report no `duplicate_swim` and the regress shows no other change.
- 0.20.23: the eight PDFs report no `duplicate_swim` (Buonconsiglio prints every swim four times: the later copies now merge into the copy merged already, a rule F6 added for Lombardia 2026; the Sicilia "81M" and Friuli "FC" copies merge, the clean name kept). Still open: the `fin` name cell itself keeps a trailing category code or "FC" where no second copy exists.

### F6 + F3. The FICR layouts of Calabria and Gonzaga

- Coppa FIN Calabria 2ª tappa (season 252): from about p. 29 a second FICR layout ("Nominativo / Naz / Anno / Società / Ser. / Cor / Pos / Tempo / Pti. SC / Master", no laps). Read it with its own bands: a second profile, or a variant of `ficr` detected by its header labels (builder's choice, by what the profile schema supports). The page title "COPPA FIN CALABRIA 2026 - 2° TAPPA" becomes an ignored page-top line.
- 7° Trofeo Gonzaga-Memorial Rascaroli (season 262): find the layout of the rows without time and why five events stay empty; if it is the same second layout, the same fix covers it.
- Done when Calabria reads with 0 `no_timing` errors on the second layout and no title in a team, Gonzaga's five events have their results and its errors fall to the level of the other FICR PDFs, and the regress shows no other FICR change.
- Not in F6: the Calabria file holds two meetings (pages 1-28 the 1ª tappa, Cosenza 07/12/2025, which has its own file in `pdfs/252`; pages 29-51 the 2ª tappa, Reggio Calabria 15/03/2026), and `EventBook` merges the events of the same name of both. Keeping only the stage a file is named for is a new reader capability (a meeting boundary), recorded as backlog item **F7**: nothing waits on it (the 2ª tappa was imported from its FIN crawl), and today a page range (`pages=29-51`) reads one stage by hand. It moves up if the season-262 Calabria stages come printed cumulatively again.

### T2. `rake pdf_results:compare_crawl`

`bin/rails pdf_results:compare_crawl pdf=<result PDF or PDF LT4> crawl=<crawl LT4> [limit=<n>|all] [out=<file.json>]`, read-only. Built on `PdfResults::Scoring`, which already compares a candidate LT4 with a truth LT4 (events by code, swimmers by name prefix and year, relays by team): the PDF side is the candidate, the crawl the truth. Output in the style of `compare_db`: the measures, then the differences grouped by field (team, time, category, rank, DSQ, laps), then the rows on one side only. A PDF given as a PDF is extracted into a temporary folder first, as `compare_db` does. Done when the Indoor (PDF against its FICR crawl) shows the differences the backlog lists for K1-K4: one swimmer missing from the crawl, every crawl rank empty, ten categories one band younger.

## Each delivery

- Specs first (`spec/strategies/pdf_results/...`, fixtures from `rake pdf_results:fixture`, swimmer names from FFaker).
- `rake pdf_results:regress` before the commit: the diff is read and summed up in the CHANGELOG entry.
- CHANGELOG entry and version bump; `docs/pdf_processing/result_extraction.md` updated where the reader's rules change; the backlog item marked done.
- Commit on `main`; the operator pushes.

## Calls made while writing (for the operator to check)

- F4: a ranked row ends a section (engine rule: a rank and a lane), with a `fin`-only break on "Pubblicata:" as the fallback (not needed).
- F4: "FG" / "Fuori gara" stay in `Tokens::STATUS_MAP` (see F4); "NT" stays `NC`; DBMEETING's "nc" row marker keeps today's handling.
- F6: the two-meetings-in-one-PDF split is deferred to the new backlog item F7.
- T1 and `compare_db` read `pdfs.done/<season>` too.

## Left to the builder

- How regress reads the PDFs of `pdfs.done` (season override or temporary data root), the summary file format and the pairing details.
- Whether F6 is a new profile or a `ficr` variant.
- Fixture pages and spec layout.

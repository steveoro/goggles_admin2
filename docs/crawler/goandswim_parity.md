# Go&Swim crawl parity with the result PDFs (backlog K5)

Measured 2026-12-19 for admin2 0.20.29: Go&Swim **passed for individual results and relays**. `DataFix::CrawlParity::PASSED` lists `goandswim` for both kinds, so a Go&Swim crawl may stand in for a result PDF that cannot be read (the fallback rule of `docs/plans/ficr-crawl-fallback-design.md`, delivery D5). The one gap: the site leaves out some rows without a time (see "Rows on one side only"), so a stand-in crawl may lack a few no-shows or disqualifications.

## The measure

The two meetings of season 262 with a Go&Swim crawl and a result PDF (23° Trofeo De Akker, 50 m pool; 14° Trofeo Coopernuoto Master, 25 m pool), crawled again live with the 0.20.29 crawler, then compared with `pdf_results:compare_crawl imported=1`: the crawl as Data-Fix would store it, the PDF read by the `goandswim` profile.

Acceptance: no row on one side only; every other difference explained, or in a field the PDF does not print.

| Meeting | Results (PDF / crawl / paired) | Relays (PDF / crawl / paired) | Time equal | Category equal | Rank equal | Laps equal | Name equal |
|---|---|---|---|---|---|---|---|
| 23° Trofeo De Akker | 702 / 655 / 653 | 0 | 653 / 653 | 653 / 653 | 653 / 653 | 497 / 497 | 651 / 653 |
| 14° Trofeo Coopernuoto Master | 1280 / 1279 / 1279 | 41 / 52 / 41 | 1181 / 1181 | 1279 / 1279 | 1181 / 1181 | 1289 / 1289 | 1279 / 1279 |

Team, gender, disqualification and relay time are equal on every paired row of the two. The 41 relays of Coopernuoto also have the same category on both sides (checked on the two LT4 files: the PDF's band, "MASTER 80" resolved from the swimmers' years, against the crawl's), and the crawl carries their swimmers as the PDF prints them.

Before 0.20.29 no GoAndSwim PDF was read, and the crawler dropped every no-show: Coopernuoto had 92 rows in the PDF only.

## The crawler change (0.20.29)

- A no-show (status `N`, "Non part") is kept, as the result PDF prints it: no time, no rank, not disqualified, with the printed marker in `status` (Data-Fix reads it with `Import::ResultOutcome`, as it reads the PDF's marker: rank 0, the marker as the note). A disqualification ("Squalif.") and any other row without a time ("Rit.") keep their marker the same way.
- A swim out of race ("02'28"10 Fuori Gara") keeps its time with `out_of_race: true` and no rank; before, it was kept without a time.

## Rows on one side only, explained

**Rows the site does not publish (PDF only, none with a time):**

- **De Akker, 47 rows:** for this meeting the site answers only the rows with a time (every row of its API has status `T`): the 41 no-shows and the 6 disqualifications the PDF prints are not on the site at all.
- **Coopernuoto, 1 row:** an "Assente" (100 SL M40). The site lists the meeting's 91 "Non part" no-shows, which now pair, but not this one.

A Go&Swim crawl standing in for a PDF therefore lacks these rows. They have no time and rank 0. If the PDF becomes readable later, re-importing it adds them.

**A nation code touching a long name (De Akker, 4 rows, a reader limit):** a nation printed right after a long name, with no gap, stays in the name (the ruling of `docs/pdf_processing/result_extraction.md`, "Known limits"). Two rows pair with "… POR" left in the PDF name. Two rows of a wrapped name ("… ITA" between the two lines of the name) do not pair, so they show up once on each side. In all four cases the crawl has the right name.

**Rows the PDF does not print (crawl only, Coopernuoto):**

- 9 relays of the 6x50 SL, a team event the PDF does not include;
- 2 relays of the 4x50 MI swum out of race ("Fuori Gara"). The PDF leaves them out: its 100-119 list goes from 8 to 10. The crawl keeps them out of race, with their time.

So the strict acceptance ("no row on one side only") is not met. Every row on one side only falls into one of three cases: a row without a time that the site does not publish, a row the PDF does not print, or the nation-code limit of the reader. Every row the PDF prints with a time has its pair in the crawl. Ruled as passed (see the plan's ledger); cost if wrong: a meeting imported from a stand-in crawl lacks those untimed rows until its PDF is re-imported.

## Run it again

```bash
# a crawl of the meeting (Sources crawler tab, kind Go&Swim), then:
bin/rails pdf_results:compare_crawl pdf=crawler/data/pdfs/262/<meeting>-res.pdf \
  crawl=crawler/data/results.new/262/<meeting>-lt4.json imported=1 limit=all
```

`imported=1` takes the season from the crawl's folder (or `season=<id>`). The task is read-only: the PDF is extracted into a temporary folder and the crawl file is not changed (see the FICR page for the "Crawl side" line, 0.20.39).

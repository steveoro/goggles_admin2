# FICR crawl parity with the result PDFs (backlog K5)

Measured 2026-12-19 for admin2 0.20.28: FICR **passed for individual results**; its relays pair and match in time but come without a category (see "Relays" below). `DataFix::CrawlParity::PASSED` lists `ficr` for individual results only (`passed?('ficr', kind: :relay)` is false), so a FICR crawl may stand in for the individual results of a result PDF that cannot be read (the fallback rule of `docs/plans/ficr-crawl-fallback-design.md`, delivery D5).

## The measure

Five meetings of season 262 with a FICR crawl and a result PDF, crawled again live with the 0.20.28 crawler (the event summary as the row set, one result per entry), then compared with `pdf_results:compare_crawl imported=1`: the crawl as Data-Fix would store it (categories by its rule, from the year of birth; individual ranks per event, category and gender by the one rank rule).

Acceptance: no row on one side only; every other difference explained, or in a field the PDF does not print.

| Meeting | Results (PDF / crawl / paired) | Relays | Time equal | Category equal | Rank equal | Laps equal | Name equal |
|---|---|---|---|---|---|---|---|
| Campionato Indoor (1500 SL) | 73 / 73 / 73 | 0 | 69 / 69 | 73 / 73 | 69 / 69 | 2001 / 2001 | 73 / 73 |
| 25° Trofeo Città di Verolanuova | 650 / 650 / 650 | 18 / 18 | 618 / 618 | 650 / 650 | 612 / 612 | 1089 / 1089 | 574 / 650 |
| 17° Trofeo Città di Saronno | 1307 / 1307 / 1307 | 84 / 84 | 1269 / 1269 | 1307 / 1307 | 1262 / 1262 | 1381 / 1381 | 1258 / 1307 |
| 2° Trofeo Sporting | 549 / 549 / 549 | 0 | 523 / 525 | 549 / 549 | 511 / 518 | 597 / 597 | 532 / 549 |
| 21° Meeting della Solidarietà | 498 / 498 / 498 | 18 / 18 | 471 / 471 | 498 / 498 | not printed | 218 / 218 | 486 / 498 |

Team, gender (where printed), disqualification and relay time are equal on every paired row of the five.

Before 0.20.27 and 0.20.28 the same five pairs had 7 rows on one side only and 638 category differences.

## The differences, explained

- **Names (154 rows):** the PDF cuts a long name at its column width ("… giuseppe lu" for "… giuseppe luca"); in every case the PDF name is the start of the crawl's. The crawl is the better side.
- **Sporting, 2 times and 7 ranks:** FICR's own site has two wrong 400 SL times (one swim at 31'15.98 instead of 5'25.31, one at 6'41.48 instead of 6'16.29); the 7 rank differences are the places of that event that follow from them. These are errors of the source, not of the crawler.
- **Solidarietà, 1 time:** a disqualified 200 FA swim. The PDF prints "SQ" without a time, the crawl keeps the time with the disqualification. Both are stored disqualified with rank 0.
- **Solidarietà, ranks and gender:** this PDF prints neither, so there is nothing to compare.

## Relays: no category at the source

The 120 relays of the five meetings pair with the PDF's and their times are equal, but none has a category: the site now answers the per-category relay calls with no rows (the FICR crawls made in October 2026 still have their relay categories), so every relay comes from the event summary with `category: null` (the crawler warns once per event), and no FICR call gives the relay swimmers. `compare_crawl` does not compare relay categories (it pairs relays by team and time), so the table above does not show it.

Without a category and without swimmers, `Import::RelayCategory` cannot decide the band: Data-Fix leaves the relay `unresolved`, Phase 5 does not stage it and its step is blocked. So a FICR crawl standing in for a PDF needs the relay categories from somewhere else (the operator, or the PDF when part of it can be read) before it can be committed; the fallback rule (D5) has to take this into account.

## Run it again

```bash
# a crawl of the meeting (Sources crawler tab, kind FICR), then:
bin/rails pdf_results:compare_crawl pdf=crawler/data/pdfs.done/262/<meeting>-res.pdf \
  crawl=crawler/data/results.new/262/<meeting>-lt4.json imported=1 limit=all
```

`imported=1` takes the season from the crawl's folder (or `season=<id>`). The task is read-only: the PDF is extracted into a temporary folder and the crawl file is not changed. Its "Crawl side" line says how the categories were set (0.20.39): by the season's rule, or as crawled when the crawl has no meeting date or no swimmers (relays only); a row whose category stays blank gets no rank there (Phase 5 computes its category from the year of birth).

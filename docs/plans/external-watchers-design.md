# External results watchers (FICR, Go&Swim): design

Status: **approved by the operator on 2026-12-20** (written 2026-12-19 while the operator was away, after the W1 and G1 spikes; builder check done, its questions settled below as my calls; the operator's answers are under "Questions for the operator"). Built with every outward-facing path off by default or behind an operator click: E1 (listings, matcher, store, Check button, the opt-in daily check) in 0.20.32, with the matcher made stricter after its final review (a town counts once, seasonal words only with the same edition; youth meetings, events longer than 4 days and two listings of one site on one row are never sure); E2 (board flags, "Needs you" questions, **Crawl from ...**) in 0.20.33; E3 (the opt-in automatic crawl `auto_external_crawl`, provider crawls under their own activity key, never the row's FIN crawl slot, the "PDF vs crawl" line on the Step 1 source card) in 0.20.34. Backlog items W2-W7 and G2-G3 (`docs/plans/results-sources-backlog.md`, sections 2 and 3).

## Why

FIN often publishes a meeting's results late, and often only as a PDF; FICR and Go&Swim put the same results online the same day under their own titles. Since 0.20.30 a FICR or Go&Swim crawl linked to its board row can stand in for a PDF that cannot be read (0.20.31, `DataFix::SourceChoice`), but someone has to find the meeting on those sites, crawl it and link it. The watchers find them: every day they read the two sites' event lists, match each event with a FIN row of the season, and offer (or, with a switch, run) the crawl, already linked to its row.

Goals: no FICR or Go&Swim meeting of the season goes unnoticed; a sure match costs the operator nothing; a doubtful one costs one click. Non-goals: other federations' or youth meets (listed by both sites, never shown once unmatched); importing anything without the PDF rule (K6 decides the source). Anti-goals: a wrong match crawled and linked by itself; requests to the sites beyond one list per site and year per day.

## What the spikes found (2026-12-19)

- **FICR**: `https://apinuoto.ficr.it/NUO/mpcache-30/get/schedule/<year>/*/*`, one request per publication year (a season needs two). 2026: 356 events of every kind, each with `Year`, `TeamCode`, `ID` (the three parts of the results URL the `ficr` crawl kind accepts), the title (double-encoded: UTF-8 read as Latin-1), the first date, the town and both dates in `Place`, the pool length. A first matcher on season 262: 11 sure matches, all right; 3 probable (same dates and town), one right; 81 events with no FIN row.
- **Go&Swim**: `https://risultati.goandswim.it/GasRestApi/publicevent/geteventlist`, one request for every event since 2016 (650), each with `eventId` (the `.../evento/<id>` URL), title, dates, organiser, `swimSeasonId` ("26-27"), and no town (`location` is always "-"). On season 262: three right matches by name (the three meetings that waited behind their PDF), two wrong on the word "Natale" alone. Two past seasons hold exactly 100 events: the list may be capped.

## Approaches

1. **Ruby watcher, JSON over HTTP from the app (proposed).** A job reads the two lists with `Net::HTTP` (both are plain JSON GETs), matches in Ruby against the board rows, stores the listings in the ops DB. Tests stub the HTTP with WebMock and recorded answers. The crawl itself stays the Node crawler's (`SourceCrawlJob` with the URL and the row's FIN event id, so the crawl arrives linked).
2. **Node crawler endpoints for the lists.** The crawler would fetch and the app would ask it. One more hop and the crawler must be running for a read the app can do itself; the crawler's job is turning a meeting into a file, not watching.
3. **Headless Chrome on the archive pages** (as the FIN watcher does). Needed for FIN's page, not here: both sites answer JSON.

## The design (approach 1)

- **Adapters** (`ExternalWatch::Sites::Ficr`, `::GoAndSwim`): one list request each (FICR: the season's two years), turned into `Listing(site, external_id, title, first_date, last_date, town, url, pool_length, season_key)`. FICR titles are re-decoded; a failed request is logged and retried on the next run, never an error page.
- **Matcher** (`ExternalWatch::Matcher`, shared): candidates are the board rows of the season (the stored summary) whose dates overlap the event's ±1 day; then, by score: the same town (FICR only), a common *distinctive* word of the names (lower case, no accents, no stop words: "trofeo", "master", "meeting", "città", "nuoto", "campionato", seasonal words such as "natale"), the same edition number ("22°", "XVIII", "3^"). Verdicts: **sure** (one candidate with the town or the edition number and a distinctive word), **probable** (one candidate on one signal), **ambiguous** (several), **unmatched** (none: kept, never shown).
- **Store**: an ops table `external_listings` (site, external id, title, dates, town, url, season, matched FIN event id, verdict, status `new` / `confirmed` / `dismissed` / `crawled`, first and last seen, the crawl's file once known). A listing is matched once; a confirmation or dismissal survives; a listing the site drops keeps its row (last seen).
- **What the operator sees**: a board flag **results on FICR** / **results on Go&Swim** with the link, on the row of a sure or confirmed match; a "Needs you" item per probable or ambiguous match (**Confirm**, pick the row, **Dismiss**); a **Crawl from FICR** button on the row of a sure or confirmed match of a past meeting without results in the DB, queuing `SourceCrawlJob` with the URL and the row's FIN event id (the crawl arrives linked, 0.20.30).
- **Automation**: two opt-in switches of `DataFix::Automation`, both off by default and both honoured by the master switch and `ADMIN2_AUTOMATION=0`: **Daily check of external results** (`auto_external_watch`: the daily run reads the lists and matches) and **Automatic crawl of external results** (`auto_external_crawl`: a sure match of a past meeting with no results in the DB and no results source on disk is crawled by itself, inside the crawl budget (`CrawlBudget`), one at a time). With both off, the app sends no request to the two sites by itself: only **Check now** does. Never a prepare: the source rule decides (a linked crawl is prepared by itself only with `auto_crawl_fallback` on and only when the rule chooses it).
- **Schedule**: once a day (`config/recurring.yml`, `default` queue with its own concurrency key `external_watch`, so it never waits behind a crawl; a no-op with `auto_external_watch` off), plus **Check now** on the board (operator click, any time); one request per FICR year and one Go&Swim request per run.
- **After a crawl (W7)**: when the row also has a PDF LT4, `pdf_results:compare_crawl` runs and its report is kept next to the crawl (listed on the Step 1 card).

## Calls made after the builder check (2026-12-19)

- **Rematching**: every run re-scores the listings still `new` (unmatched, probable, ambiguous, sure): a FIN row that appears late, or whose dates change, is found on the next run. `confirmed`, `dismissed` and `crawled` listings are never re-scored; a sure match that loses its row goes back to unmatched (its flag disappears with the row).
- **Candidates**: only board rows with a FIN event id (the crawl arrives linked through it; a row adopted from the 'Eventi' CSV has one). A row without one is never a candidate.
- **Automatic crawl**: through `SourceCrawlJob` with `origin: 'auto'`; the job's automatic guard accepts the kinds `ficr` and `goandswim` only with `auto_external_crawl` on; the activity entry is keyed by the board row (`fin:<id>`), so `CrawlBudget` counts it; queued by a `Scheduler.external_crawl!` like the calendar crawl (`automation_boundary_spec` pins it).
- **Season**: the board's latest season only (S5 makes it season-parametric later, on demand). FICR years: the years of the season's begin and end dates; Go&Swim: `swimSeasonId` `"YY-YY"` from the same two years.
- **After the results arrive**: flags and inbox items are shown only while the row has no results in the DB and no results source on disk; an inbox item resolves by itself once the row is committed. One flag per site; several listings of one site on one row stay listed (the operator picks in the inbox).
- **Load**: **Check now** reuses the last answer when it is younger than 10 minutes (ops snapshot `external_watch:<site>`); a Go&Swim season with exactly 100 events is noted in the run's summary (the list may be capped).

## Left to the builder

Table and column names, the score weights (tuned on the recorded season-262 answers, kept as fixtures), the wording of the flag and the inbox item.

## Questions for the operator

1. **Switches**: the daily check and the automatic crawl of sure matches are two switches, both off by default (with both off, only **Check now** sends a request). Fine, or should the daily check be on by default, like the FIN watcher? **Answer (2026-12-20): fine, both off by default.**
2. **Go&Swim without a town**: a sure Go&Swim match needs the same dates, a distinctive word and the edition number; everything else is probable (one click). Fine? **Answer (2026-12-20): fine.**
3. **Past seasons** (S5): the same matcher on demand from the season workspace, for the Go&Swim list (which carries the season) and the FICR years of that season. Worth it now, or after S1-S4? **Answer (2026-12-20): after S1-S4.**

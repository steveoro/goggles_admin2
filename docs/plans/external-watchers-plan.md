# External results watchers (FICR, Go&Swim) implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** every day (or on **Check now**) read the FICR and Go&Swim event lists, match each event with a FIN row of the board's season, and offer (or, opt-in, run) the crawl of a match, already linked to its row.

**Architecture:** one adapter per site turns a list answer into `ExternalWatch::Listing`s; `ExternalWatch::Matcher` scores them against the board rows; `ExternalWatch::Run` stores them in the ops table `external_listings` (re-scoring the `new` ones). The board, the inbox and the crawl buttons read that table only. Automatic crawls go through `SourceCrawlJob` (origin `auto`, kinds `ficr`/`goandswim`) via `SeasonBoard::Scheduler.external_crawl!`.

**Tech Stack:** Rails 8.1, Ruby 3.4, ops SQLite DB, Solid Queue, `Net::HTTP`, WebMock in specs.

**Spec:** `docs/plans/external-watchers-design.md` (draft written while the operator was away; the calls are marked there). Backlog: `docs/plans/results-sources-backlog.md`, sections 2 and 3.

## Global Constraints

- No request to the two sites from any spec (WebMock; recorded answers trimmed to fixtures under `spec/fixtures/external_watch/`).
- With `auto_external_watch` and `auto_external_crawl` off (default), the app sends no request to the sites by itself: only **Check now** does.
- One list request per FICR year and one Go&Swim request per run; **Check now** reuses an answer younger than 10 minutes.
- Never a prepare, never a commit: a crawl arrives linked (`fin_event_id`) and the source rule (0.20.31) decides.
- Every Ruby file starts with `# frozen_string_literal: true`; i18n en/it parity; CHANGELOG entry and `lib/version.rb` PATCH bump per delivery; ops tables only through `db/ops_migrate/` (`ops:prepare`).

## Review Focus

1. A site answering HTML, an empty list, a 5xx or a timeout: the run records the failure for that site and keeps the stored listings (no deletion, no verdict change).
2. A confirmed or dismissed listing is never re-scored or shown again; a `new` sure match whose row disappears loses its flag.
3. A row with results in the DB or a results source on disk shows no flag and no inbox item; the crawl button never appears for a future meeting.
4. FICR titles double-encoded (`CittÃ `) and Go&Swim titles with editions (`22°`, `XVIII`, `3^`) match their FIN rows; seasonal words alone ("natale") never make a sure match.
5. The automatic crawl: refused by `SourceCrawlJob` with the switch off (also when queued before the switch went off), counted by `CrawlBudget`, never queued twice for one row.

---

## E1 (0.20.32): listings, matcher, store, Check now

### Task 1: adapters

**Files:** Create `app/services/external_watch/listing.rb`, `app/services/external_watch/sites/ficr.rb`, `app/services/external_watch/sites/go_and_swim.rb`, `app/services/external_watch/http.rb`; specs under `spec/services/external_watch/`; fixtures `spec/fixtures/external_watch/ficr-schedule.json`, `goandswim-eventlist.json` (trimmed from the spike answers: the season-262 masters entries plus a few others).

**Interfaces:** Produces `ExternalWatch::Listing = Data.define(:site, :external_id, :title, :first_date, :last_date, :town, :url, :season_key)`; `ExternalWatch::Sites::Ficr.new(http:).listings(season) -> Result(listings:, error:)` (years = the begin and end years of the season; `external_id` = `"<Year>/<TeamCode>/<ID>"`; url `https://nuoto.ficr.it/#/NUO/results/<desc>/<Year>/<TeamCode>/<ID>`-style as `Sources::CrawlKinds` accepts it for `ficr`; title re-decoded when it holds `Ã`/`Â`; dates from `Place` "Dal dd/mm/yyyy al dd/mm/yyyy", else `Data`); `ExternalWatch::Sites::GoAndSwim` (`swimSeasonId` `"YY-YY"`, url `https://risultati.goandswim.it/evento/<eventId>`, town nil); `ExternalWatch::Http.get_json(url, timeout: 30) -> [json, error]` (never raises).

- [ ] Tests: the fixtures give the expected listings (count, one FICR listing in full with its re-decoded title and dates, one Go&Swim listing); HTML / 500 / timeout answers give `error` and no listings; the URL each listing builds passes `Sources::CrawlKinds` validation for its kind. RED, then implement, GREEN.

### Task 2: matcher

**Files:** Create `app/services/external_watch/matcher.rb`, `app/services/external_watch/names.rb`; spec.

**Interfaces:** `ExternalWatch::Matcher.new(rows).call(listing) -> Match(verdict:, fin_event_id:, candidates:)`; verdicts `:sure`, `:probable`, `:ambiguous`, `:unmatched`; rows are `SeasonBoard::Snapshot` rows with a FIN event id, dates overlapping ±1 day.

- [ ] Tests (from the spike, recorded rows as plain structs): the 11 FICR sure matches of season 262 stay sure (Indoor, Verolanuova, Saronno…); "Swim Mi Cup X-Master" → probable; the youth meet on the Gonzaga date and the Winter Cup → not sure; Go&Swim "22° TROFEO CITTÀ DI RICCIONE" → sure (edition + word), "SJR - Coppa di Natale 2026" and "2^ Trofeo sotto l'albero di Natale" → not sure; no candidate → unmatched; two candidates both named → ambiguous.

### Task 3: store and run

**Files:** Create `db/ops_migrate/<ts>_create_external_listings.rb`, `app/models/ops/external_listing.rb`, `app/services/external_watch/run.rb`; specs.

**Interfaces:** `Ops::ExternalListing` (site, external_id unique per site, title, first_date, last_date, town, url, season_id, fin_event_id, verdict, status `new|confirmed|dismissed|crawled`, candidates JSON, first_seen_at, last_seen_at); `ExternalWatch::Run.call(season:, sites: SITES, now:, reuse_within: nil) -> Summary(per site: listings, sure, probable, ambiguous, error)`; the last answer per site in `Ops::Snapshot` `external_watch:<site>`.

- [ ] Tests: a first run stores the listings with their verdicts; a second run re-scores `new` ones only (a row added between the runs turns an unmatched listing sure), leaves `confirmed`/`dismissed`/`crawled` alone, updates `last_seen_at`; a failed site keeps its stored listings; `reuse_within: 10.minutes` sends no request when the snapshot is younger; without the ops DB the run does nothing and says so.

### Task 4: rake + Check now + ship E1

**Files:** `lib/tasks/external_watch.rake` (`external_watch:check` prints the summary and the sure/probable matches), `ExternalWatchJob` (`background` queue, the crawl concurrency key; `origin: 'operator'|'auto'`; auto refuses with `auto_external_watch` off), the board header button **Check now** (`POST season_board/external_watch`), the two switches in `DataFix::Automation` (`OPT_IN`), their locales, `config/recurring.yml` (once a day), `automation_boundary_spec` pins; docs (`docs/season_board.md`), CHANGELOG 0.20.32, version.

- [ ] Tests: the job refuses an automatic run with the switch off and runs an operator one; the request spec queues the job; the recurring entry exists; the boundary pin. Full suite alone; commit.

## E2 (0.20.33): what the operator sees

### Task 5: board flag, inbox item, actions

- Board: `RowFlags` gets `external_ficr` / `external_goandswim` (a sure or confirmed listing of the row, row without results in the DB and without a results source on disk); the row's tooltip links the listing.
- Inbox: `Inbox::Sources::ExternalMatches`, one item per probable or ambiguous listing (`band: :review`): **Confirm** (one candidate) or the candidate list, **Dismiss**; resolved by itself when the row has results.
- **Crawl from FICR / Go&Swim** on the row (past meeting, sure or confirmed listing): `SourceCrawlJob` with the listing URL and the row's FIN event id (operator origin); the listing turns `crawled` when the crawl ends done.
- Controller `SeasonBoard::ExternalListingsController` (confirm, dismiss, crawl), routes, navigation entry if it renders a page (none planned: actions only), locales.

- [ ] Tests: flags (shown, hidden with results, hidden when dismissed), inbox items (probable shown, sure not, dismissed gone, committed row gone), the three actions (request specs, the crawl queued with `fin_event_id`), the listing turning `crawled`. Full suite alone; CHANGELOG 0.20.33; commit.

## E3 (0.20.34): automatic crawl, after-crawl comparison

### Task 6: automatic crawl

- `SourceCrawlJob::AUTO_KINDS` gains `ficr` and `goandswim`, accepted only with `auto_external_crawl` on (the calendar keeps `auto_calendar`); `SeasonBoard::Scheduler.external_crawl!(listing:, row:)` keys the activity by the row (`fin_event_id`), so `CrawlBudget` counts it; `ExternalWatch::CrawlPlanner` (end of each automatic run) queues at most `CrawlBudget.remaining` crawls of sure, `new` listings of past meetings without results anywhere, one per row.
- [ ] Tests: refused with the switch off (also a job queued before the switch went off), budget respected, no second crawl for a row with a busy or done crawl, boundary pins.

### Task 7: W7 comparison and ship

- After a linked provider crawl ends done, when the row has a PDF LT4, `PdfResults::CrawlComparison` runs and its report is written next to the crawl (`<crawl base>.compare.txt` under `results.new/<season>/`, moved with the crawl); the Step 1 source card links it.
- [ ] Tests; docs; CHANGELOG 0.20.34; full suite alone; commit; final review of E1-E3.

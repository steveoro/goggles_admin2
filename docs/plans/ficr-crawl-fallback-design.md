# A results crawl as a fallback for the result PDF (FICR, maybe Go&Swim): design

Status: **approved by the operator** (2026-12-19): providers FICR and Go&Swim, with a `goandswim` profile first (question 1, option b); the other three questions as proposed (see "Operator answers"). Written while the operator was away, revised the same day after the builder check (which found that the meetings of season 262 stuck behind their PDF were Go&Swim, not FICR). Backlog items K1-K6 (`docs/plans/results-sources-backlog.md`, "1. FICR crawler as a reliable fallback"). Size: a project of five deliveries; plan in `docs/plans/crawl-fallback-plan.md`. D1 (K3, K2 and K4 written down, the K1 spike) done in 0.20.27; D2 (K1 and K5 for FICR) in 0.20.28; D3 (the `goandswim` profile, K5 for Go&Swim) in 0.20.29; D4 (K6 first half: the link) in 0.20.30; D5 (K6 second half: the rule) in 0.20.31 — the design is done.

## Intent

The operator decision stays: the result PDF is the source of truth. The aim is a results crawl close enough to the PDF to stand in for it when the PDF is missing, matches no layout profile, or its reading fails, so a meeting is never stuck behind its PDF, and so the operator always sees which source a meeting was imported from and why.

It already happens by hand, but not with FICR. In season 262 the three meetings with no PDF reading were committed from their **Go&Swim** crawls: 23° Trofeo De Akker and 14° Trofeo Coopernuoto (their PDFs, "Elaborato da GoAndSwim", match no profile: there is no Go&Swim profile) and 22° Trofeo Città di Riccione (no PDF). Every FICR PDF of the season is read by the `ficr` profile. Nothing chose those crawls on purpose, and nothing on the pages says the PDF was passed over.

## What the measurements show (2026-12-19)

Season 262 results sources on disk: 43 FIN crawls, 6 FICR crawls (the five below and Coppa FIN Calabria), 3 Go&Swim crawls (the three above).

`rake pdf_results:compare_crawl` (0.20.26) on the five FICR meetings of season 262 with both a PDF and a FICR crawl (Verolanuova, Saronno, Sporting, Solidarietà, Indoor; each PDF read again with the current code):

| Field | Result over the pairs |
|---|---|
| Rows | PDF 3,077 / crawl 3,072 / paired 3,071; 6 rows only in the PDF, 1 only in the crawl (K1) |
| Relays | 120 / 120 paired, relay times equal; the FICR crawl has no relay members |
| Time | 2,947 of 2,949 equal; the 2 are FICR site errors (Sporting 400 SL: crawl 6'41.48 and 31'15.98, PDF 6'16.29 and 5'25.31) |
| Team, DSQ, laps | teams all equal; DSQ 1 difference (Solidarietà, RISI: DSQ in the PDF only); 5,254 laps equal |
| Category | 638 of 3,071 differ (21%), every one the same cause: the crawl's band is one band younger (or U20 where the PDF prints M20) — FICR groups by the age at 2026, not at the year the season ends (K3) |
| Rank | most differ: the crawl's `Pos` is not the PDF's category rank (K2) |
| Event gender | individual events are `X` in the crawl, one per gender in the PDF; each result's own gender is equal wherever the PDF prints one (K4) |
| Names | the crawl has the whole name where the FICR PDF cuts it (49 at Saronno, 76 at Verolanuova): the crawl is the better side |

The rows only on one side: SICA Anna Maria (Indoor 1500 SL, in the PDF and in no subcategory answer), LANDANESI Mattia and RITARDO Veronica (Verolanuova), CAPITANO Adele (Sporting), DAMIANI Valeria ×2 (Solidarietà); MERCATI Gherardo only in the crawl (Verolanuova 200 DO).

In the DB, the eight FICR and Go&Swim meetings of season 262 (6,466 individual results) hold no category outside the swimmer's age at 2027, but for the FICR ones only because each was re-imported afterwards from its FIN crawl or its PDF: the committed FICR crawl files still hold FICR's bands (Sporting 115, Saronno 289, Solidarietà 82, Verolanuova 142 rows one band younger), and Phase 5 keeps a printed category that is a season code, so **a FICR crawl committed by itself stores the wrong band** (one swimmer checked: SANFELICI Monica, 1962, M60 in the crawl, M65 in the DB after the PDF re-import). The three Go&Swim crawls already carry the right band (0 of 3,397 rows off; the Go&Swim site groups by the FIN rule) and hold their relay swimmers. The Go&Swim crawls cannot be measured against their PDFs until a profile reads them.

## What the code does today

The FICR crawler (`crawler/server/ficr-crawler.js`, `ficr-api-client.js`, API `apinuoto.ficr.it/NUO`):

- calls the meeting header, the gender groups (`categorie`), each group's events (`gare`), each event's subcategories (`sottocategorie`) and one `result` call per subcategory; the summary call (`'*'`) only for relays that came back empty; then one `atleta` call per athlete for the laps. No paging or caps; 3 attempts per call, and any failure restarts the whole crawl with the browser loader;
- takes a row's category from the FICR subcategory it asked for (no age computed); `ranking` = the row's `Pos`; the event gender from the group (`X` for a mixed group), the swimmer's from the row's `Sex`;
- keeps one row per swimmer and category (a swimmer under two subcategories that normalise to two categories is kept twice); an athlete history row with no match is added with a raw category such as `AAF`; relays get no members and no laps;
- silent empties: an individual event whose subcategory calls all return nothing gets no summary fallback and no warning; `crawlerWarnings` is written but never read by the app;
- `heat_position` is set to the heat number (a bug); `api.js` starts the FICR `crawler.run()` without a `catch` (a failed FICR crawl can take the Node server down);
- is started only from the Sources crawler tab, with a pasted `nuoto.ficr.it` URL (`Sources::CrawlKinds`; `/pull_results_ficr` takes `season_id` and `meeting_url`); no board action crawls FICR.

Data-Fix and the board (`app/services/data_fix/**`, `app/services/season_board/**`, `app/strategies/import/**`):

- no choice between a PDF and a crawl: Data-Fix reads the file it is given; "the PDF wins" is written only in the docs. On the board a row takes the newer file (`SeasonBoard::DiskIndex::Entry#results_source`), a prepared source before it (`PipelineIndex`, `review_source`); the automatic PDF extraction is skipped whenever a crawl with results exists (`RowRules :results_on_disk`) and is opt-in anyway (`auto_pdf_extract`, off by default), so **an unread PDF is the common case**;
- a FICR or Go&Swim crawl is never linked to its FIN calendar row (`FINEventId` reads only federnuoto URLs): it is an unmatched source, prepared by the operator's click. Once a row has a results source, the board stops re-crawling its FIN page (`ResultsCheck.eligible?`), which is where its result PDF is downloaded; and `auto_prepare` (on by default) prepares any linked source;
- ranks: `Phase5Steps::ProgramRanks` recomputes every program by the FIN rule (category and gender), unless `RankGuard` keeps the printed ranks;
- categories: a printed category that is a valid season code is kept; `CategoryRecomputer` rewrites them from the year of birth (reference year: the season's end year for FIN Master seasons, `CategoryComputer`) only when some code is not a season code (the FICR crawl's `U20` / `UNF`) or on the operator's Step 1 recompute;
- gender: an individual `X` event becomes one event with one program per category and gender, the gender taken from each result: the split already happens;
- relays without members cannot get a category from their swimmers (`Import::RelayCategory`); a summary relay without a category blocks Phase 5.

So K2 and K4 need no import change, K3 needs one explicit rule, K1 is a crawler fix, and K6 is mostly new: a link, a rule and a line on the page.

## Goals

- **K1.** The FICR crawl holds every swim the PDF holds: the 7 one-side rows explained and fixed in the crawler, no silent empty event, the crawler bugs above fixed.
- **K3.** A FICR crawl's individual categories are always computed from the year of birth by Data-Fix's rule, never taken from FICR's grouping; FICR's value kept in `source_category`.
- **K2, K4.** Written down as done by Data-Fix (ranks recomputed, `X` events split per gender), and measured as such.
- **K5.** A parity measure per provider: recorded payloads of the reference meetings replayed by the crawler tests, and `compare_crawl` comparing what Data-Fix would store (categories and ranks as Data-Fix computes them). Acceptance: no row on one side only, and differences only in fields the PDF does not print or prints cut (names).
- **K6.** One source rule for the rows it covers, applied the same way by the board and by Data-Fix: the PDF reading when it is good; else the provider's crawl of the same meeting when the provider passes K5. The board row, Step 1 and the commit summary say which source and why.

## Non-goals

- Merging the PDF and the crawl into one source (rows, laps or whole names from the crawl into a PDF reading). Each import has one source.
- Changing how rows with a FIN results crawl choose their source (the rule leaves them as they are).
- A FICR or Go&Swim archive watcher (W1-W7, G1-G4) or automatic provider crawls: the crawl is still started by the operator (the watchers can start it later).
- Re-importing the meetings already committed from a crawl.

## Anti-goals

- A crawl used where a good PDF reading exists.
- A fallback the operator cannot see: every import says its source and why.
- A linked crawl prepared by `auto_prepare` before the operator turned the fallback on.
- A crawl change that alters a crawl already committed without the operator re-crawling it.
- Crawler tests that call the provider's site (recorded payloads only).

## Approaches (for K6, where the choice is made)

1. **A source rule on the board, shown in Data-Fix (recommended).** The provider crawl is linked to its calendar row (below); one `DataFix::SourceChoice` decides for the rows it covers, the board and the planner use it instead of "the newer file", and Data-Fix writes the choice and its reason into Phase 1 `_meta`, shown in Step 1 and on the commit summary. Automatic prepares keep their switches; the commit stays the operator's click. It fits how meetings already flow (board → prepare → review → commit).
2. **Only a card in Data-Fix.** No link and no rule: when the operator opens a provider crawl and a PDF of the same date exists with a failed reading, Step 1 shows "the PDF reading failed (no profile): this crawl stands in for it". Cheap, but the board keeps taking the newer file, the PDF extraction stays skipped whenever a crawl exists, and the meetings stay unmatched.
3. **Per-field merge.** Take each field from the better side. Rejected: two sources per import, no single file to re-import from, and the correction gate would not know what it compares.

Next to these, for the Go&Swim meetings of 262 there is a cheaper road that keeps the PDF the source: a `goandswim` layout profile (drafted on the existing profile review page from the Coopernuoto and De Akker PDFs). It would read those PDFs and give Go&Swim the reference pairs K5 needs; it does nothing for a meeting with no PDF (Riccione).

## Design

### K1. Every swim in the FICR crawl

- First step, a spike on the 7 rows: replay their meetings through the API client with the calls logged (header, groups, events, subcategories, result calls, `'*'`), and find where each row is lost or added: a subcategory never listed, a result call answering empty, the first-row-wins key, a swimmer printed twice in the PDF (SICA; the spike: not so, two overlapping bands of one event answer the same `Conc`), an athlete history row (MERCATI).
- **Spike findings (2026-12-19, 41 live calls).** Six of the seven rows have one cause: an event's subcategory list (`sottocategorie`) groups by the age in the year the season ends (2027 − year of birth, like the PDF), but the result call of a subcategory filters its rows by the age in the meeting's year (2026 − year of birth). A swimmer born in a band's boundary year is lost when the lower band is not listed (SICA 1952: `75M` answers no rows, `70F` and `'*'` have her; LANDANESI and RITARDO V. 1997, CAPITANO 1957, DAMIANI 1977 ×2), and crawled one band low when it is (305 rows over four crawls); the 13 athlete-history rows with a raw category are the same swimmers recovered by the history fallback. SICA is not printed twice in the PDF. MERCATI: the 200 DO lists overlapping bands (`80X` "80 - 99" and `85M`), both answer him with the same `Conc`, and the key "swimmer and category" keeps both. Relay members: no call gives them (relay rows have no names; the relay entry list has `Frazione: null`; athlete histories have no relay rows). Both suspected bugs confirmed (`heat_position` copies `Batteria`; the summary fallback runs only for relays and only when every subcategory call is empty). Also: result rows carry no `Pos`, and `sigla` (NP) is ignored. So the crawler fix below becomes: the event summary (`'*'`, one call per event) is the row set, one row per `Conc`; the subcategory answers only label rows; a row no subcategory labels gets no category (Data-Fix computes it, K3). Raw answers kept with the plan's ledger (`.superpowers/sdd/crawl-fallback-plan/k1-spike/`).
- Then, in the crawler: per individual event, compare the rows of the subcategory calls with one `'*'` summary call; take the summary rows that are missing (category left to Data-Fix, K3) and add a `crawlerWarnings` line for each; keep a swimmer once per event (not per category), whichever subcategory came first; an athlete history row never adds a result (laps only); `heat_position` from the row's position in its heat (or left empty); `api.js` catches a failed FICR run and writes it to the crawler status, as Go&Swim's does.
- Relay members: look in the API for them (the athlete history may list relay legs); if found, the crawl gives them as the Go&Swim crawler does.

### K3. Categories by Data-Fix's rule

- In `DataFix::SourceResolver`: a FICR crawl (`meetingURL` on `nuoto.ficr.it`) always goes through `CategoryRecomputer` for its individual results, whatever its codes, once: the file is marked (`_meta.category_rule = 'year_of_birth'`), so later requests skip it and an operator edit made afterwards stands. FICR's own code stays in each row's `source_category` (the crawler already writes it, e.g. `30F`). The rule is the one already used (`CategoryComputer`, season end year for FIN Master seasons).
- Go&Swim crawls keep their categories: measured right (above), no rule needed.
- Relays keep the category the crawler gives (`100-119`), as today.

### K2, K4. Done by Data-Fix

- No code: `ProgramRanks` recomputes the ranks per program, the `X` events are split per gender from each result. Documented in `docs/data_fix/PHASES.md` and in the crawler docs (`crawler/README.md`, `docs/crawler/`), so nobody "fixes" them in the crawler.

### K5. Parity

- A record script (`crawler/scripts/` or a mocha helper behind an env flag) saves every API answer of one meeting in the fixture format the tests already replay (`crawler/data/samples/ficr/ficr-brescia.json`: keyed by call, read through the `fetchImpl` option); one fixture per reference meeting, the expected LT4 stored next to it; the mocha test replays the payloads and compares the crawler's LT4 with the expected one. FICR reference meetings: Indoor, Verolanuova, Saronno, Sporting, Solidarietà (Gonzaga has no FICR crawl on disk: it was committed from its FIN crawl, so it needs a new FICR recording or drops out).
- `compare_crawl` gains `imported=1`: the crawl side with categories computed as K3 does and ranks as `ProgramRanks` does, so it measures what Data-Fix would store. The acceptance per provider: run on its reference meetings, 0 rows on one side only (or each one explained in the parity note), no time, team, DSQ, lap, category or rank difference not explained by the PDF (cut names, site errors listed by name).
- The providers that pass are recorded in a small list (`config/` or an ops setting), read by K6.

### K6. The source rule

- **Rows covered.** Only the board rows with no FIN results crawl: their results are a PDF reading and/or a provider crawl (FICR; Go&Swim if question 1 says so). A row with a FIN results crawl keeps today's behaviour.
- **Link.** The Sources crawler tab gains a calendar row picker for a provider crawl (the row's FIN event id is passed in the crawl request and written into the LT4 as `_meta.fin_event_id`; `SeasonBoard::DiskIndex` reads it as it reads a FIN `meetingURL`); an existing crawl without it is proposed for the row of the same date whose name matches, and the operator confirms once (written into the file as an operator edit). No new board action (the watchers W / G can start provider crawls later). The link ships behind the fallback's switch: with the switch off a linked crawl is shown on its row but not prepared by `auto_prepare`.
- **Rule** (`DataFix::SourceChoice`, one place), with a reason code each time:
  - a PDF reading that is `ok` with no validation errors → the PDF (`pdf_ok`);
  - a PDF that is not read yet → nothing is prepared; the row and the Step 1 card offer "Read the PDF" and "Use the crawl" (`pdf_unread`);
  - a PDF reading `no_profile` or `failed`, or with errors (question 4), or no PDF → the linked crawl when its provider passed K5 (`pdf_no_profile`, `pdf_failed`, `pdf_errors`, `no_pdf`); when it did not, the crawl is offered, not chosen (`crawl_unverified`).
  `RowRules` lets the PDF extraction and the prepare run on these rows (`:results_on_disk` stops counting a provider crawl; `:row_state` admits `results_ready` for a linked crawl).
- **Seen.** Phase 1 `_meta.source_choice` (`{ source:, reason:, other: }`); Step 1 a card in the stepper next to `DataFix::PdfProfileOutdatedComponent` ("Imported from the FICR crawl: the PDF matches no layout profile"), the crawler's `crawlerWarnings` listed there; the board row a flag; the commit summary one line.
- **A PDF that turns good later.** Before the commit: the row switches to the PDF by itself, as `ResultsHandover` does for a manifest, unless a phase of the crawl was edited (then a flag and the card's "Switch to the PDF"). After the commit: the meeting is a re-import (correction gate and all), as today. While the row's source is a fallback, the board keeps re-checking its FIN page for the PDF at the usual cadence (inside `CrawlBudget`) until the commit.

## Order

1. K1 spike (the 7 rows) and K3 (one rule, no crawler change): K3 removes the 21% category difference from every later measure. K2, K4 docs go with it.
2. K5 parity for FICR: record the reference meetings, `compare_crawl imported=1`, the crawler fixes of K1 measured on them.
3. The `goandswim` profile (reads the 262 PDFs, gives the reference pairs), then K5 for Go&Swim.
4. K6, first half: the link (calendar row picker, name-match proposal, `_meta.fin_event_id` read by the board), behind the `auto_crawl_fallback` switch.
5. K6, second half: the rule (`DataFix::SourceChoice`), the planner, the Step 1 card, the board flag, the commit summary line, a PDF turning good later.

Each delivery: its own version, CHANGELOG, a fresh review, one fix pass, committed on `main` like the reader track.

## Operator answers (2026-12-19)

1. Providers: **(b)**, FICR and Go&Swim with one rule, the `goandswim` profile first.
2. Automatic prepare behind its own switch `auto_crawl_fallback`, off until the provider passes K5; an unread PDF never gives way by itself.
3. K1 looks for FICR relay members first; if the API has none, a FICR fallback imports its relays without swimmers (a health finding until a PDF arrives).
4. A PDF reading with validation errors gives way to the crawl when the provider passed K5; warnings never do.

The questions as they were put:

1. **Which providers?** In season 262 no FICR meeting needed the fallback (every FICR PDF is read); the three meetings stuck behind their PDF were Go&Swim. Options: (a) FICR only, as the backlog says: K6 is built for FICR PDFs that fail later; (b) FICR and Go&Swim: the same rule and card, a parity bar per provider, and a `goandswim` profile first so the Go&Swim PDFs are read and measured; (c) Go&Swim profile only for now, the fallback later. My pick: (b), the profile first — it applies your rule (the PDF is the source) to the real cases, and the fallback then covers both providers with one rule.
2. **Automatic or chosen?** Should the planner prepare the provider crawl by itself when the rule picks it (like a FIN crawl; commit still your click), or should the crawl only be offered and you pick it in Step 1? My pick: automatic prepare behind its own switch (`auto_crawl_fallback`, off until the provider passes K5); an unread PDF never gives way by itself (it is offered: "Read the PDF" / "Use the crawl").
3. **FICR relays without swimmers.** The FICR crawler gives no relay members or relay laps (Go&Swim's does). If the API has no members either, is a FICR fallback import with relays but no relay swimmers acceptable (a health finding "relays without swimmers" until a PDF arrives), or should relays be left out of a FICR crawl import? My pick: K1 looks for them first; if there are none, import the relays without swimmers.
4. **Which PDF readings are "not good"?** No profile and failed for sure. Should a reading with validation errors (status ok, errors in its report) also give way to the crawl, or only be shown next to it? My pick: errors give way when the provider passed K5; warnings never do.

## Calls made while writing (for the operator to check)

- K2 and K4 are left to Data-Fix (already done there), not added to the crawler: the crawler stays a copy of what the provider publishes.
- K3 goes in Data-Fix, not in the crawler: the crawler does not know the season's end year, and Data-Fix already has the rule.
- The measure of K5 is `compare_crawl` with what Data-Fix would store, not the raw crawl: raw ranks and categories would always differ.
- The rule covers only rows without a FIN results crawl: making it board-wide would change how every FIN meeting picks its source, a decision of its own.
- An unread PDF is never passed over automatically (it may be good); the row offers both.
- A PDF that turns good before the commit takes the row back by itself unless the crawl's phases were edited (the `ResultsHandover` pattern); the board keeps looking for the PDF until the commit, at its usual budget.
- Linking is done from the Sources crawler tab (row picker, name-match proposal), not a new board action; the watchers can add one later.
- The parity bar is per provider (all FICR meetings share one API), kept as a list.

## Left to the builder

- Fixture size and compression, and whether athlete histories are recorded whole or only for the swimmers of the reference events.
- The name match proposed for an unlinked crawl (date plus a normalised name, as `SeasonBoard::CalendarIndex` does for calendars).
- The exact reason codes and copy (it/en), and where the passed-providers list lives.

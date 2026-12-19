# Results crawl as a PDF fallback Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make a FICR or Go&Swim results crawl close enough to the result PDF to stand in for it when the PDF is missing or unread, and let the board and Data-Fix pick it by one visible rule; first delivery: a FICR crawl's individual categories always computed by Data-Fix's rule (K3), with K2 and K4 written down.

**Architecture:** D1 changes one place: `DataFix::SourceResolver#normalize_lt4_result_categories`, which already rewrites the categories of an LT4 working copy when one is not a season code, now also rewrites them once for every FICR crawl (`meetingURL` on `nuoto.ficr.it`, recognised by a new `Sources::CrawlKinds.provider_of`), through the same `DataFix::CategoryRecomputer`, which gains a `meta:` argument so the file is marked (`_meta.category_rule = 'year_of_birth'`) and never recomputed again. The later deliveries (D2 FICR parity and crawler fixes, D3 the `goandswim` profile and Go&Swim parity, D4 the link, D5 the source rule) are planned in detail when they start, each after its own diagnosis, and appended here.

**Tech Stack:** Rails 8.1 / Ruby 3.4, RSpec; Node + mocha for the crawler (D2 on).

**Spec:** `docs/plans/ficr-crawl-fallback-design.md` (approved 2026-12-19; evidence in `docs/plans/results-sources-backlog.md`, section 1).

## Global Constraints

- Every Ruby file starts with `# frozen_string_literal: true`.
- Specs never read or write the real `crawler/data` (temporary folders; a season folder is a temp dir named after the season id).
- Swimmer names in new specs come from FFaker (`FFaker::NameIT`); team names may be literal.
- Crawler tests never call a provider's site: recorded payloads only, through the crawler's `fetchImpl` option.
- One delivery = one version (`lib/version.rb`: D1 is `0.20.27`, `BUILD` the commit date), one CHANGELOG entry on top, one commit on `main` ending with the session's `Co-Authored-By` / `Claude-Session` lines; never `crawler/crawler-status.json`; the operator pushes.
- Targeted spec runs use `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3`; the full suite runs alone (the MySQL test DB is shared).
- A delivery touching the PDF reader (D3) runs `bin/rails pdf_results:regress seasons=242,252,262` before its commit and sums the diff up in the CHANGELOG.

## Review Focus

- A FICR crawl whose category the operator edited after the first recompute: the edit stands, the file is not recomputed again (test in Task 1).
- A FICR crawl whose categories are already right (a meeting in the season's second year): only the mark is written; the phases already built are not invalidated (test in Task 1).
- A FIN crawl, a Go&Swim crawl or a PDF reading whose codes are all season codes: untouched, as today (test in Task 1).
- A FICR relay (category printed as a band, no members): its category stays as printed (test in Task 1).
- A FICR swimmer without a year of birth: the row keeps the crawler's band, the skip is in the recompute stats, the file is still marked (test in Task 1).

---

## D1. A FICR crawl's categories by Data-Fix's rule (0.20.27)

### Task 1: The rule: `provider_of`, `CategoryRecomputer meta:`, the resolver

**Files:**
- Modify: `app/services/sources/crawl_kinds.rb`
- Modify: `app/services/data_fix/category_recomputer.rb`
- Modify: `app/services/data_fix/source_resolver.rb`
- Test: `spec/services/sources/crawl_kinds_spec.rb` (create), `spec/services/data_fix/category_recomputer_spec.rb`, `spec/services/data_fix/source_resolver_spec.rb`

**Interfaces:**
- Produces: `Sources::CrawlKinds.provider_of(url) -> 'fin_meeting' | 'microplus' | 'ficr' | 'goandswim' | nil` (the first of `URL_KINDS` whose `valid_url?` accepts the URL; D4 and D5 use it to name a crawl's provider); `DataFix::CategoryRecomputer.new(..., meta: nil)` (a Hash merged into the source's `_meta`; the file is written when a category changes or a key of `meta` is not already equal); `DataFix::SourceResolver::FICR_CATEGORY_RULE = { 'category_rule' => 'year_of_birth' }`.

- [ ] **Step 1: Write the failing tests**

```ruby
# crawl_kinds_spec
it 'names the provider of a crawl URL' do
  expect(described_class.provider_of('https://nuoto.ficr.it/#/NUO/tempi/X/2026/29/27/AAX/1')).to eq('ficr')
  expect(described_class.provider_of('https://risultati.goandswim.it/evento/5ce2d74fd05d4a659b511251caec6132')).to eq('goandswim')
  expect(described_class.provider_of("#{described_class::FIN_RESULTS_BASE_URL}150097:x.html")).to eq('fin_meeting')
  expect(described_class.provider_of('https://example.test/x')).to be_nil
  expect(described_class.provider_of(nil)).to be_nil
end

# category_recomputer_spec
it 'merges the given meta into _meta and writes the file even when no category changes'
  # compute_category stubbed to the printed code; meta: { 'category_rule' => 'year_of_birth' }
  # => result[:backup_path] present, result[:result_categories_changed] == 0, file _meta includes the mark
it 'writes nothing when the meta is already there and no category changes'
  # => result[:backup_path] nil, no *.orig*.json

# source_resolver_spec, new describe 'FICR crawl categories (K3)'
# folder: File.join(temp_dir, '262'); file '2026-11-08-ficr-meeting-lt4.json';
# meetingURL 'https://nuoto.ficr.it/#/NUO/tempi/X/2026/29/27/AAX/1', dates '2026-11-08';
# swimmer F|<FFaker last>|<FFaker first>|1962|TEAM A, category 'M60'; one 200DO result, category 'M60', source_category '60F';
# one relay event with a '100-119' result and no laps.
it 'rewrites the individual categories from the year of birth (season end year), once, keeping source_category'
  # => result and swimmer 'M65', source_category '60F', _meta.category_rule 'year_of_birth', one .orig.json;
  #    a second resolve leaves the file byte for byte and makes no second backup
it 'keeps a category the operator edited after the mark'
  # file already marked, result category set to 'M60' => untouched after resolve
it 'marks a FICR crawl whose categories are already right without invalidating its phases'
  # year 1997 => 'M30' printed and computed; phase 3..5 files written stamped => all still exist, _meta marked
it 'leaves the relay category as printed'
  # => relay result category '100-119'
it 'keeps the band of a swimmer without a year of birth and still marks the file'
it 'leaves a non-FICR crawl with season codes untouched'
  # same payload with a federnuoto meetingURL => file byte for byte, no backup
```

- [ ] **Step 2: Run them to see them fail**

Run: `OPS_DATABASE_URL=sqlite3:tmp/f6.sqlite3 bundle exec rspec spec/services/sources/crawl_kinds_spec.rb spec/services/data_fix/category_recomputer_spec.rb spec/services/data_fix/source_resolver_spec.rb`
Expected: FAIL (`provider_of` undefined, unknown keyword `meta`, categories left at 'M60').

- [ ] **Step 3: Implement**

- `provider_of`: `URL_KINDS.find { |kind| valid_url?(kind, url) }`.
- `CategoryRecomputer`: `meta:` kept; after `walk_results`, merge it into `source_data['_meta']` (a Hash, `{}` when absent); write when a category changed or the merge changed `_meta`.
- `SourceResolver#normalize_lt4_result_categories`: `ficr = ficr_crawl_to_mark?(data_hash)` (provider `ficr` and `_meta.category_rule` absent); go on when `ficr` or a code needs normalising; pass `meta: (FICR_CATEGORY_RULE if ficr)`; after a write, invalidate the parsed memo, and invalidate phases 3-5 only when `result_categories_changed + swimmer_categories_changed` is positive. Log line names the rule.

- [ ] **Step 4: Run them to see them pass**

Run: the Step 2 command, then `bundle exec rubocop` on the five files.
Expected: PASS, no offences.

### Task 2: Measure, docs, ship 0.20.27

**Files:**
- Modify: `docs/data_fix/PHASES.md` ("Source Category Recompute": the FICR rule; "Ranks" and Phase 4 relay/event notes: K2, K4 already done by Data-Fix)
- Modify: `crawler/README.md` (FICR section: categories and ranks are FICR's, Data-Fix recomputes them; `X` events split by Data-Fix)
- Modify: `docs/plans/results-sources-backlog.md` (K2, K3, K4 status), `docs/plans/ficr-crawl-fallback-design.md` (D1 done), `CHANGELOG.md`, `lib/version.rb` (`PATCH` '27')

- [ ] **Step 1: Measure on the five FICR crawls**

Copy each FICR crawl of `results.done/262` (Verolanuova, Saronno, Sporting, Solidarietà, Indoor 1500) into a scratch `262/` folder, run `DataFix::CategoryRecomputer` with `meta: FICR_CATEGORY_RULE` on each copy (a runner script: never the resolver, which would write ops pipeline rows), then `bin/rails pdf_results:compare_crawl pdf=<PDF reading> crawl=<copy>`.
Expected: the category column drops from 638 different to 0 (or each one left named: a swimmer without a year of birth, a U25-type code); every other column as in the design's table.

- [ ] **Step 2: Docs, CHANGELOG, version**

CHANGELOG 0.20.27: what changes for the operator (a FICR crawl's individual categories are computed from the year of birth the first time Data-Fix opens it, FICR's code kept in `source_category`, a `.orig.json` backup, phases 3-5 rebuilt; Go&Swim measured right and left as is; ranks and mixed events already handled), the measure of Step 1.

- [ ] **Step 3: Full suite, then commit**

Run: `bundle exec rspec > <workspace>/d1-full.log 2>&1` (alone), read the tail.
Expected: 0 failures.
Commit the D1 files by path.

- [ ] **Step 4: Final review of D1** (fresh opus reviewer on the D1 range, one fix pass, ledger), as in the reader track.

---

## D2. FICR crawler fixes and FICR parity (0.20.28)

From the K1 spike (design, K1 "Spike findings"; raw answers in `.superpowers/sdd/crawl-fallback-plan/k1-spike/cache/`): FICR's subcategory list bands by the age in the year the season ends, its per-subcategory result filter by the age in the meeting's year, so boundary-year swimmers are lost or filed one band low; the event summary (`'*'`) has every row; overlapping bands return one competitor twice (same `Conc`); result rows carry no `Pos`; `sigla` holds the no-show marker; `heat_position` copies the heat. Relays: FICR gives neither members nor (any longer) per-category relay rows: unchanged here, a question for D5.

Rulings taken for D2 (ledgered): the mocha fixtures are small recorded worlds (one event each) built from the spike's answers, names replaced with FFaker NameIT names, not whole meetings (a whole meeting is ~1,000 calls and the fixes are per event); the parity measure is a live re-crawl of the five reference meetings into a scratch folder (never `results.new`), compared with `compare_crawl imported=1`; Gonzaga drops out (no FICR crawl); the passed-providers list is a constant (passing parity is a fact about the code, not an operator setting).

### Task 3: Recorded fixtures for the fixes

**Files:**
- Create: `crawler/data/samples/ficr/ficr-boundary.json` (Indoor 1500 SL: a swimmer only the summary returns, a no-show `NP` row, one athlete history), `crawler/data/samples/ficr/ficr-overlap.json` (Verolanuova 200 DO: one competitor returned by two overlapping subcategories, `80X` and `85M`)
- (The build script stays in the scratchpad: only the JSON fixtures are committed.)

- [ ] **Step 1:** From the cached answers, build each fixture in the `ficr-brescia.json` shape (`description`, `categories`, `events[cat]`, `subcategories["cat/event"]`, `results["cat/event/sub"]` with `'*'` for the summary, `athletes[id]`); keep one event; trim every answer consistently to the rows a test needs (≤ 8 per answer); fetch a missing answer live only if the trimmed world needs it (≤ 20 calls, 1 s apart); replace `Nome`/`Cognome` (rows, histories) with FFaker NameIT names, the same person keeping the same name across answers.
Expected: two fixtures under 20 KB each; `grep` for the real surnames of the spike (SICA, MERCATI) finds nothing.

### Task 4: The crawler fixes

**Files:**
- Modify: `crawler/server/ficr-crawler.js`, `crawler/server/api.js`
- Test: `crawler/test/ficr-crawler.test.js` (extend the `fixtureFetch` helper to take a fixture and to answer `'*'`)

**Interfaces:**
- Produces (LT4 of an individual event): one result per competitor (`source_competitor_id` = `Conc`) from the event summary; `category` / `source_category` from the first subcategory whose answer holds that `Conc`, else `null` / `null`; `status` = the row's `sigla` when it is not `CL`; `heat_position` `null`; `ranking` `null` when the row has no `Pos`; laps from the athlete history row with the same `NumConc` (else the same swimmer) in that event; a history row never adds a result.

- [ ] **Step 1: Write the failing tests** (mocha, each on a fixture):
  - `'keeps a swimmer that only the event summary returns, with no category'` (boundary fixture: the row present, `category` and `source_category` null, one `crawlerWarnings` line naming the event and the count);
  - `'gives a no-show its marker'` (`status: 'NP'`, no time, not disqualified);
  - `'never copies the heat into heat_position'` (every individual and relay result: `heat_position` null, `heat` kept);
  - `'keeps one result per competitor when two subcategories return it'` (overlap fixture: one result, labelled by the first subcategory listed);
  - `'attaches the history laps to the result of the same competitor and adds no result'` (laps present on the row, `results.length` equal to the summary's rows);
  - the existing Brescia tests stay green, updated only where the old behaviour is the bug (heat_position, the "no position" warning).
- [ ] **Step 2:** `cd crawler && npx mocha test/ficr-crawler.test.js` — Expected: the new tests FAIL for the missing behaviour.
- [ ] **Step 3: Implement** in `crawlFromApi`: per individual event, one `'*'` call is the row set; the subcategory calls (unchanged list) only label rows by `Conc`; relays keep today's path (summary only when every subcategory answer is empty) with `heat_position` null; drop the per-event "no position" warning (Data-Fix recomputes ranks: `docs/data_fix/PHASES.md`); `mergeAthlete` matches by `NumConc`, then swimmer, and warns instead of adding. `api.js`: `crawler.run().catch(...)` as for Go&Swim.
- [ ] **Step 4:** `cd crawler && npm test` — Expected: all green.

### Task 5: Data-Fix fills a blank FICR category; `compare_crawl imported=1`

**Files:**
- Modify: `app/services/data_fix/category_recomputer.rb` (`fill_blank:`), `app/services/data_fix/source_resolver.rb` (passes it with the FICR mark)
- Create: `app/strategies/pdf_results/crawl_comparison/imported.rb`
- Modify: `lib/tasks/pdf_results.rake` (`compare_crawl`: `imported=1`, `season=` when the crawl path has no season folder)
- Test: `spec/services/data_fix/category_recomputer_spec.rb`, `spec/services/data_fix/source_resolver_spec.rb`, `spec/strategies/pdf_results/crawl_comparison_spec.rb`

**Interfaces:**
- Produces: `DataFix::CategoryRecomputer.new(..., fill_blank: false)` (when true, an individual result with no category gets the computed one); `PdfResults::CrawlComparison::Imported.call(crawl_hash, season:) -> Hash` (a copy: individual categories as `normalize_lt4_result_categories` would write them for a FICR crawl, ranks per event, category and gender by `Recompute::CompetitionRanking`, disqualified / out-of-race / no-show rows rank 0).

- [ ] **Step 1: Write the failing tests:** `'fills a blank individual category when asked'` (and leaves it blank when not); resolver: `'fills the blank categories of a FICR crawl'`; `Imported`: `'computes the categories and ranks Data-Fix would store'` (two swimmers of one band and gender, times 31.00 / 30.50 => ranks 2 / 1; a no-show => 0; a 1962 swimmer in season 262 => M65).
- [ ] **Step 2:** run them — Expected: FAIL.
- [ ] **Step 3:** implement; `imported=1` prints "Crawl side: as Data-Fix would store it" above the report.
- [ ] **Step 4:** run them, rubocop — Expected: PASS.

### Task 6: Measure on the five reference meetings, ship 0.20.28

- [ ] **Step 1:** Re-crawl Verolanuova, Saronno, Sporting, Solidarietà and the Indoor 1500 live with the fixed crawler through a scratch script calling `crawlFromApi` (never `run()`: it writes into `results.new`), `requestDelayMs` 100, output in the scratchpad; then `bin/rails pdf_results:compare_crawl pdf=<PDF> crawl=<new crawl> imported=1 season=262` for each.
Expected: 0 rows on one side only (the 7 of the design gone), category and rank differences 0 or each one explained, time differences only the two FICR site errors, laps equal.
- [ ] **Step 2:** If FICR passes: `DataFix::CrawlParity::PASSED_PROVIDERS = %w[ficr]` (new `app/services/data_fix/crawl_parity.rb`, read by D5) and `docs/crawler/ficr_parity.md` (the five meetings, the table, the explained differences, how to re-run). If not: the note says what fails, nothing passes, D5 offers the FICR crawl without choosing it.
- [ ] **Step 3:** Docs (`crawler/README.md` FICR section: the known issue becomes the fix; `docs/plans/results-sources-backlog.md` K1, K5), CHANGELOG 0.20.28, `lib/version.rb` PATCH '28'; `cd crawler && npm test`; full suite alone; commit by path.
- [ ] **Step 4:** Final review of D2 (fresh opus reviewer), one fix pass, ledger.

## D3 (0.20.29): the `goandswim` profile and Go&Swim parity (K5 for Go&Swim)

Found on the two PDFs (De Akker, 50 m pool, 183 pages; Coopernuoto, 25 m pool, 235 pages; "Elaborato da GoAndSwim"; one page per event, category and gender): the deterministic draft reads 1,221 records of Coopernuoto but misses what follows, each a small reader change (generic, checked by `pdf_results:regress`) or a profile key:

- the event title is printed after a lone "." (". 50 STILE LIBERO MASTER 80 FEMMINILE - Serie"): `Titles.event` reads the title without it;
- the category is printed in the title ("MASTER 80", relays "100-119"): a `sections.category` pattern also matches a title line, which then sets both;
- unranked rows ("Non part", "Squalif" in the ARRIVO column, the reason "- Falsa partenza" below) have no rank: they must start a record; "Squalif" is not a known status yet;
- laps: the header prints a 50 m grid of lap labels, but an 800 m in a 50 m pool prints its laps every 100 m (seven cumulative times, the crawl agrees), a 400 m in a 25 m pool every 50 m: the printed laps divide the distance evenly (profile key `header.lap_spacing: even`);
- relays (Coopernuoto only): a relay row, then the four swimmers marked "~", the first one's leg time wrapped in brackets over two lines, the years one line lower. Read the relay row (team, band, time, laps) in this delivery; the swimmer rows if the reader can take them without a new rule, else ruled and left to a later delivery.

### Task 7: Reader changes for the Go&Swim layout

**Files:** `app/strategies/pdf_results/titles.rb`, `tokens.rb`, `record_reader/page_walker.rb` (title + category), `record_reader/laps.rb` + `record_builder.rb` (even spacing), `profile/schema.rb` + `profile.rb` (`header.lap_spacing`), their specs; `docs/pdf_processing/result_extraction.md`.

- [ ] **Step 1: failing specs:** `Titles.event('. 50 STILE LIBERO MASTER 80 FEMMINILE - Serie')` gives `50SL`/`F`; `Tokens.status('Squalif')` is `'DSQ'`; a page walker spec where a title line matching the category pattern sets the event and the category; a laps spec where seven cumulative times of an 800 m with `even` get 100..700 m whatever their bands; the schema accepts `lap_spacing: even` and refuses another value.
- [ ] **Step 2:** run them — Expected: FAIL. **Step 3:** implement. **Step 4:** run them — Expected: PASS; `rake pdf_results:regress` — Expected: no PDF changes (no other profile prints a lone "." title, "Squalif", or uses the new key).

### Task 8: The `goandswim` profile

**Files:** `app/strategies/pdf_results/profiles/goandswim.yml` (version 1), a TSV page fixture per layout (individual with laps, unranked rows, relay) through `rake pdf_results:fixture` with FFaker names, an extraction spec on them.

- [ ] **Step 1:** draft (`PdfResults::ProfileDraft`), then edit: detect by the footer, header labels (`ATLETA` name, `ANNO` year, `ARRIVO` timing, `SOCIETA` team stacked, `PUNTI` score), the title with the category, anchors for unranked rows, `lap_spacing: even`, the relay block.
- [ ] **Step 2:** `rake pdf_results:extract ... out=<scratch>` on both PDFs — Expected: anchors equal records, coverage ≥ 98% per page, no error; then the specs on the fixtures.

### Task 9: Measure and ship 0.20.29

- [ ] **Step 1:** `compare_crawl imported=1` of each PDF against its Go&Swim crawl (`results.done/262`) — Expected: no row on one side only, every other difference explained.
- [ ] **Step 2:** `docs/crawler/goandswim_parity.md`; `DataFix::CrawlParity::PASSED['goandswim']` with the kinds that passed; `pdf_results:regress`; CHANGELOG 0.20.29, `lib/version.rb` PATCH '29'; full suite alone; commit by path.
- [ ] **Step 3:** Final review of D3 (fresh opus reviewer), one fix pass, ledger.

## D4 (0.20.30): the link (K6, first half)

Status: done in 0.20.30. Changed while building: a link leaves steps 1 and 3 stale (Phase 1 reads the id: the meeting of the FIN event, the calendar code; Phase 3 binds the swimmers to that meeting's roster; final-review fix) and rebases the others; the proposals read the `*-lt4.json` files of the season folder head-only instead of a full disk index.

Diagnosis (2026-12-19, code map of the crawler tab, the crawl request, the Node crawlers, `SeasonBoard::DiskIndex` / `SourceProbe`, `RowRules`, `DataFix::Automation`, the planner): no provider crawl writes `_meta` today; `SourceProbe` takes the FIN id from `meetingURL` / `manifestURL` only (head/tail regex for files over 1 MB and every `results.done` file), so a provider crawl is an unmatched source; `CalendarIndex` never compares names (date + place), so the name match is new; six Data-Fix readers of the FIN id read only `meetingURL`; `Entry#results_source` is the newest source by mtime; `RowRules.results_on_disk?` counts any results file; a re-crawl overwrites the LT4; `hand_over_results` is a second automatic path besides `prepare_request`.

Rulings for D4 (the spec is silent or the map showed a conflict):
- A linked provider crawl never stops the PDF path: `RowRules` and `ResultsCheck` do not count it as results on disk, and `Entry#results_source` takes it only when the entry has no other results source (a FIN crawl or a PDF LT4 always wins). D5 refines this into `DataFix::SourceChoice`.
- The id lives in the LT4 as `_meta.fin_event_id`, written by the crawler when the request carries it, by the link action otherwise; a re-crawl without an id keeps the id of the file it replaces.
- Every Data-Fix reader of a source's FIN id goes through one helper, `FINEventId.of_source(data)` (`meetingURL`, `manifestURL`, then `_meta.fin_event_id`).
- `auto_crawl_fallback` is an opt-in switch (`OPT_IN`, off unless stored true): with it off the planner skips a row whose results source is a provider crawl (`:crawl_fallback_off`) in `prepare_request` and in `hand_over_results`; `DataFixPrepareJob` refuses an automatic prepare of a provider crawl with it off.
- The name match proposes the board row of the season whose dates contain the crawl's first date and whose normalised name shares the most words with the crawl's (`CalendarIndex.normalize_place` as the normaliser, stop words dropped), only when exactly one row is best; the operator confirms on the crawler tab.

### Task 10: The crawl request carries the FIN event id

Files: `crawler/server/api.js`, `crawler/server/ficr-crawler.js`, `crawler/server/goandswim-crawler.js`, `crawler/test/*`; `app/services/sources/crawl_request.rb`, `app/jobs/source_crawl_job.rb`, `app/services/crawler_client.rb`, their specs.
- Node: `pull_results_ficr` / `pull_results_goandswim` read `fin_event_id` (digits only, else ignored) into the crawler `options`; `createOutput` writes `_meta: { fin_event_id }` first when given; `writeOutput` keeps the `_meta.fin_event_id` of the file it replaces when none is given. Tests: both crawlers, with and without the id, and the carry-over.
- Ruby: `CrawlRequest` gains `fin_event_id` (FICR and Go&Swim kinds only; digits only), passed through `to_job_args`, the job and `CrawlerClient#pull_ficr` / `#pull_goandswim`. Specs: crawl_request, crawler_client, the job.

### Task 11: The board and Data-Fix read the link

Files: `app/strategies/fin_event_id.rb`, `app/services/season_board/source_probe.rb`, `disk_index/source.rb`, `disk_index/entry.rb`, `pdf_extract_planner/row_rules.rb`, `results_check.rb`, the six readers (`DataFix::Pipeline#source_fin_event_id`, `CommitRunner#source_fin_event_id`, `Phase1Solver`, `Verdicts::Phase1`, `CommitPreflight`, `Committers::Calendar#fin_event_id_for`).
- `FINEventId.of_source(data)`; `SourceProbe` reads `_meta.fin_event_id` in the full parse and in the head and tail regex, and records `provider` (`Sources::CrawlKinds.provider_of(meetingURL)`); `Source#provider?`.
- Tests: probe (linked FICR crawl small and over 1 MB, an unlinked one still unmatched), disk index (a linked crawl on its row; with a FIN crawl or a PDF LT4 on the same row the other source wins), row rules and results check (a linked crawl does not count as results on disk), the helper, one reader spec per reader that has one.

### Task 12: The `auto_crawl_fallback` switch

Files: `app/services/data_fix/automation.rb`, `config/locales/pipeline_automation.{en,it}.yml`, `app/controllers/automation_controller.rb` (doc), `app/services/season_board/pipeline_planner.rb`, `app/jobs/data_fix_prepare_job.rb`, specs (`automation_spec`, `automation_controller_spec`, `dashboard_controller_spec`, `automation_boundary_spec`, `pipeline_planner_spec`, the job spec).
- Tests: the switch is off by default and listed; the planner skips a linked provider crawl with it off (both paths) and prepares it with it on; a FIN row is untouched either way.

### Task 13: The picker and the name match

Files: `app/views/sources/crawler/show.html.haml` (a row select on the FICR and Go&Swim cards: the board rows of the season with a FIN id, from `SeasonBoard::Snapshot`), new `Sources::CrawlLink` (`proposals(season)`: the unlinked provider crawls of `results.new/<season>` with the proposed row; `link!(path:, fin_event_id:, user:)`: refuses a leased source, writes `_meta.fin_event_id` and `_meta.fin_event_link = { at, user_id }` atomically, rebases the built phases, invalidates the snapshot, records the ops event `crawl.linked`), a controller action (`POST sources/crawl_links`), the proposals list on the crawler tab, i18n en/it, `Shell::Navigation` if a page is added.
- Tests: the proposal (one best row, a tie proposes nothing, another date proposes nothing), `link!` (written, phases rebased not stale, leased refused, not a provider crawl refused), the request spec (link, the select posts the id).

### Task 14: Measure and ship 0.20.30

- Proposals for the provider crawls on disk (seasons 252, 262), read-only, reported in the ledger; docs: `docs/season_board.md` (linked provider crawls), `crawler/README.md` (`fin_event_id`), `docs/plans/results-sources-backlog.md`, the design status; CHANGELOG 0.20.30, `lib/version.rb`; full suite alone, crawler `npm test`; commit.

## D5 (0.20.31): the rule (K6, second half)

Diagnosis (2026-12-19, code map, read-only): no board build indexes the result PDFs (the PDF → row map exists only inside `PdfExtractPlanner#evaluate`, through `PdfResults::SourceLink`, which re-reads the ledger and may parse a crawled JSON per PDF); a reading's outcome and its validation error count live only in the ops snapshot `pdf_scan:<sha1>` (`PdfResults::ScanState`, `report['errors']`), never in the LT4; the passed providers are already listed (`DataFix::CrawlParity::PASSED`, FICR individual only, Go&Swim individual and relay); the source to prepare is `Entry#results_source.review_path` (`StateResolver#rule_results_ready`), and `PipelineIndex.active_source` reads the entry before the row is built, so the choice must sit on the `Entry` inside `Builder#build_row`; the board page renders `Snapshot::Row` (flags and `state_detail` only); `ResultsHandover` requires a result-free review and moves the review's LT4 away; Phase 1 `_meta` is outside the data digest (a new key never marks a step edited); `crawlerWarnings` is a top-level array of the crawl LT4 nobody reads yet; the commit summary (`DataFix::CommitSummary#to_h`) is stored in the commit report.

Rulings for D5:
- The rule covers only a board entry holding a linked provider crawl and no FIN results crawl; every other entry keeps today's pick.
- An outcome whose error count cannot be read (no ops DB, no report) counts as a good reading: the PDF stays the source (fail closed to the PDF, never to the crawl).
- "Not read yet" = a PDF of the row with no extraction outcome, a pending or refused one, or an outdated profile (`ProfileStaleness`); a legacy scan is not a reading.
- FICR passed for individual results only: its crawl stands in with its relays as the crawl gives them (members never, category when the site gave one); relays without a category are listed on the Step 1 card as not imported. Open question for the operator, kept in the backlog: import them from the PDF by hand, or as a mixed relay.
- A PDF turning good before the commit: the crawl's phase files move to `results.backup/<season>/handover-*` (the crawl LT4 itself stays, as the fallback), the PDF LT4 is then prepared; refused (flag `:pdf_turned_good`, card button "Switch to the PDF") when a crawl step holds edits.

### Task 15: `DataFix::SourceChoice` (pure rule)

Files: new `app/services/data_fix/source_choice.rb`, `spec/services/data_fix/source_choice_spec.rb`.
- `SourceChoice.call(readings:, crawl:)`: `readings` = the row's PDF readings (`Reading = Data(pdf_path, status, errors, lt4_path)`, status `:unread`, `:ok`, `:no_profile`, `:failed`), `crawl` = the linked provider crawl (`DiskIndex::Source`) or nil → nil without a crawl; else `Choice = Data(source, reason, pdf_path, crawl_path)`, `source` `:pdf` / `:crawl` / `:none`, reason `pdf_ok`, `pdf_unread`, `pdf_no_profile`, `pdf_failed`, `pdf_errors`, `no_pdf`, `crawl_unverified` (`CrawlParity.passed?(provider, kind: :individual)`); `#to_meta` (String keys) for Phase 1.
- Tests: one per reason, the precedence (one good reading among bad ones wins; unread before bad), unknown errors as ok.

### Task 16: The PDF readings of the board and the choice on the entry

Files: new `app/services/season_board/pdf_readings.rb` (per season: ledger read once, name or alias → FIN id; `SourceLink` only for a PDF missing from the ledger; `ScanState` per PDF; built lazily, only for the FIN ids of entries holding a provider crawl), `disk_index/entry.rb` (`source_choice` writer; `results_source` follows the choice: `:pdf` → the PDF LT4 source, `:crawl` → the crawl, `:none` → the crawl, so the row stays Results ready, the planner skipping it), `builder.rb` (sets it before `for_entry`), `snapshot.rb` (`FORMAT_VERSION` 9; the fingerprint also covers `pdfs/<season>` names and mtimes), `pdf_extract_planner/row_rules.rb` (`crawl_fallback?` keeps its meaning).
- Tests: builder rows for each source (PDF ok wins, PDF with errors gives way to a passed provider, unread PDF keeps the crawl as results source with the choice `:none`), a FIN crawl entry untouched, the fingerprint changing with a new PDF.

### Task 17: Planner and job follow the rule

Files: `pipeline_planner.rb` (`prepare_request`: skip `:pdf_unread` / `:crawl_unverified` when the choice is `:none`, after the `crawl_fallback_off` line), `data_fix_prepare_job.rb` (an automatic prepare of a crawl whose row's choice is not `:crawl` is refused), `automation_boundary_spec.rb`, `pipeline_planner_spec.rb`, the job spec, i18n reasons en/it.

### Task 18: Seen: Phase 1, Step 1, commit summary

Files: `phase1_solver.rb` or `Pipeline` (Phase 1 `_meta.source_choice` for a crawl or PDF source of a covered row), new `DataFix::SourceChoiceComponent` (rendered by the stepper next to `PdfProfileOutdatedComponent`: source and reason, "Read the PDF" for an unread one, the crawl's `crawlerWarnings`, the relays not imported), `CommitSummary` (`source_choice` in `to_h`, one line in `_overview`), i18n en/it, component and request specs.

### Task 19: Board flag and a PDF turning good

Files: `row_flags.rb` (`:crawl_fallback` with the reason in its tooltip, `:pdf_turned_good`), `row_component.rb`, `season_board.{en,it}.yml`, `results_handover.rb` (candidate `:pdf_good`: the crawl's phases move away, the crawl stays; refused with edits unless forced), the planner's `hand_over_results`, specs (`row_flags_spec` pin, `results_handover_spec`, `pipeline_planner_spec`).

### Task 20: Measure and ship 0.20.31

Status: done in 0.20.31. The measure over season 262 (read-only, 2026-12-19): 123 rows built in 0.4 s, no row covered (every provider crawl of the season is committed, in `results.done`); the 10 PDFs left in `pdfs/262`: 2 read well, 8 never extracted. Changed while building: an LT4 on disk without an extraction state (written by `rake pdf_results:extract`, which records none) counts as a reading of unknown errors, so the PDF stays first; the job's backstop and Phase 1 share `DataFix::SourceChoiceLookup`; three static board flags instead of the reason on the snapshot rows.

- The rule over season 262 (read-only): every row with a linked crawl, its choice and reason; docs (`docs/season_board.md`, `docs/data_fix/PHASES.md`, the design status, the backlog), CHANGELOG 0.20.31, `lib/version.rb`; full suite alone; commit.

## Later deliveries (planned when they start)


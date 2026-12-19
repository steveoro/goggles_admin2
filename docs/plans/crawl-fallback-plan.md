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

## Later deliveries (planned when they start)

- **D4 (0.20.30). The link (K6, first half).** Calendar row picker for a provider crawl on the Sources crawler tab (`_meta.fin_event_id` in the crawl request and the LT4), `SeasonBoard::DiskIndex` reading it, the name-match proposal for an unlinked crawl, the `auto_crawl_fallback` switch (off) gating `auto_prepare` for linked provider crawls.
- **D5 (0.20.31). The rule (K6, second half).** `DataFix::SourceChoice` with its reason codes, `RowRules` and the planner, Phase 1 `_meta.source_choice`, the Step 1 card, the board flag, the commit summary line, a PDF turning good before the commit.

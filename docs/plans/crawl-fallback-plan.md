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

## Later deliveries (planned when they start)

- **D2 (0.20.28). FICR parity and crawler fixes (K1, K5 for FICR).** Planned from the K1 spike's findings (the 7 one-side rows, relay members, the two crawler bugs). Expected tasks: the crawler fixes with mocha tests on recorded payloads; a record script and one fixture per reference meeting (Indoor, Verolanuova, Saronno, Sporting, Solidarietà) with the expected LT4; `compare_crawl imported=1` (categories as D1's rule, ranks as `ProgramRanks`); the parity note and the passed-providers list.
- **D3 (0.20.29). The `goandswim` profile and Go&Swim parity (K5 for Go&Swim).** A layout profile drafted from the Coopernuoto and De Akker PDFs on the profile review page, read with `pdf_results:regress`; `compare_crawl imported=1` on the two pairs; Go&Swim added to the passed-providers list if it passes.
- **D4 (0.20.30). The link (K6, first half).** Calendar row picker for a provider crawl on the Sources crawler tab (`_meta.fin_event_id` in the crawl request and the LT4), `SeasonBoard::DiskIndex` reading it, the name-match proposal for an unlinked crawl, the `auto_crawl_fallback` switch (off) gating `auto_prepare` for linked provider crawls.
- **D5 (0.20.31). The rule (K6, second half).** `DataFix::SourceChoice` with its reason codes, `RowRules` and the planner, Phase 1 `_meta.source_choice`, the Step 1 card, the board flag, the commit summary line, a PDF turning good before the commit.

# PDF reader track Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver the PDF reader track of the backlog one version at a time, starting with T1: `rake pdf_results:regress`, which reads every result PDF on disk and compares it with a stored baseline.

**Architecture:** T1 is a read-only tool. `PdfResults::Regress::Runner` lists the result PDFs of `pdfs/<season>/` and `pdfs.done/<season>/`, extracts each into a temporary folder through `PdfResults::Extraction` (a new `season_id:` override lets it read archived PDFs without changing a normal extraction), and turns each LT4 into a summary (`Regress::Summary`). `Regress::Baseline` stores the summaries under `tmp/pdf_regress/<season>.json`; `Regress::Diff` pairs the rows of a baseline summary and a current one; `Regress::Formatter` prints the report. The later deliveries (F4, F1, F2, F6 + F3, T2) are planned in detail when they start, each after its own diagnosis, and appended here.

**Tech Stack:** Rails 8.1 / Ruby 3.4, RSpec, rake; `pdftotext` (poppler) for the real runs, TSV fixtures with `Geometry::WordSource` stubbed in specs.

**Spec:** `docs/plans/pdf-reader-track-design.md` (evidence in `docs/plans/results-sources-backlog.md`, T1).

## Global Constraints

- Every Ruby file starts with `# frozen_string_literal: true`.
- T1 never writes under `crawler/data`: extractions go to a `Dir.mktmpdir` folder, the baseline to `tmp/pdf_regress/<season>.json`.
- A normal extraction (Sources PDF page, jobs, `pdf_results:extract`) accepts and writes exactly what it does today: only callers passing `season_id:` read `pdfs.done`.
- Specs never read the real `crawler/data` (temporary data roots, `Geometry::WordSource` stubbed with `spec/fixtures/pdf_results/tsv/*.tsv`).
- One delivery = one version (`lib/version.rb`: T1 is `0.20.21`, `BUILD` the commit date), one CHANGELOG entry on top, one commit on `main` ending with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`; the operator pushes.
- Before each later delivery's commit: `bin/rails pdf_results:regress seasons=242,252,262` read, and its diff summed up in the CHANGELOG entry.

## Review Focus

- The same row printed twice (the F2 duplicates): the pairing works on multisets, so removing 509 copies reports 509 removed rows, not 0 (test in Task 3).
- A season without a baseline file: compare prints which file is missing and exits 1, writing nothing (test in Task 5).
- `save=1` together with `only=`: refused, so a partial run never overwrites a full baseline (test in Task 5).
- A PDF whose extraction fails or matches no profile: its summary keeps the status and message, and a later change of status shows in the diff (tests in Tasks 2 and 3).
- A run interrupted while saving: the baseline is written atomically (temp file + rename), so the previous one stays intact (test in Task 4).

---

## T1. `rake pdf_results:regress` (0.20.21)

### Task 1: Archived PDFs: `season_id:` override and `pdfs.done` in `compare_db`

**Files:**
- Modify: `app/strategies/pdf_results/extraction_paths.rb`
- Modify: `app/strategies/pdf_results/extraction.rb`
- Modify: `lib/tasks/pdf_results.rake` (`compare_db`, `pdf=` branch)
- Test: `spec/strategies/pdf_results/extraction_spec.rb`, `spec/strategies/pdf_results/extraction_paths_spec.rb` (create if absent; else add to the `ExtractionPaths` block of `extraction_spec.rb`)

**Interfaces:**
- Produces: `PdfResults::ExtractionPaths::ARCHIVE_PDF_FOLDER = 'pdfs.done'`; `PdfResults::ExtractionPaths.pdf_season_id(path) -> Integer | nil` (the season of `<root>/pdfs/<season>/<file>` or `<root>/pdfs.done/<season>/<file>`); `PdfResults::Extraction.call(..., season_id: nil)` / `#initialize(..., season_id: nil)`.

- [ ] **Step 1: Write the failing tests**

```ruby
# extraction_paths
it 'reads the season of a PDF in pdfs/ or pdfs.done/' do
  expect(PdfResults::ExtractionPaths.pdf_season_id('/x/pdfs/242/a-res.pdf')).to eq(242)
  expect(PdfResults::ExtractionPaths.pdf_season_id('/x/pdfs.done/262/a-res.pdf')).to eq(262)
  expect(PdfResults::ExtractionPaths.pdf_season_id('/x/results.done/262/a.json')).to be_nil
  expect(PdfResults::ExtractionPaths.pdf_season_id('/x/pdfs.done/misc/a.pdf')).to be_nil
end

# extraction_spec, new describe 'an archived PDF (pdfs.done)'
# write the fake PDF under File.join(data_root, 'pdfs.done', '262', pdf_name)
it 'is refused without season_id, as today' do
  expect(extract(pdf_path: archived).status).to eq(:failed)   # message includes "cannot detect the season"
end
it 'is read with season_id: into the output_dir only' do
  result = described_class.call(pdf_path: archived, data_root:, season_id: 262, output_dir: out_dir)
  expect(result.status).to eq(:ok)
  expect(result.lt4_path).to eq(File.join(out_dir, "#{File.basename(pdf_name, '.pdf')}-lt4.json"))
  expect(JSON.parse(File.read(result.lt4_path))['seasonId']).to eq(262)
  expect(Dir.exist?(File.join(data_root, 'results.new'))).to be(false)
end
```

(`extract` in the spec takes `pdf_path:` as an option today: pass `archived` as the path; `out_dir` is a second `Dir.mktmpdir` removed in `after`.)

- [ ] **Step 2: Run them and see them fail**

Run: `bundle exec rspec spec/strategies/pdf_results/extraction_spec.rb`
Expected: FAIL (`pdf_season_id` undefined, `unknown keyword: :season_id`).

- [ ] **Step 3: Implement**
  - `ExtractionPaths.pdf_season_id(path)`: `season_folder(Pathname(path), Extraction::PDF_FOLDER) || season_folder(Pathname(path), ARCHIVE_PDF_FOLDER)`, then `&.to_i`.
  - `Extraction`: keyword `season_id: nil` on `.call` and `#initialize`; in `#call`, `season_id = @season_id&.to_i || season_of(pdf)`. Nothing else changes (the default output folder stays `results.new/<season>`, so callers reading archived PDFs pass `output_dir:` too). Header comment: one line on the override and who passes it.
  - `compare_db`, `pdf=` branch: `PdfResults::Extraction.call(pdf_path:, output_dir: dir, season_id: PdfResults::ExtractionPaths.pdf_season_id(pdf))`; its `desc` says the PDF may be in `pdfs/<season>/` or `pdfs.done/<season>/`.

- [ ] **Step 4: Run the tests**

Run: `bundle exec rspec spec/strategies/pdf_results/extraction_spec.rb spec/tasks/pdf_results_gate_rake_spec.rb`
Expected: PASS.

### Task 2: `Regress::Summary`

**Files:**
- Create: `app/strategies/pdf_results/regress.rb` (module doc only: what regress is, the files, the baseline location)
- Create: `app/strategies/pdf_results/regress/summary.rb`
- Test: `spec/strategies/pdf_results/regress/summary_spec.rb`

**Interfaces:**
- Consumes: `PdfResults::Extraction::Result` (`status`, `message`, `profile_id`, `report`, `lt4_path`).
- Produces: `PdfResults::Regress::Summary.call(result) -> Hash` (string keys, JSON-friendly):
  - `'status'` (`'ok'`, `'no_profile'`, `'failed'`, ...), `'message'` (only when not ok), `'profile'`, `'profile_version'` (from the LT4 `_meta`),
  - `'counts' => { 'events', 'results', 'relays', 'errors', 'warnings' }` (from the report), `'flags' => { code => n }` (the report's, sorted),
  - `'rows' => [row, ...]` in LT4 order; `Summary::ROW_KEYS = %w[event gender category rank heat heat_position name year team timing status disqualified out_of_race points laps swimmers]`. Individual rows: `event` = `eventCode`, `gender` = the row's gender, else the event's; `name` = `"<lastName> <firstName>"` and `year` from `lt4['swimmers'][row['swimmer']]`; `laps` = `row['laps'].size`; `swimmers` = nil. Relays: `name` = `relay_name || team`, `year` nil, `swimmers` = the distinct `laps[].swimmer` count. `points` = `standard_points`, `rank` = `ranking`. A key whose value is nil is left out of the row hash.

- [ ] **Step 1: Write the failing tests** (an LT4 hash with one individual event of two rows, one of them DSQ with a time, and one 4x50 relay with four swimmer laps, written to a temp file; `Extraction::Result.new(status: :ok, message: 'x', lt4_path:, profile_id: 'fin', report: { 'events' => 2, 'results' => 3, 'relays' => 1, 'errors' => 0, 'warnings' => 1, 'flags' => { 'lap_sum' => 1 } })`)

```ruby
it 'keeps the counts, the flags and the profile' do
  expect(summary).to include('status' => 'ok', 'profile' => 'fin', 'profile_version' => 4,
                             'counts' => { 'events' => 2, 'results' => 3, 'relays' => 1, 'errors' => 0, 'warnings' => 1 },
                             'flags' => { 'lap_sum' => 1 })
end
it 'summarises an individual row with its swimmer from the dictionary' do
  expect(summary['rows'].first).to eq('event' => '100SL', 'gender' => 'M', 'category' => 'M45', 'rank' => 1,
                                      'name' => "#{last} #{first}", 'year' => 1978, 'team' => 'Team A',
                                      'timing' => "1'02.34", 'disqualified' => false, 'points' => 812.5, 'laps' => 2)
end
it 'summarises a relay with its swimmer count' do
  expect(summary['rows'].last).to include('event' => '4X50SL', 'name' => 'Team B', 'swimmers' => 4, 'laps' => 4)
end
it 'keeps the status and message of a failed extraction, with no rows' do
  failed = PdfResults::Extraction::Result.new(status: :failed, message: 'boom', lt4_path: nil, profile_id: nil, report: nil)
  expect(described_class.call(failed)).to eq('status' => 'failed', 'message' => 'boom', 'rows' => [])
end
```

(Swimmer names from FFaker: `last = FFaker::NameIT.last_name.upcase`, `first = FFaker::NameIT.first_name`.)

- [ ] **Step 2: Run them and see them fail** — `bundle exec rspec spec/strategies/pdf_results/regress/summary_spec.rb`: FAIL (uninitialized constant).
- [ ] **Step 3: Implement `Summary.call(result)`** as specified in Interfaces (reads the LT4 file when `lt4_path` exists and the status is ok).
- [ ] **Step 4: Run them** — PASS.

### Task 3: `Regress::Diff`

**Files:**
- Create: `app/strategies/pdf_results/regress/diff.rb`
- Test: `spec/strategies/pdf_results/regress/diff_spec.rb`

**Interfaces:**
- Consumes: two summaries (Task 2 shape); either may be nil (a PDF new or gone).
- Produces: `PdfResults::Regress::Diff.call(before, after) -> Diff::Result`, a `Data` with:
  - `kind` (`:unchanged`, `:changed`, `:new`, `:gone`),
  - `header` (Hash of the top-level values that differ: `'status'`, `'profile'`, `'profile_version'`, `'message'` => `[before, after]`),
  - `counts` and `flags` (Hash code => `[before, after]`, only the ones that differ; a code missing on one side counts 0),
  - `changed` (Hash: sorted changed-field list joined by `', '` => array of `[before_row, after_row]`),
  - `removed`, `added` (arrays of rows).
  - `kind` is `:unchanged` when every one of `header`, `counts`, `flags`, `changed`, `removed`, `added` is empty.

**Pairing** (rows are compared as hashes; the order of the rows never matters):
1. Equal rows cancel out, as multisets (a row present 3 times before and once after leaves 2 in `removed`).
2. Of the rest, pair in order of appearance by `[event, gender, name, year]`, then by `[event, year, timing]`, then by `[event, name]`; each pass pairs one-to-one and only rows not paired yet.
3. A pair's changed fields are the `ROW_KEYS` whose values differ; what stays unpaired is `removed` / `added`.

- [ ] **Step 1: Write the failing tests**

```ruby
it 'is unchanged for two equal summaries, rows in another order' do
  expect(diff(summary(rows: [a, b]), summary(rows: [b, a])).kind).to eq(:unchanged)
end
it 'counts duplicates: three copies before, one after' do
  result = diff(summary(rows: [a, a, a]), summary(rows: [a]))
  expect(result.removed).to eq([a, a])
  expect(result.kind).to eq(:changed)
end
it 'pairs the same swimmer and groups by the fields that changed' do
  moved = a.merge('team' => 'Other', 'rank' => 2)
  expect(diff(summary(rows: [a]), summary(rows: [moved])).changed).to eq('rank, team' => [[a, moved]])
end
it 'pairs by event, year and time when the name changed' do
  renamed = a.merge('name' => 'X Y')
  expect(diff(summary(rows: [a]), summary(rows: [renamed])).changed.keys).to eq(['name'])
end
it 'reports flag and count changes, a missing flag counting 0' do
  result = diff(summary(flags: { 'duplicate_swim' => 509 }), summary(flags: {}))
  expect(result.flags).to eq('duplicate_swim' => [509, 0])
end
it 'reports a status change of a failed extraction' do
  expect(diff(summary, { 'status' => 'failed', 'message' => 'boom', 'rows' => [] }).header).to include('status' => %w[ok failed])
end
it 'is new or gone when one side is nil' do
  expect(diff(nil, summary).kind).to eq(:new)
  expect(diff(summary, nil).kind).to eq(:gone)
end
```

- [ ] **Step 2: Run them and see them fail** — `bundle exec rspec spec/strategies/pdf_results/regress/diff_spec.rb`.
- [ ] **Step 3: Implement `Diff.call(before, after)`** with the pairing above (multiset cancel with `tally`, then the three keyed passes).
- [ ] **Step 4: Run them** — PASS.

### Task 4: `Regress::Baseline` and `Regress::Runner`

**Files:**
- Create: `app/strategies/pdf_results/regress/baseline.rb`
- Create: `app/strategies/pdf_results/regress/runner.rb`
- Test: `spec/strategies/pdf_results/regress/baseline_spec.rb`, `spec/strategies/pdf_results/regress/runner_spec.rb`

**Interfaces:**
- Consumes: `Extraction.call(pdf_path:, data_root:, output_dir:, season_id:)` (Task 1), `Summary.call` (Task 2), `Diff.call` (Task 3).
- Produces:
  - `PdfResults::Regress::Baseline.new(root: Rails.root.join('tmp/pdf_regress'))`; `#path(season_id) -> Pathname`; `#exist?(season_id) -> Boolean`; `#read(season_id) -> Hash` (`{ 'saved_at', 'version', 'pdfs' => { file_name => summary } }`); `#write(season_id, pdfs)` (atomic: temp file in the same folder + rename; `version` = `Version::SEMANTIC`, `saved_at` ISO 8601).
  - `PdfResults::Regress::Runner.new(seasons:, data_root: Rails.root.join('crawler/data'), only: nil)`; `#pdfs(season_id) -> Array<Pathname>` (the `*.pdf` / `*.PDF` of `pdfs/<season>/` then `pdfs.done/<season>/`, sorted by name; a name present in both folders is read once, from `pdfs/`, and noted); `#summaries(season_id) { |name, summary| } -> Hash` (name => summary; one temporary output folder per PDF, removed after it); `#notes -> Array<String>` (the duplicate names).
  - The key of a PDF is its file name (a PDF archived after the baseline keeps its key).

- [ ] **Step 1: Write the failing tests**

```ruby
# baseline_spec (root: a Dir.mktmpdir)
it 'writes and reads a season' do
  baseline.write(242, { 'a.pdf' => { 'status' => 'ok', 'rows' => [] } })
  expect(baseline.read(242)['pdfs']).to eq('a.pdf' => { 'status' => 'ok', 'rows' => [] })
  expect(baseline.read(242)).to include('saved_at', 'version')
end
it 'keeps the previous file when the write fails' do
  baseline.write(242, { 'a.pdf' => {} })
  allow(File).to receive(:rename).and_raise(Interrupt)
  expect { baseline.write(242, { 'b.pdf' => {} }) }.to raise_error(Interrupt)
  expect(baseline.read(242)['pdfs'].keys).to eq(['a.pdf'])
  expect(Dir.children(root).grep(/\.tmp\z/)).to be_empty
end

# runner_spec (data_root: a Dir.mktmpdir; fake PDFs as in extraction_spec; Geometry::WordSource stubbed with calvino_p1)
it 'reads the PDFs of pdfs/ and pdfs.done/, writing nothing under the data root' do
  write_pdf('pdfs/242/2025-03-15-A-res.pdf'); write_pdf('pdfs.done/242/2025-03-16-B-res.pdf')
  names = runner.summaries(242).keys
  expect(names).to eq(%w[2025-03-15-A-res.pdf 2025-03-16-B-res.pdf])
  expect(Dir.exist?(File.join(data_root, 'results.new'))).to be(false)
end
it 'reads a name present in both folders once, from pdfs/' do
  write_pdf('pdfs/242/2025-03-15-A-res.pdf'); write_pdf('pdfs.done/242/2025-03-15-A-res.pdf')
  expect(runner.summaries(242).keys).to eq(['2025-03-15-A-res.pdf'])
  expect(runner.notes).to eq(['242: 2025-03-15-A-res.pdf is in pdfs/ and pdfs.done/: read from pdfs/'])
end
it 'filters by only=' do
  expect(described_class.new(seasons: [242], data_root:, only: 'B-res').summaries(242).keys).to eq(['2025-03-16-B-res.pdf'])
end
```

- [ ] **Step 2: Run them and see them fail.**
- [ ] **Step 3: Implement `Baseline` and `Runner`** as in Interfaces (`Dir.mktmpdir('pdf_regress')` per PDF; `season_id:` passed to every extraction).
- [ ] **Step 4: Run them** — `bundle exec rspec spec/strategies/pdf_results/regress/` PASS.

### Task 5: `Regress::Formatter`, the rake task, docs and version

**Files:**
- Create: `app/strategies/pdf_results/regress/formatter.rb`
- Modify: `lib/tasks/pdf_results.rake` (new task `regress`)
- Modify: `docs/pdf_processing/result_extraction.md` (Rake tasks table + one example), `docs/plans/results-sources-backlog.md` (T1 done; F7 added), `CHANGELOG.md`, `lib/version.rb` (`PATCH = '21'`, `BUILD` the date)
- Test: `spec/strategies/pdf_results/regress/formatter_spec.rb`, `spec/tasks/pdf_results_regress_rake_spec.rb` (rake spec in the style of `spec/tasks/pdf_results_gate_rake_spec.rb`; `Regress::Runner.new` and `Regress::Baseline.new` wrapped with `and_wrap_original` to pass a temporary `data_root:` / `root:`, `Geometry::WordSource` stubbed as in `extraction_spec.rb`: no env var, no file outside the temp folders)

**Interfaces:**
- Consumes: `Runner`, `Baseline`, `Diff`.
- Produces:
  - `PdfResults::Regress::Formatter.season_line(season_id, results) -> String`: `"Season 242: 120 PDFs - 117 unchanged, 2 changed, 0 new, 0 gone, 1 failed"` (`results`: name => `Diff::Result`; failed = after-status not ok);
  - `PdfResults::Regress::Formatter.pdf_block(name, result, limit:) -> String`: the header changes (`fin v4 → v5`), `flags: duplicate_swim 509 → 0, ...`, `results: 1182 → 673`, then per changed-field group `changed <fields> (<n>):` with up to `limit` lines `  <event> <gender> <category> <name> <year>: <field> <before> → <after>; ...`, then `removed (<n>):` / `added (<n>):` with up to `limit` row lines (`<event> <gender> <category> <rank> <name> <year> <team> <timing> <status>`); a list cut by `limit` ends with `  … <n> more`.
  - rake `pdf_results:regress seasons=<id,id> [save=1] [only=<text>] [limit=<n>|all]` (default limit 10).

**Task behaviour:**
- Usage error (no `seasons`, or `save=1` with `only`): message on stderr, exit 1.
- `save=1`: runs every season, prints one progress line per PDF (`[12/120] <name>: ok fin v4, 545 results`), writes each season's baseline, prints its path; exit 0.
- Compare (no `save`): a season without a baseline prints `No baseline for season <id>: <path> (run with save=1 first)` and exits 1 before reading any PDF. Otherwise the same progress lines, then per season the `season_line` and a `pdf_block` for every PDF not unchanged, then the duplicate-name notes; exit 0.

- [ ] **Step 1: Write the failing tests**

```ruby
# formatter_spec
it 'sums up a season' do
  expect(described_class.season_line(242, results)).to eq('Season 242: 3 PDFs - 1 unchanged, 1 changed, 1 new, 0 gone, 0 failed')
end
it 'prints the flag and row changes of a PDF, limited' do
  text = described_class.pdf_block('x-res.pdf', changed_result, limit: 1)
  expect(text).to include('flags: duplicate_swim 509 → 0', 'removed (2):', '… 1 more')
end

# rake spec
it 'refuses save=1 with only=' do
  out, status = run_task(seasons: '242', save: '1', only: 'x')
  expect(status).to eq(1)
end
it 'refuses to compare a season without a baseline, reading no PDF' do
  allow(PdfResults::Extraction).to receive(:call)
  _out, status = run_task(seasons: '242')
  expect(status).to eq(1)
  expect(PdfResults::Extraction).not_to have_received(:call)
end
it 'saves, then compares unchanged code with 0 changed' do
  run_task(seasons: '242', save: '1')
  out, status = run_task(seasons: '242')
  expect(out).to include('Season 242: 2 PDFs - 2 unchanged, 0 changed')
  expect(status).to be_nil
end
```

- [ ] **Step 2: Run them and see them fail.**
- [ ] **Step 3: Implement the formatter and the task**; the `desc` lists the args, the baseline path, that it is read-only, and the run time (about 15-20 minutes for three seasons).
- [ ] **Step 4: Run the T1 specs** — `bundle exec rspec spec/strategies/pdf_results/regress spec/tasks/pdf_results_regress_rake_spec.rb spec/strategies/pdf_results/extraction_spec.rb` PASS.
- [ ] **Step 5: Real run, read-only** — `bin/rails pdf_results:regress seasons=242,252,262 save=1`, then `bin/rails pdf_results:regress seasons=242,252,262`. Expected: every season `0 changed, 0 new, 0 gone`; note the PDF count and the run time for the CHANGELOG.
- [ ] **Step 6: Docs, version, CHANGELOG** — the rake table row and an example in `result_extraction.md`; backlog: T1 marked done (with the measured run), F7 added to the table and under F6; CHANGELOG `0.20.21` entry (what the task does, the `pdfs.done` reading of `compare_db`, the measured run); `lib/version.rb`.
- [ ] **Step 7: Full suite** — `SKIP_SYSTEM=1 bundle exec rspec` PASS (no other suite running on the shared test DB); `bundle exec rubocop` on the changed files clean.
- [ ] **Step 8: Commit** — the design, this plan and the T1 files, one commit: `Result PDFs: rake pdf_results:regress reads every PDF and compares it with a baseline (0.20.21)`.

---

## Later deliveries (planned when they start)

Each starts with its diagnosis on the real PDFs (read-only), then gets its tasks here, in the shape above:

- **F4** (0.20.22): `ficr` heat heading; the ranked-row engine rule ending an unranked section; the section kind (one category / catch-all) in `RecordReader::Context`; the outcome written by `Lt4Writer::RowBuilder#outcome`; "FG" / "Fuori gara" moved to the out-of-race markers in `Tokens`; the category outcome winning in `EventBook`; `fin` and `ficr` version raised; compare_db on the five season-262 meetings.
- **F1**: Niagara stacked lap labels (`Geometry::HeaderFinder`, `niagara.yml`).
- **F2**: Buonconsiglio diagnosis first; `fin` name-cell category and "FC"; `ficr` "A20 Under".
- **F6 + F3**: the second FICR layout; Gonzaga's empty events.
- **T2**: `pdf_results:compare_crawl` on `PdfResults::Scoring`.

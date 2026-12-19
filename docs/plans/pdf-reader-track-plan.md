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

## F4. "Non classificati" sections and their rows (0.20.22)

**Diagnosis (2026-12-18, read-only, on the PDFs of the five season-262 meetings and Albatros).**
- Indoor (`ficr`, `pdfs.done/262/2026-11-22-Campionato_Indoor-res.pdf` p. 6): the heat sheets print "Serie NN" (and "» segue Serie NN" on a continuation page), which `ficr` does not know: the "Non Classificati" closing heat 6 runs on into heat 5, whose two first swimmers are read unranked (and stored out of race). Every page prints the event title again, which already clears the section at a page break.
- 3° Meeting Albatros (`fin`, `pdfs/252/...Albatros_SC-res.pdf` p. 114): relay heat blocks separated only by an ignored "Pubblicata:" line; after a "NON CLASSIFICATI" the next block's "1  2 Aquarius Piscina Canosa ... 2'59.81" (rank 1, lane 2) is still unranked. A ranked row prints a number under the rank column **and** one under the lane column; an unranked row prints only the lane (under the lane column in a heat sheet, under the rank column in a FIN riepilogo, which has no lane column there).
- Ostia (`fin` riepilogo): every section sits under a category heading ("2 NAUTILUS SSD", no time, under MASTER 80X, p. 26: a DSQ by the first rule, a no-show by the revised one); "0 PARCO KOLBE SSD" (p. 27) and Sardinia's "0 COSTA ..." rows: lane 0, no time, no marker (no-shows). Lalla Cecchi (`fin` heat sheets, no riepilogo): sections inside heats, no category heading (catch-all). Flegreo: the relay summary has no category heading and its unranked relay is a women's team in a men's event (catch-all, timed: out of race, as today).
- "FG" / "Fuori gara" is printed as the row's own marker (Niagara points column, DBMEETING-like rank column, Veneto, Toscana, Livorno); no PDF prints it in a `fin` or `ficr` section without a marker of its own.

**Rulings (ledgered):** "FG" stays in `Tokens::STATUS_MAP` (moving it would drop the "FG" note of committed rows). The lane-0 rule applies to rows without a time only (Lalla Cecchi's pool has lanes 0-9: a timed lane-0 row swam).

**Revision (Task 8, 2026-12-18).** The regress over the corpus showed the one-category DSQ rule wrong for FIN (every FIN PDF prints its real DSQs "SQ"; 1342 of the 1682 unmarked untimed rows it turned into DSQs are swimmers absent from the whole meeting; the timed ones are foreigners and second relays). The operator chose the catch-all handling for every section (design doc, F4): Task 7's section kinds (`UnrankedSection`, `Result#sections`, `Tokens.same_category?`, `Values.section_outcome`) were taken out before the commit; the lane-0 case needs nothing (an untimed `NC` row is a no-show). The same regress found `fin` category headings with the gender in words ("MASTER 20M UOMINI"), which the profile did not read: the `category` pattern takes them (version 5).

**Interfaces (all of F4):**
- `RecordReader::Context#end_unranked!` (clears `unranked`, keeps event, category and heat).
- `RecordReader::Anchor#ranked?(line)` → true when the line's rank band holds a rank (`Tokens.rank`) and its lane band a lane (one or two digits).
- (withdrawn by the revision above: `Records::UnrankedSection`, `Result#sections`, `Context#section`, `Tokens.same_category?`, `Lt4Writer::Values.section_outcome`.)

### Task 6: Where a section ends (`ficr` heat heading, a ranked row)

**Files:** Modify `app/strategies/pdf_results/profiles/ficr.yml` (`heat: {match: '^(?:» segue )?Serie (?<heat>\d+)$'}`, version 3), `record_reader/anchor.rb`, `record_reader/page_walker.rb` (`#start`: after `close`, `context.end_unranked!` when `context.unranked` and `Anchor#ranked?`), `record_reader/context.rb`, `record_reader/event_book.rb` (`:heat_ranks` only for an event no later listing printed again: the FICR riepilogo has no heat column, so its events must not get the flag now that the heat sheets give heats). Create fixtures `spec/fixtures/pdf_results/tsv/indoor_p6.tsv` and `albatros_p114.tsv` (`rake pdf_results:fixture`, then swimmer names replaced with FFaker NameIT names by a scratch script, team names kept). Test: `spec/strategies/pdf_results/record_reader_unranked_spec.rb` (new), `anchor`/`context` examples where those specs exist.

- [ ] **Step 1: failing tests**
  - Indoor p. 6: the two first rows of heat 5 have rank "1" / "2", status nil, heat "05"; the NP row of heat 6's section keeps status 'DNS'.
  - Albatros p. 114: the "Aquarius Piscina Canosa" and "Mediterraneo Sport ssd" relays of the block after the section have ranks 1 and 2 and status nil; the unranked "Netium ssd" relay before them keeps status 'NC'.
  - A FIN riepilogo unranked row printing only its lane (Ostia p. 26, "NAUTILUS SSD": lane under the rank column) does not end the section (status 'NC').
  - `Context#end_unranked!` clears `unranked`, keeping event, category and heat.
  - An event of two FICR heats plus its riepilogo gets no `:heat_ranks` flag; heat sheets alone still do.
- [ ] **Step 2: run, expect FAIL** — `bundle exec rspec spec/strategies/pdf_results/record_reader_unranked_spec.rb`: the heat-5 rows read unranked, the Albatros relays with status 'NC'.
- [ ] **Step 3: implement** (Interfaces above).
- [ ] **Step 4: run, expect PASS**, plus `bundle exec rspec spec/strategies/pdf_results` (the existing FICR and FIN specs: any changed expectation is read and justified in the ledger).

### Task 7: What a section's row is (the operator's rule) — withdrawn in Task 8 (see the revision above)

**Files:** Modify `app/strategies/pdf_results/records.rb` (`UnrankedSection`, `Result#sections`), `record_reader/assembler.rb` (attach `context.section` when the status is the section's; set `section.mixed = true` when the row prints a category `Tokens.same_category?` says differs), `record_reader/event_book.rb` (`merge`: `existing.sections += incoming.sections`; `:sections` in `OWN_FIELDS`), `tokens.rb` (`same_category?`), `lt4_writer/values.rb` (`section_outcome`), `lt4_writer/row_builder.rb` (`outcome`), `profiles/fin.yml` (version 5). Create fixtures `ostia_p26.tsv`, `ostia_p27.tsv`, `lalla_p1.tsv` (names replaced as in Task 6). Test: `record_reader_unranked_spec.rb`, `spec/strategies/pdf_results/tokens_spec.rb`, `spec/strategies/pdf_results/lt4_writer_spec.rb` (or the row builder spec where it exists).

- [ ] **Step 1: failing tests** (LT4 rows through `tsv_lt4`):
  - One-category section (Ostia p. 26, MASTER 80X, "NAUTILUS SSD", no time): `'disqualified' => true`, no `'out_of_race'`, no `'ranking'`; a timed row with no marker in such a section (Albatros p. 114, any unranked relay with a time and no "SQ", or a unit `Result`): disqualified, time and points kept.
  - Lane 0, no time (Ostia p. 27 "PARCO KOLBE SSD"): not disqualified, no `'out_of_race'`.
  - Catch-all, heat (Lalla Cecchi p. 1, untimed row): not disqualified, no `'out_of_race'`, `'status' => 'NC'`; a timed catch-all row (unit `Result`): `'out_of_race' => true`, not disqualified.
  - Own marker wins: an "NP" row in a one-category section stays a no-show (status 'NP', not disqualified); an "FG" row with a time stays out of race (unit `Result` with `status_text: 'FG'`).
  - A section whose rows print a category other than the heading's is a catch-all (`Tokens.same_category?('120', '160X', relay: true)` is false; `same_category?('45M', '45M', relay: false)` true; unparsable → true).
  - Merge: the same swim read in a heat's catch-all section and in its category's section is disqualified, whichever listing comes first.
- [ ] **Step 2: run, expect FAIL** (today every such row is NC: not disqualified).
- [ ] **Step 3: implement** (Interfaces above). `Import::ResultOutcome` is not changed: it honours the explicit `'disqualified'`.
- [ ] **Step 4: run, expect PASS**, plus `bundle exec rspec spec/strategies/pdf_results spec/strategies/import/result_outcome_spec.rb`.

### Task 8: Measure, check the committed meetings, ship 0.20.22

- [ ] `bin/rails pdf_results:regress seasons=242,252,262` (baseline of 7a92b99): every change is on a row of an unranked section, on a row a leak had caught, or a `heat` filled on a FICR heat-sheet row; anything else is debugged before going on. Sum the diff up (PDFs, rows by kind) for the CHANGELOG.
- [ ] `bin/rails pdf_results:compare_db pdf=crawler/data/pdfs.done/262/<file>` for Lalla Cecchi, Flegreo, Sardinia in Water, Campionato Indoor, Ostia: list the meetings that differ (expected: Indoor at least) for the operator's re-import (Files tab **Move back**, then the usual chain).
- [ ] Docs: `docs/pdf_processing/result_extraction.md` (section ends, the outcomes); backlog F4 done; CHANGELOG 0.20.22 (the rule, the regress diff, the compare_db list); `lib/version.rb` PATCH '22'.
- [ ] `SKIP_SYSTEM=1 bundle exec rspec`, rubocop on the changed files, one commit on `main`: `Result PDFs: "Non classificati" sections end where they should (0.20.22)`.

**Review Focus (F4)** (the three Task 7 lines were withdrawn with the first rule; the final review, 2026-12-18, also found the "MASTER M25 DONNE" headings of Sicilia 2025 and FICR's riepilogo not taken for a summary: fixed in the same version):
- A FIN riepilogo unranked row with its lane under the rank column and a time: never read as a ranked row ending the section (test in Task 6).
- A row's own marker inside a one-category section (NP, RT, SQ, FG): its marker's outcome, never the section's (test in Task 7).
- A timed lane-0 row in a 10-lane pool: never a no-show (Task 7, unit `Result`).
- The heat-sheet and riepilogo copies of one swim: the category's DSQ wins whichever comes first (test in Task 7).
- FICR events with heats and a riepilogo: no new `:heat_ranks` warning (test in Task 6).

---

## F6 + F3. The second FICR layout (0.20.23)

Pulled forward on 2026-12-18: the 4° Trofeo Christmas Swim 2026, prepared by the background jobs, has swimmers' first names glued to their teams ("ANTONIA MASTER VALENZANO SSD") and "NP" or headings in teams.

**Diagnosis (2026-12-18, read-only):**
- The second FICR layout prints the header "Pos. / Nominativo / Naz / Anno / Società / Ser. / Cor / Pos / Tempo / Pti. SC / Master" (or "FINA" for the points column; relay pages end at "Pti. SC"). `ficr` knows 5 of its 12 words: coverage 0.42, under `HeaderFinder::MIN_COVERAGE` 0.5, so the line is no header and the bands of the page before stay in force. On the Christmas Swim those are the heat-sheet bands: a third name word falls into the old `Crs` column, fails as a lane and moves to the team. Christmas Swim pp. 68-72, 84-86, 92-94, 100-102 (the other riepilogo events print the first layout), Calabria from p. 29, Gonzaga everywhere.
- Headings of that layout `ficr` does not read: "M20 Femmine" (no "Master"), and the Christmas Swim's own "20F master Femmine" / "20M Master Maschi". `Tokens` already parses all three (M20 F, M20 F, M20 M).
- The status is printed a second time under "Pos" ("NP", "SQ"): a heat-position band takes only a rank, so the word spills to the team.
- The relay pages of that layout print no swimmer rows; the Calabria page title is no longer glued once the header is read (no ignore pattern needed).
- A scratch profile (labels + headings) forced on the three PDFs: Calabria 358 rows without a time → 0, Gonzaga 1106 → 0 and its five empty events filled, Christmas Swim 1644 → 1177 results (the 466 riepilogo copies without a time now merge with their heat-sheet rows); the only teams left wrong carry the "NP" / "SQ" of the heat-position column.

### Task 9: Read the second layout (`ficr` version 5)

**Files:** Modify `app/strategies/pdf_results/profiles/ficr.yml` (labels `Ser.` heat, `Cor` lane, `Pos` heat_rank, `Tempo` timing right-aligned, `Pti. SC` ignore, `Master` score; the category pattern also takes `[AM]\d{2} (Femmine|Maschi|Misti)` and `\d{2}[MF] (Master|master) ...`; version 5), `record_reader/field_types.rb` (a heat-position cell takes a status), `record_reader/assembler.rb` (the heat position is kept only when it is a rank). Test: new `spec/strategies/pdf_results/record_reader_ficr_summary_spec.rb` (fixtures `xmas_p71`, `xmas_p84`, `gonzaga_p1`, `calabria_p29`, anonymised), `profile_spec.rb` (heading forms), `record_reader_ficr_skip_spec.rb` (version 5).

- [ ] Tests first, RED:
  - `xmas_p71`: the header is read (rank, name, nation, year, team, heat, lane, heat position, time, points); the swimmer with three name words keeps them and the team "MASTER VALENZANO SSD"; the first M45 row has rank 11, heat 18, lane 2, heat position 2, time 40.12, points 583,99, team "ALBATROS S.C. SSD"; the "NP" rows have status DNS, team "NETIUM SSD" (no "NP"), no heat position, no `:spill`; the "SQ" row has DSQ, the reason "Falsa Partenza", team "ALBATROS S.C. SSD".
  - `xmas_p84`: "20F master Femmine" gives M20 F, "20M Master Maschi" M20 M; no team holds a heading.
  - `gonzaga_p1`: "A20 Under Femmine" gives M20 F; the points are the "Master" column (715,14), not "Pti. SC" (11).
  - `calabria_p29`: "M20 Femmine" gives M20 F; no team holds "COPPA".
  - `FieldTypes.accepts?(:heat_rank, 'NP')` true; a result read with "NP" under "Pos" has no heat position.
- [ ] Implement; the PDF specs and rubocop green.

**Grown during Task 9 (rulings in the ledger):** the first regress showed the second layout in about 50 FICR PDFs, not three, and three more causes once the riepilogo copies had their times: the heat sheets cut swimmer and relay names at about 20 characters, so the two copies of a swim did not merge (new `duplicate_swim` errors: `Tokens.same_or_cut_name?`, shared with `DuplicateSwims`; `RecordReader::SwimKey`; the whole name kept, or the shorter one when the longer only adds something glued to the cell: "81M", "FC", a heading, a note, the meeting's place and dates); Lombardia 2026 prints its relay riepilogo twice, so the heat-sheet copy found its riepilogo copy merged already (`EventBook#earlier_match`: the only candidate, merged or not, for a timed swim only: two no-show relays of one club stay apart); the 3° Trofeo Christmas Swim 2025 heat sheets print a third, one-line header ("Pos. Crs. Nominativo ... Tempo Pit Cat Pit SC FINA": labels `Crs.`, `Pit Cat`, `Pit SC`). Fixtures `xmas25_p1`; tests in `record_reader_spec.rb` (EventBook) and `record_reader_ficr_summary_spec.rb`.

### Task 10: Measure, check the committed meetings, ship 0.20.23

- [x] Regress against the 0.20.22 baseline: the three PDFs change as the diagnosis says; any other FICR change is read and explained (the `Pos` label next to the first layout's "Pos." printed as "Pos" over ".").
- [x] `compare_db` for the committed meetings among them (Gonzaga, from its FICR crawl; Calabria 2ª tappa with `pages=29-51` if the task takes a page range, else noted). Done: `compare_db` takes no page range, so Calabria went through `extract pages=29-51` then `compare_db lt4=`; both all equal on the rows they share.
- [x] Docs (`result_extraction.md`: `ficr` version 5), backlog F6 and F3 done, CHANGELOG, version 0.20.23, full suite, commit on `main`.

**Final review (fresh reviewer, fixes in a second 0.20.23 commit):** a relay merged into a no-show relay of its club printed in another lane with the same splits (Christmas Swim 2026, NETIUM: its 2nd place read as a no-show) — two copies printing different lanes are never one swim; no-shows take a cut name or an already merged copy only in the same lane, and two relays of one club without a time in one lane are told apart by their category (Lazio 2026); `fin` raised to version 6 (the reader changes alter FIN reads); a name cut inside a word is completed, not dropped ("... NUOTO 200" / "... 2006 S.S.D."); plus, found while checking those: a status copy without a time merges with the same status copy with its time in the same lane (78 swims kept twice, FICR riepilogo "SQ" rows), and a lower-case word after a name in capitals is a glued label. Rulings in the ledger.

**Done when** (design): Calabria reads with 0 `no_timing` errors on the second layout and no title in a team; Gonzaga's five events have results and its errors fall to the level of the other FICR PDFs; the regress shows no other FICR change (or each one explained).

## F1. Niagara lap rows: the 1500 m pages, the 400 m lap of the 800 m (0.20.24)

**Diagnosis (2026-12-18, read-only):**
- A Niagara 1500 m header has four lines: "Pos / Cognome e nome / Anno / 50m … 350m", "Società / Naz", "400m … 900m", "950m … 1450m / FINALE / Punti". The two lines of lap labels run right-aligned on the lap grid, so they start at the left edge of the name column (the 400 m and 950 m labels at x 48-68). The fourth line stands 2.7 word heights below the third: over `HeaderFinder::LINE_GAP` (2.5), and a line of lap labels never joins under `LABEL_LINE_GAP`, so it seeds a header of its own with no Pos column; every record line is then an unknown line (0 anchors on the page). Taken into the block as they are (0.20.11), the lap labels cut the name column (48-90, "450m" 90-110 …): the first name went to the team.
- The Verona layout (2° and 3° Trofeo Città di Verona) prints six lines per swim: name, year, cumulative 50-350; team, nation, deltas; cumulative 400-900; deltas; cumulative 950-1450 with the final time and the points; deltas, the last one under FINALE. The first timing of the third and fifth lines (x 36.9-68) overlaps the Pos band more than the name band.
- The Veneto layout (Veneto 2025, two copies; 25° Memorial Bettiol) prints no laps: name and year, team and nation, then the final time and the points on the line of the FINALE label, 3.9 word heights below the team, past `PageWalker::CONTINUATION_GAP` (2.5): the time is lost.
- The 800 m pages print the same shape with three lines ("400m … 750m FINALE Punti" third, "400m" under Anno) and read, but every swim loses its 400 m lap (`lap_missing` + `lap_unplaced`): `Laps` takes the length by position in the column stack, and the 400 m label sits third under Anno / Naz. Seven Niagara PDFs have an 800 m (Veneto 2025 and 2026, two copies each, Casa di Caccia 8° and 9°, Verona 2° and 3°, Bettiol 25°); the ones printing laps lose that lap on every swim.
- Not touched: FIN (Campania 1500 m: the second lap level on the team line, under the lap columns), FICR (indoor 1500 m: lap-only lines straight under the lap columns), Veneto 2026 (one-line 1500 m without laps).

### Task 11: Lap rows (`niagara` version 2)

**Files:** Modify `app/strategies/pdf_results/geometry/header_finder.rb` (a line of lap labels the block does not hold joins a block that holds lap labels, within `LABEL_LINE_GAP`), `geometry/column_bands.rb` (lap rows), `record_reader/record_builder.rb`, `record_reader/laps.rb`, `record_reader/page_walker.rb`, `profiles/niagara.yml` (version 2). Tests: `spec/strategies/pdf_results/geometry/header_finder_spec.rb` (the 0.20.11 example reversed), `geometry/column_bands_spec.rb`, `record_reader_niagara_spec.rb` (fixtures `verona26_p26`, `veneto25_p7`, `verona26_p22`, anonymised), `profile_spec.rb` (version 2).

**Interfaces:**
- A *lap row* of a header: a line below its first line of lap labels whose labels are lap labels (the final time's and the score's may close it), one of them under no lap label of that first line. Its lap labels stay out of the columns; its other labels stay in.
- `ColumnBands#lap_row(level)` → the ColumnBands a lap row's timings are read under (its lap labels, one column each, plus the columns overlapping none of them), or nil; `level` = position of the lap row's line among the header lines holding lap labels (Niagara 1500 m: 1 and 2). `ColumnBands#lap_rows` → their count. `ColumnBands#lap_length(band, level)` → the lap length of `band` at `level` (the band's own on a lap row; the label stacked at `level` otherwise, as today).
- `Laps#next_level` → `(row + 1) / 2`; `Laps#length_at` goes through `ColumnBands#lap_length`.
- `RecordBuilder`: a continuation line without a letter is read under `bands.lap_row(laps.next_level)` when there is one.
- `ColumnBands#refine`: a line counts as a data row only through a first-band word that overlaps that band more than any lap row label.
- `PageWalker#continues?`: while the record has no timing nor status, the gap is `CONTINUATION_GAP × (1 + lap_rows)`.

- [x] Tests first, RED:
  - `HeaderFinder`: the four lines of a Niagara 1500 m header form one block (FINALE read).
  - `ColumnBands` on `verona26_p26`: the name column keeps the first two header lines (no lap label stacked; its left edge where the names start); `lap_row(1)` holds 400m-900m, FINALE and Punti; `lap_row(2)` 950m-1450m; `lap_rows` 2; Campania (`fin`) and indoor (`ficr`) have none.
  - `verona26_p26`: 9 anchors, 9 records, every word assigned; the first swim reads rank 1, name, year 1986, ITA, "H. SPORT SSD - FIRENZE", 16:04.55, 1013.69, laps 50-1450 all solved (400 m 04:11.63 / 31.92; 1450 m 15:34.60 / 32.53), no flag.
  - `veneto25_p7`: every swim has its team, final time and points (first: 1978, "DLF NUOTO LIVORNO", 17:06.50, 999.50), no laps, no flag.
  - `verona26_p22` (800 m): the first swim has laps 50-750 (400 m 04:36.77 / 35.31), no `lap_missing`, no `lap_unplaced`.
- [x] Implement; the PDF specs and rubocop green (the lap row test moved to `Geometry::LapRows` for the metrics; `BandLayout.overlap` made public).

### Task 12: Measure, check the committed meetings, ship 0.20.24

- [x] Regress against the 0.20.23 baseline (saved at 67b7672): the 1500 m of the four PDFs (five files) appear; the 800 m swims of the seven PDFs gain their 400 m lap; any other change is read and explained.
- [x] `compare_db` for the committed meetings among them (Veneto 2025, Bettiol 25°, Verona 2° and 3°; Casa di Caccia 8° and 9° and Veneto 2026 change their profile version only): every DB row paired, times, categories, DSQs and points equal; the teams that differ are names wrapped into the team (older than F1, backlog) and one team named otherwise in the DB. The DB holds no relay of these four meetings.
- [ ] Docs (`result_extraction.md`: lap rows, `niagara` version 2), backlog F1 done, CHANGELOG, version 0.20.24, full suite, commit on `main`; fresh review, one fix pass.

**Done when** (design): the four PDFs give their 1500 m results with names, teams, times and laps (Veneto 100, Bettiol 87, Verona 2° 32, Verona 3° 38) and the regress shows no other Niagara change than the 800 m 400 m laps.

## F2 (rest). The "FC" in a `fin` name cell (0.20.25)

**Diagnosis (2026-12-18, read-only, on the 0.20.24 regress baseline):**
- Since 0.20.23 none of the eight PDFs reports a `duplicate_swim`. Of the name-cell cases the design lists, two are gone: the Sicilia "81M" copies merge into the clean copy (`EventBook#whole_name` keeps the shorter name), and the 13° Trofeo Estivo Puglia "A20 Under" swims merge into their M20 copy (category M20 kept, as the F4 rule wants for a class printed as its own category). No individual name of any PDF ends in a category code any more.
- Left: 10 rows in 5 FIN PDFs whose name ends in "FC" (Lazio 2025 5, Friuli 2025 2, 9° Trofeo Flegreo 1, Liguria 2025 1, 8° Trofeo Donato Paradiso 1). FIN prints the out-of-race marker between the name and the nation or year ("O'BRIEN Cathleen Erin  FC USA 1961"); it falls inside the name band, so `LineCells#text_words` keeps it in the name. Inside a "NON CLASSIFICATI" section the row is out of race anyway (status NC with a time); on a heat sheet (Flegreo "Serie unica", Donato Paradiso) nothing else says so, and the swim reads as an ordinary ranked one. When "FC" falls in a typed band it is already taken as a marker (`Spilling#spill_word`).
- The Data-Fix import matches swimmers by name: "ROSATI Valentina FC" is not the swimmer "ROSATI Valentina".

### Task 13: An out-of-race marker at the end of a name cell (`fin` version 7)

**Files:** Modify `app/strategies/pdf_results/record_reader/line_cells.rb` (`text_words`), `profiles/fin.yml` (version 7). Tests: `spec/strategies/pdf_results/record_reader/line_cells_spec.rb`, `record_reader_fin_spec.rb` (an anonymised fixture of a Lazio 2025 or Flegreo page), `profile_spec.rb` if it pins the version.

**Interfaces:**
- `LineCells`: in the column whose top field is `:name`, a last word that `Tokens.out_of_race?` takes, after at least one other word, is a marker (`#markers`, used), not part of the cell. A team or relay-name cell keeps its words (a club may end in "FC").
- Revised after the final review: the rule lives in `FieldSheet#add_text` (the cell's free label is `:name`, not the relay anchor line), not in `LineCells` (the column's top field): most layouts stack the team under the name in one column, and a team ending in "FC" lost it there.
- Nothing else changes: `Assembler#flags` already turns the markers into the `:out_of_race` flag, `Lt4Writer::RowBuilder#outcome` into `out_of_race: true`, and `EventBook#merge` carries the flags of a merged copy.

- [x] Tests first, RED: the Lazio NON CLASSIFICATI row reads the name without "FC", the `:out_of_race` flag and out of race in the LT4 row; the Flegreo heat-sheet row the same; a team ending in "FC" keeps it (unit spec on `LineCells`).
- [x] Implement; the PDF specs and rubocop green.

### Task 14: Measure, check the committed meetings, ship 0.20.25

- [x] Regress against the 0.20.24 baseline: the 10 names lose their "FC" and are out of race (Flegreo's ROSATI newly; the 9 others were already, in a NON CLASSIFICATI section); 5 merged copies elsewhere gain the `out_of_race` warning only (Friuli 4, Cultura dello Sport 2026 1); nothing else changes.
- [x] `compare_db` for the committed meetings among the five PDFs (all five committed): every paired row equal in identity, category, time and team; out of race differs where the DB stores the swim as a ranked one (Flegreo, Lazio ×4, Liguria ×1), FREGOLI and BROIDO are not in the DB. Seen, older than F2: the Liguria 2025 PDF holds the 8 March day only (the DB meeting both days).
- [x] Docs, backlog F2 done, CHANGELOG, version 0.20.25, full suite, commit on `main`; fresh review, one fix pass (the rule moved to `FieldSheet`).

**Done when:** no individual name of any PDF of seasons 242, 252 and 262 ends in "FC" or a category code, the 10 rows are out of race in their LT4, and the regress shows no other change.

## T2. `rake pdf_results:compare_crawl` (0.20.26)

**Diagnosis (2026-12-18, read-only):** `PdfResults::Scoring.call(pdf_lt4, crawl_lt4, limit: nil)` on the Indoor (`results.done/262/2026-11-22-Campionato_Indoor-res-lt4.json` against the FICR crawl `…_Campionato_indoor_open_nuoto_master_-_distanze_speciali_1500mt-lt4.json`) already finds three of the four K items: SICA ANNA MARIA 1952 only in the PDF (K1, `:extra`), 10 categories that differ, the crawl one band younger (K3, `:mismatches`), 72 pairs with names, teams, times and 1972 laps equal. What it cannot say: the crawl has no rank in any pair (K2: a truth value nil is not compared, the rank measure reads "n/s"; the same hides 4 pairs whose crawl has no time), and the event genders (K4: the PDF files 1500SL as M (55) and F (18), the crawl as X (72); Scoring keys events by code alone, the bucket kept on each entry). `score` prints the measures for an extraction against a truth; the operator needs the `compare_db` shape instead.

### Task 15: `PdfResults::CrawlComparison` and the rake task

**Files:** Modify `app/strategies/pdf_results/scoring.rb` (each measure's stat gets `no_truth: 0`), `scoring/comparer.rb` (`compare`: a truth value nil with a candidate value counts `no_truth`), `lib/tasks/pdf_results.rake` (task `compare_crawl`). Create `app/strategies/pdf_results/crawl_comparison.rb`, `crawl_comparison/formatter.rb`. Tests: `spec/strategies/pdf_results/scoring_spec.rb`, `crawl_comparison_spec.rb` (small LT4 hashes), `spec/tasks/pdf_results_compare_crawl_rake_spec.rb` (the extraction stubbed, as the `compare_db` one).

**Interfaces:**
- `PdfResults::CrawlComparison.call(pdf_lt4, crawl_lt4)` (parsed LT4 hashes) → `Report` (Data: `rows` { 'Individual results' / 'Relays' => { pdf:, crawl:, paired:, only_pdf:, only_crawl: } }, `fields` { label => { compared:, equal:, different:, crawl_empty: } } for time, category, rank, gender, team, name, DSQ, laps, relay time, `differences` [{ field:, who:, pdf:, crawl: }] (Scoring's mismatches but the duplicated `dsq_recall`), `only_pdf`, `only_crawl` (labels), `notes` (a field the crawl leaves empty in every pair; event codes whose genders differ: "1500SL: PDF F, M / crawl X"); `#to_h` for `out=`.
- `CrawlComparison::Formatter.call(report, limit: 30)` → text: rows table, fields table, notes, differences grouped by field (times as m'ss.hh), only in the PDF, only in the crawl; each list cut to `limit` (nil: all).
- `bin/rails pdf_results:compare_crawl pdf=<result PDF | PDF LT4> crawl=<crawl LT4> [limit=<n>|all] [out=<file.json>]`, read-only: a `.pdf` is extracted into a temporary folder with the season of its `pdfs/` or `pdfs.done/` folder, as `compare_db` does; exit 1 on a missing file or a failed extraction.

- [x] Tests first, RED: `no_truth` counted (crawl without rank, PDF with one) and `score` output unchanged; `CrawlComparison` on two small LT4s gives the rows, fields, a category difference, the rank note, the gender note, one row only in the PDF; the rake task extracts a `pdfs.done/<season>` PDF into a temporary folder with its season, and reads a `.json` as it is.
- [x] Implement; specs and rubocop green.

### Task 16: Measure on the Indoor, ship 0.20.26

- [x] `bin/rails pdf_results:compare_crawl pdf=crawler/data/results.done/262/2026-11-22-Campionato_Indoor-res-lt4.json crawl=…` and with `pdf=` the PDF itself: SICA ANNA MARIA only in the PDF; no crawl rank in any of the 72 pairs (68 PDF ranks); 10 category differences; 1500SL PDF F, M / crawl X.
- [x] Docs (`result_extraction.md` next to `compare_db`), backlog T2 done, CHANGELOG, version 0.20.26, full suite, commit on `main`; fresh review, one fix pass (FIN crawl working copies read, a "PDF empty" column).

**Done when** (design): the Indoor shows the differences the backlog lists for K1-K4 (one swimmer missing from the crawl, every crawl rank empty, ten categories one band younger, one mixed crawl event against one per gender).

---

## Later deliveries (planned when they start)

Each starts with its diagnosis on the real PDFs (read-only), then gets its tasks here, in the shape above:

- **F1**: planned above (Tasks 11-12).
- **F2**: duplicate swims cleared with F6 (0.20.23); the rest planned above (Tasks 13-14).
- **F6 + F3**: planned above (Tasks 9-10).
- **T2**: planned above (Tasks 15-16).

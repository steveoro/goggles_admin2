# Files tab Archive / Move back + clean-up of leftover manifests and result PDFs — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Archive / Move back buttons on the Sources Files tab, the clean-up's `:edited` fix, four new clean-up rules
(duplicate manifests, committed leftovers, committed result PDFs, copies of archived PDFs) and a crawler ledger that
knows archived PDFs.

**Architecture:** One move path: every Archive / Move back is a one-file run of the clean-up machinery
(`Sources::Cleanup::Mover`, `RunFolder`, `ApplyLock`, `Safety`) driven by a new `Sources::Archive` service that groups
the files moving together. The clean-up page gets the new rules in `Sources::Cleanup::Plan` / `Apply`. The crawler
(Node) keeps a second map of archived PDFs in `downloads.json`.

**Tech Stack:** Rails 8.1 / Ruby 3.4, RSpec, HAML, i18n en/it; Node + mocha for `crawler/`.

**Spec:** `docs/plans/done/files-archive-design.md` (approved 2026-12-14).

## Global Constraints

- Release **0.20.18** (`lib/version.rb` PATCH '18', BUILD '20261214'; take the next free number if one was taken
  meanwhile), CHANGELOG entry on top.
- Work on `main`, uncommitted: Steve commits releases himself (no commit step in this plan).
- Nothing deleted or overwritten: every move through `Sources::Cleanup::Mover` (hard link + unlink, never clobbers).
- Every path through `Sources::FileGuard` (inside `crawler/data`); never a `.sql` file; never `pdfs/<s>/downloads.json`.
- Folder pairs, season subfolders only (`<top>/<digits>/<file>`): `results.new`↔`results.done`, `manifests`↔`manifests.done`,
  `pdfs`↔`pdfs.done`, `calendar.new`↔`calendar.done`. Dated / backup copies never take part.
- `.done` = used, no reprocessing; `.backup` (`results.backup/<s>/<run>/duplicates/...`) = sure duplicates.
- Different content under a taken name: never moved, reported (`:name_collision`).
- Ops events never fail a move (`Ops.record_event!`); i18n en + it for every new key (`spec/i18n_parity_spec.rb`).
- Specs: temp data roots only (the Mover's `Outbox.guard_test_path!` refuses the real `crawler/data`), FFaker names for
  swimmers, `# frozen_string_literal: true` in every Ruby file; crawler tests in temp folders.
- Coordinator-only full suite; targeted specs per task. Never alongside goggles_main Cucumber.
- Rubocop clean on touched Ruby files, haml-lint clean on touched templates (old offenses left as they are).

## Review Focus

1. Look-alike bases: `X` vs `X-res` (crawl and PDF extraction of one meeting), a base that is a prefix of another, FIN
   names with `°`, `^`, commas, brackets and spaces — a set must never take a file of another base (Task 1 tests).
2. A file changed, renamed or gone between the page render and the click: the run re-groups and re-checks everything
   at click time and moves nothing on any refusal (Task 4 tests).
3. A clean-up apply, a crawl of the same meeting, or a prepare / lease on the same base at the time of the click:
   refused with a reason, nothing moved (Task 4 tests; `ApplyLock` shared with the clean-up apply).
4. A leftover whose set is active again (a PDF re-import writing a new LT4 and `.orig` backups in `results.new`): not a
   leftover, no button, not in `:committed_leftover` (Tasks 1 and 6 tests).
5. The crawler ledger missing, corrupt or without the `archived` map, and a PDF republished with other content under an
   archived name (Task 8 tests).

---

### Task 1: Folder pairs and file groups

**Files:**
- Create: `app/services/sources/archive.rb`, `app/services/sources/archive/group.rb`
- Test: `spec/services/sources/archive/group_spec.rb`, `spec/services/sources/archive_spec.rb`

**Interfaces:**
- Produces:
  - `Sources::Archive::PAIRS` = `{ 'results.new' => 'results.done', 'manifests' => 'manifests.done', 'pdfs' => 'pdfs.done', 'calendar.new' => 'calendar.done' }`
  - `Sources::Archive.done_folder_for(relative) -> String | nil` ('results.new/262/x.json' → 'results.done/262'; nil
    unless `<working top>/<digits>/<file>`); `Sources::Archive.working_folder_for(relative) -> String | nil` (reverse);
    `Sources::Archive.season_of(relative) -> Integer | nil`.
  - `Sources::Archive::Group = Data.define(:kind, :base, :main, :members)`; kind ∈ `:results_set :leftover :manifest
    :result_pdf :calendar`; `main`/`members` relative paths (main first, then the others sorted).
  - `Sources::Archive::Group.for(relative, data_root:) -> Group | nil` (nil = no button).
  - `Sources::Archive::Group::NAME_RE` = `/\A(?<base>.+?)(?<lt4>-lt4)?(?<phase>-phase\d+)?(?<backup>\.orig(?:-\d+)?|\.committed)?\.(?<ext>json|log)\z/`

- [ ] **Step 1: Write the failing tests** (`spec/services/sources/archive_spec.rb`, `.../archive/group_spec.rb`, temp
  data root via `Dir.mktmpdir`, files written by a local `write(relative)` helper)

```ruby
it 'maps a working season folder to its .done sibling and back, nothing else' do
  expect(Sources::Archive.done_folder_for('results.new/262/x.json')).to eq('results.done/262')
  expect(Sources::Archive.done_folder_for('pdfs/262/x.pdf')).to eq('pdfs.done/262')
  expect(Sources::Archive.working_folder_for('manifests.done/262/manifest-x.pdf')).to eq('manifests/262')
  expect(Sources::Archive.done_folder_for('results.done.2024/262/x.json')).to be_nil
  expect(Sources::Archive.done_folder_for('results.new/misc/x.json')).to be_nil
  expect(Sources::Archive.done_folder_for('results.new/262/sub/x.json')).to be_nil
end

it 'groups a results set on its exact base (X and X-res stay apart)' do
  %w[X.json X-lt4.json X-lt4-phase1.json X-lt4-phase5.json X-lt4.orig.json X-lt4.orig-2.json X-lt4-phase5.orig.json X-lt4.log
     X-res-lt4.json X-res-lt4.log X-resto.json].each { |name| write("results.new/262/#{name}") }
  group = Sources::Archive::Group.for('results.new/262/X.json', data_root:)
  expect(group).to have_attributes(kind: :results_set, base: 'X', main: 'results.new/262/X.json')
  expect(group.members.map { File.basename(_1) }).to eq(%w[X.json X-lt4-phase1.json X-lt4-phase5.json X-lt4-phase5.orig.json
                                                          X-lt4.json X-lt4.log X-lt4.orig-2.json X-lt4.orig.json])
  expect(Sources::Archive::Group.for('results.new/262/X-res-lt4.json', data_root:).members.map { File.basename(_1) })
    .to eq(%w[X-res-lt4.json X-res-lt4.log])
end

it 'offers no group for a phase file, a backup or a log of an active set, an SQL script or the PDF ledger' do
  %w[results.new/262/X.json results.new/262/X-lt4-phase1.json results.new/262/X-lt4.log results.new/262/0001-X-lt4.sql
     pdfs/262/downloads.json].each { write(_1) }
  %w[results.new/262/X-lt4-phase1.json results.new/262/X-lt4.log results.new/262/0001-X-lt4.sql pdfs/262/downloads.json]
    .each { |relative| expect(Sources::Archive::Group.for(relative, data_root:)).to be_nil }
end

it 'treats a backup or log whose set is in results.done (none left in results.new) as a leftover, alone' do
  %w[results.done/262/Y-lt4.json results.new/262/Y-lt4.log results.new/262/Y-lt4.orig.json].each { write(_1) }
  expect(Sources::Archive::Group.for('results.new/262/Y-lt4.log', data_root:))
    .to have_attributes(kind: :leftover, base: 'Y', members: ['results.new/262/Y-lt4.log'])
  write('results.new/262/Y-lt4.json') # (a re-import made the set active again)
  expect(Sources::Archive::Group.for('results.new/262/Y-lt4.log', data_root:)).to be_nil
end

it 'groups a manifest with its TXT, a result PDF with its TXT / LOG siblings, a calendar CSV alone, also in .done' do
  %w[manifests/262/manifest-M°.pdf manifests/262/manifest-M°.txt pdfs.done/262/R-res.pdf pdfs.done/262/R-res.txt
     pdfs.done/262/R-res.log calendar.new/262/20261108-262-2-FIN-calendar.csv].each { write(_1) }
  expect(Sources::Archive::Group.for('manifests/262/manifest-M°.pdf', data_root:).members.size).to eq(2)
  expect(Sources::Archive::Group.for('pdfs.done/262/R-res.pdf', data_root:)).to have_attributes(kind: :result_pdf)
  expect(Sources::Archive::Group.for('pdfs.done/262/R-res.pdf', data_root:).members.size).to eq(3)
  expect(Sources::Archive::Group.for('calendar.new/262/20261108-262-2-FIN-calendar.csv', data_root:).kind).to eq(:calendar)
  expect(Sources::Archive::Group.for('manifests/262/manifest-M°.txt', data_root:)).to be_nil
end
```

- [ ] **Step 2: Run them to see them fail**

Run: `bundle exec rspec spec/services/sources/archive_spec.rb spec/services/sources/archive/group_spec.rb`
Expected: FAIL, `uninitialized constant Sources::Archive`.

- [ ] **Step 3: Implement `Sources::Archive` and `Sources::Archive::Group.for(relative, data_root:)`**

Group rules (directory listed once per call; names parsed with `NAME_RE`, members are the files of the same folder
whose parsed base equals the clicked file's base):
- results folders: the clicked file is a *source* (no phase, no backup, `.json`) → `:results_set` with every member;
  in `results.new` a phase / backup / log file → nil while the folder holds a source or phase file of the base, else
  `:leftover` (alone) when `results.done/<s>` has `<base>.json` or `<base>-lt4.json`, else nil; in `results.done` only a
  source gets a group.
- manifests: `*.pdf` → `:manifest` with `<name>.txt` when present; anything else nil.
- pdfs: `*.pdf` → `:result_pdf` with `<name>.txt`, `<name>.log` and `<name up to the first dot>.log` when present (as
  `Plan#pdf_siblings`); anything else nil.
- calendars: `*.csv` → `:calendar`; anything else nil.
- `.sql` and files not exactly in a paired season folder → nil.

- [ ] **Step 4: Run them to see them pass** (same command). Expected: PASS.

---

### Task 2: The `:edited` protection stops at the commit (C.1)

**Files:**
- Modify: `app/services/sources/cleanup/safety.rb` (`source_refusal`)
- Test: `spec/services/sources/cleanup/plan_spec.rb`, `spec/services/season_board/crawl_output_spec.rb`

**Interfaces:** Produces: `Safety#base_refusal(base)` returns nil (not `:edited`) for a `committed` row; `:leased`
and `:prepare_busy` unchanged.

- [ ] **Step 1: Write the failing tests**

```ruby
# plan_spec.rb, next to 'keeps a source recording operator edits'
it 'archives the manifest of a committed meeting whose steps recorded edits (the protection stops at the commit)' do
  old_file('manifests', 'manifest-m.pdf', '%PDF')
  source = FactoryBot.create(:ops_pipeline_source, season_id: 262, base: 'm', stage: 'committed')
  FactoryBot.create(:ops_phase_verdict, pipeline_source: source, phase: 1, status: 'clean', checked_at: Time.current,
                                        operator_edited_at: Time.current)
  expect(item_for('manifest-m.pdf')).to have_attributes(rule: :pending_manifest, action: :archive)
end

# crawl_output_spec.rb, after 'skips a base that is leased, being prepared, edited or in review'
it 'tidies the fresh output of a committed meeting whose steps recorded edits' do
  source = FactoryBot.create(:ops_pipeline_source, season_id: 262, base: 'm', stage: 'committed')
  FactoryBot.create(:ops_phase_verdict, pipeline_source: source, operator_edited_at: Time.current)
  expect(skipped_reason).to be_nil
end
```
(use the helpers each spec already has: `item_for` / `refusal_for` in plan_spec — add `item_for` if missing, mirroring
`refusal_for`; `skipped_reason` in crawl_output_spec, with the setup of the neighbouring example.)

- [ ] **Step 2: Run them to see them fail**

Run: `bundle exec rspec spec/services/sources/cleanup/plan_spec.rb spec/services/season_board/crawl_output_spec.rb`
Expected: the two new examples FAIL with `:edited`.

- [ ] **Step 3: Implement**: in `source_refusal`, after the `:prepare_busy` line, `return nil if row.stage == 'committed'`;
  update the class notes (`#base_refusal`: "records operator edits (:edited, never for a committed source)").

- [ ] **Step 4: Run them to see them pass** (same command; every older example still passes). Expected: PASS.

---

### Task 3: Moving out of the `.done` folders, the archive record, the narrower safety checks

**Files:**
- Modify: `app/services/sources/cleanup.rb`, `app/services/sources/cleanup/mover.rb`, `app/services/sources/cleanup/safety.rb`
- Create: `app/services/sources/archive/journal.rb`
- Test: `spec/services/sources/cleanup/mover_spec.rb`, `spec/services/sources/archive/journal_spec.rb`,
  `spec/services/sources/cleanup/safety_spec.rb` (new)

**Interfaces:**
- Consumes: `Sources::Archive::PAIRS` (Task 1).
- Produces:
  - `Sources::Cleanup.done_path_refusal(real, guard:) -> Symbol | nil`: `:sql_file`, `:not_cleanable` unless
    `<PAIRS value>/<digits>/<file>`, else nil.
  - `Sources::Cleanup::Mover.new(guard:, run_folder:, allowed_protected: [], from_done: false)`: with `from_done` the
    source check is `done_path_refusal` (plus `:symlink`) instead of `path_refusal`.
  - `Sources::Cleanup::REASONS` += `:committing :not_archivable :committed_set`.
  - `Safety#busy_base_refusal(base) -> Symbol | nil`: `:ops_unavailable`, `:prepare_busy` (pending run / subject),
    `:leased`, `:committing` (stage `committing`); never `:edited` / `:in_review`.
  - `Safety#busy_file_refusal(path) -> Symbol | nil`: `:busy_activity` when a busy activity entry or a pending extraction
    run names the file (the existing private `busy_file?`), else nil. No age, no path rules.
  - `Safety#file_refusal(path, check_age: true, allowed_protected: [])`: a `path_refusal` listed in `allowed_protected`
    is lifted.
  - `Sources::Archive::Journal.new(data_root:, season_id:)`, `#archived_by_button?(relative) -> Boolean`: true when the
    latest line naming `relative` in `results.backup/<s>/archive-*/MOVES.txt` and `moveback-*/MOVES.txt` (by time) is an
    archive line whose destination is `relative`.

- [ ] **Step 1: Write the failing tests**

```ruby
# mover_spec.rb
it 'moves a file out of a .done folder only when built for it (from_done), never an SQL script' do
  done = write('pdfs.done/262/a-res.pdf')
  expect(mover.call(done, dir: File.join(data_dir, 'pdfs/262'))).to have_attributes(status: :skipped, reason: :file_policy)
  back = mover(from_done: true, prefix: 'moveback-')
  expect(back.call(done, dir: File.join(data_dir, 'pdfs/262'))).to have_attributes(status: :moved)
  sql = write('results.done/262/0001-x-lt4.sql')
  expect(back.call(sql, dir: File.join(data_dir, 'results.new/262'))).to have_attributes(status: :skipped, reason: :sql_file)
end

# journal_spec.rb
it 'says whether the latest record of a results.done file is an Archive into it' do
  journal_line('archive-20261214-100000', '2026-12-14T10:00:00Z', 'moved', 'results.new/262/X.json -> results.done/262/X.json')
  expect(described_class.new(data_root:, season_id: 262).archived_by_button?('results.done/262/X.json')).to be(true)
  journal_line('moveback-20261214-110000', '2026-12-14T11:00:00Z', 'moved', 'results.done/262/X.json -> results.new/262/X.json')
  expect(described_class.new(data_root:, season_id: 262).archived_by_button?('results.done/262/X.json')).to be(false)
  expect(described_class.new(data_root:, season_id: 262).archived_by_button?('results.done/262/Z.json')).to be(false)
end

# safety_spec.rb
it 'busy_base_refusal refuses a lease, a pending run and a commit in progress, never edits or review' do
  source = FactoryBot.create(:ops_pipeline_source, season_id: 262, base: 'm', stage: 'needs_review')
  FactoryBot.create(:ops_phase_verdict, pipeline_source: source, operator_edited_at: Time.current)
  expect(safety.busy_base_refusal('m')).to be_nil
  source.update!(stage: 'committing')
  expect(safety.busy_base_refusal('m')).to eq(:committing)
  source.update!(stage: 'new', lease_owner: 'job:1', lease_expires_at: 5.minutes.from_now)
  expect(safety.busy_base_refusal('m')).to eq(:leased)
end
```
(`write(relative, content = '')`: the mover spec's file writer, added if missing; `journal_line(folder, time, status, move)` appends a MOVES.txt line in `results.backup/262/<folder>/`; `safety` is a
`Safety` on a temp data root with `crawler_status:` idle, as `cleanup_fixtures.rb` builds them.)

- [ ] **Step 2: Run them to see them fail**

Run: `bundle exec rspec spec/services/sources/cleanup/mover_spec.rb spec/services/sources/archive/journal_spec.rb spec/services/sources/cleanup/safety_spec.rb`
Expected: FAIL (`unknown keyword: :from_done`, missing `Journal`, missing `busy_base_refusal`).

- [ ] **Step 3: Implement** the interfaces above; add the three reasons to `REASONS` with en/it copy under
  `sources.cleanup.reasons` (`committing`: "a commit of this source is running", `not_archivable`: "this file has no
  Archive / Move back here", `committed_set`: "archived by a commit: it never moves back").

- [ ] **Step 4: Run them to see them pass** (same command, plus `spec/i18n_parity_spec.rb`). Expected: PASS.

---

### Task 4: `Sources::Archive::Run` — one Archive or Move back

**Files:**
- Create: `app/services/sources/archive/run.rb`
- Modify: `config/locales/sources_cleanup.{en,it}.yml` (`ops.events.sources.file_archived` / `file_moved_back`)
- Test: `spec/services/sources/archive/run_spec.rb`

**Interfaces:**
- Consumes: `Group.for`, `Archive.done_folder_for` / `working_folder_for` (Task 1); `Mover(from_done:, allowed_protected:)`,
  `Journal`, `Safety#busy_base_refusal` / `#busy_file_refusal` / `#fin_refusal` (Task 3); `ApplyLock`, `RunFolder(prefix:)`;
  `SeasonBoard::DiskIndex#fin_event_id_for_base`; `DataFix::CommitArchiver.purge_staging_rows(path)`.
- Produces:
  - `Sources::Archive::Run.new(relative:, direction:, data_root: Sources.data_root, now: Time.current)`; direction
    `:archive | :move_back`; `#call -> Result`.
  - `Sources::Archive::Run::Result = Data.define(:status, :reason, :group, :outcomes, :run_dir, :error)`; status
    `:done | :refused | :failed`; `reason` a `Cleanup::REASONS` symbol when refused; `run_dir` relative or nil;
    `#destination` (the `.done` or working folder, relative).
  - Events `sources.file_archived` / `sources.file_moved_back` (actor 'operator', `subject_type: 'source_file'`,
    `subject_key:` main relative, data `moves` [[from, to]...], `run_dir`, `duplicates`, `error`; level error when failed).

- [ ] **Step 1: Write the failing tests** (temp data root; `ApplyLock.lock_dir` set to a temp dir; Ops test DB)

```ruby
it 'archives a results set as a whole, purges its staged rows and records the move' do
  %w[X.json X-lt4.json X-lt4-phase1.json X-lt4.orig.json].each { write("results.new/262/#{_1}") }
  staged = FactoryBot.create(:data_import_meeting_individual_result, phase_file_path: data_root.join('results.new/262/X-lt4.json').to_s)
  result = run('results.new/262/X.json', :archive)
  expect(result).to have_attributes(status: :done, destination: 'results.done/262')
  expect(Dir.children(data_root.join('results.done/262')).sort).to eq(%w[X-lt4-phase1.json X-lt4.json X-lt4.orig.json X.json])
  expect(Dir.children(data_root.join('results.new/262'))).to be_empty
  expect(GogglesDb::DataImportMeetingIndividualResult.exists?(staged.id)).to be(false)
  expect(File.read(data_root.join(result.run_dir, 'MOVES.txt')).lines.size).to eq(4)
  expect(result.run_dir).to start_with('results.backup/262/archive-')
  expect(Ops::Event.where(kind: 'sources.file_archived').count).to eq(1)
end

it 'archives a set in review or with edits, refuses one leased, being prepared or committing (nothing moves)' do
  write('results.new/262/X.json')
  source = FactoryBot.create(:ops_pipeline_source, season_id: 262, base: 'X', stage: 'committing')
  expect(run('results.new/262/X.json', :archive)).to have_attributes(status: :refused, reason: :committing)
  expect(data_root.join('results.new/262/X.json')).to exist
  source.update!(stage: 'needs_review')
  expect(run('results.new/262/X.json', :archive).status).to eq(:done)
end

it 'sends an identical copy to the duplicates folder and refuses a different file under a taken name' do
  write('manifests/262/manifest-M.pdf', 'A'); write('manifests.done/262/manifest-M.pdf', 'A')
  write('manifests/262/manifest-N.pdf', 'B'); write('manifests.done/262/manifest-N.pdf', 'C')
  expect(run('manifests/262/manifest-M.pdf', :archive).outcomes.first).to have_attributes(status: :duplicate)
  expect(run('manifests/262/manifest-N.pdf', :archive)).to have_attributes(status: :refused, reason: :name_collision)
  expect(data_root.join('manifests/262/manifest-N.pdf')).to exist
end

it 'moves back a PDF, and a results set only when the Archive button put it there' do
  write('pdfs.done/262/R-res.pdf'); write('results.done/262/C.json') # (C: put there by a commit)
  expect(run('pdfs.done/262/R-res.pdf', :move_back)).to have_attributes(status: :done, destination: 'pdfs/262')
  expect(run('results.done/262/C.json', :move_back)).to have_attributes(status: :refused, reason: :committed_set)
  write('results.new/262/X.json')
  run('results.new/262/X.json', :archive)
  expect(run('results.done/262/X.json', :move_back).status).to eq(:done)
end

it 'refuses any name taken on a Move back, a group-less file, and a click while a clean-up apply holds the season' do
  write('calendar.done/262/c.csv', 'A'); write('calendar.new/262/c.csv', 'A')
  expect(run('calendar.done/262/c.csv', :move_back)).to have_attributes(status: :refused, reason: :name_collision)
  write('results.new/262/0001-X-lt4.sql')
  expect(run('results.new/262/0001-X-lt4.sql', :archive)).to have_attributes(status: :refused, reason: :not_archivable)
  Sources::Cleanup::ApplyLock.new(262).synchronize do
    expect(run('calendar.done/262/c.csv', :move_back)).to have_attributes(status: :refused, reason: :apply_running)
  end
end

it 'refuses a file gone since the page was shown, and a set whose meeting is being crawled' do
  expect(run('results.new/262/gone.json', :archive)).to have_attributes(status: :refused, reason: :missing)
  write('results.new/262/X.json')
  allow_any_instance_of(Sources::Cleanup::Safety).to receive(:fin_refusal).and_return(:busy_activity) # rubocop:disable RSpec/AnyInstance
  expect(run('results.new/262/X.json', :archive)).to have_attributes(status: :refused, reason: :busy_activity)
  expect(data_root.join('results.new/262/X.json')).to exist
end
```

- [ ] **Step 2: Run them to see them fail**

Run: `bundle exec rspec spec/services/sources/archive/run_spec.rb`
Expected: FAIL, `uninitialized constant Sources::Archive::Run`.

- [ ] **Step 3: Implement `Run#call`** in this order (any refusal returns before the first move):
  1. `:ops_unavailable` unless `Ops.safely(false) { Ops.available? }`;
  2. `ApplyLock.new(season).synchronize { ... }` (false → `:apply_running`);
  3. the file must exist (`:missing`), then `Group.for` at click time (nil → `:not_archivable`); for `:move_back` of a `:results_set`, `Journal#archived_by_button?(main)`
     (false → `:committed_set`); `:archive` needs a `done_folder_for`, `:move_back` a `working_folder_for` (else `:not_archivable`);
  4. `Safety.new(season_id:, data_root:, now:, holds_apply_lock: true)`: for `:results_set` / `:leftover`
     `busy_base_refusal(base)` and `fin_refusal(disk.fin_event_id_for_base(base))`; every member `busy_file_refusal`;
     `:result_pdf` also `pdf_scan_refusal(main)`. (No `run_refusal`: a crawl of another meeting never blocks the click.)
  5. collisions of every member at the destination (`Mover#collision`): Archive refuses `:different`, Move back refuses any;
  6. moves, main first: Archive `Mover.new(guard:, run_folder: RunFolder.new(..., prefix: 'archive-'), allowed_protected: Cleanup::PROTECTED_NAMES.keys)`
     `.call(member, dir: destination, duplicate_origin: <working top>)`; Move back `Mover.new(..., from_done: true)` with
     prefix `'moveback-'` and no `duplicate_origin`; a `StandardError` stops the run (`:failed`, files not reached stay);
  7. Archive of a `:results_set`: `DataFix::CommitArchiver.purge_staging_rows(abs)` for each source member's former
     absolute path (`X.json`, `X-lt4.json`);
  8. `SeasonBoard::Snapshot.invalidate!(season)` + `SeasonBoard::Notifier.ping` (rescued, logged);
  9. the event (rescued inside `Ops.record_event!`).

- [ ] **Step 4: Run them to see them pass** (same command, plus `spec/i18n_parity_spec.rb`). Expected: PASS.

---

### Task 5: Files tab buttons

**Files:**
- Modify: `config/routes.rb`, `app/controllers/sources/files_controller.rb`, `app/helpers/sources_helper.rb`,
  `app/views/sources/files/_actions.html.haml`, `config/locales/sources.{en,it}.yml`
- Create: `spec/requests/sources/files_archive_spec.rb`

**Interfaces:**
- Consumes: `Group.for`, `Journal`, `Run` (Tasks 1, 3, 4).
- Produces:
  - routes `post 'files/archive', to: 'files#archive', as: 'file_archive'` and
    `post 'files/move_back', to: 'files#move_back', as: 'file_move_back'` (params `path`, `return_to`);
  - helper `sources_archive_button(entry) -> [direction, Group, destination] | nil` (one `Journal` per season per
    request, memoized; Move back of a `:results_set` only when `archived_by_button?`);
  - copy `sources.files.actions.{archive,move_back}`, `sources.files.{archive_confirm,move_back_confirm}` (`%{files}`,
    `%{folder}`), `sources.files.{archived,moved_back}` (`%{name}`, `%{folder}`), `sources.files.archive_refused`
    (`%{reason}`), and the root note / read-only alert saying `pdfs.done` allows only Move back.

- [ ] **Step 1: Write the failing request specs** (`include_context 'with a Sources data root'`)

```ruby
it 'shows Archive on a source and a manifest, not on a phase file, and archives with a notice' do
  write_data('results.new/262/X.json', '{}'); write_data('results.new/262/X-lt4-phase1.json', '{}')
  get sources_files_path(dir: 'results.new/262')
  expect(html.css('form[action="/sources/files/archive"] input[name="path"]').map { _1['value'] }).to eq(['results.new/262/X.json'])
  expect(html.at_css('form[action="/sources/files/archive"]')['data-turbo-confirm']).to include('X-lt4-phase1.json', 'results.done/262')
  post sources_file_archive_path, params: { path: 'results.new/262/X.json' }
  expect(response).to redirect_to(sources_files_path(dir: 'results.new/262'))
  expect(flash[:notice]).to include('results.done/262')
  expect(data_root.join('results.done/262/X-lt4-phase1.json')).to exist
end

it 'shows Move back in pdfs.done (no other action there) and moves the PDF back' do
  write_data('pdfs.done/262/R-res.pdf', '%PDF')
  get sources_files_path(dir: 'pdfs.done/262')
  expect(html.css('form[action="/sources/files/move_back"]').size).to eq(1)
  expect(html.css('form[action="/sources/files"] button.btn-outline-danger')).to be_empty
  post sources_file_move_back_path, params: { path: 'pdfs.done/262/R-res.pdf' }
  expect(data_root.join('pdfs/262/R-res.pdf')).to exist
end

it 'offers no Move back on a set a commit archived, and says why a refused click did nothing' do
  write_data('results.done/262/C.json', '{}')
  get sources_files_path(dir: 'results.done/262')
  expect(html.css('form[action="/sources/files/move_back"]')).to be_empty
  post sources_file_move_back_path, params: { path: 'results.done/262/C.json' }
  expect(flash[:warning]).to include(I18n.t('sources.cleanup.reasons.committed_set'))
  expect(data_root.join('results.done/262/C.json')).to exist
end

it 'refuses a path outside the data root' do
  post sources_file_archive_path, params: { path: '../outside.json' }
  expect(flash[:warning]).to be_present
end
```

- [ ] **Step 2: Run them to see them fail**

Run: `bundle exec rspec spec/requests/sources/files_archive_spec.rb`
Expected: FAIL (`undefined method 'sources_file_archive_path'`).

- [ ] **Step 3: Implement**: the two routes; `FilesController#archive` / `#move_back` resolve `params[:path]` through
  `file_guard` (refusal → `refuse_back`), call `Run`, flash notice (`archived` / `moved_back`) or warning
  (`archive_refused` with `t("sources.cleanup.reasons.#{reason}")`), redirect `see_other` to
  `safe_return_to(<listing of the file's former folder>)`; the partial renders the button (`fa-box-archive` /
  `fa-rotate-left`, `btn-outline-secondary`, `button_to` with `form: { data: { turbo_confirm: ... } }`) and its guard
  becomes `edit || rename || delete || archive`; the confirmation lists the member names (first 10, then "+N").

- [ ] **Step 4: Run them to see them pass**

Run: `bundle exec rspec spec/requests/sources/files_archive_spec.rb spec/requests/sources/files_spec.rb spec/i18n_parity_spec.rb spec/services/shell/navigation_spec.rb`
Expected: PASS. Then `bundle exec haml-lint app/views/sources/files/_actions.html.haml` clean.

---

### Task 6: Clean-up rules for manifests and leftovers

**Files:**
- Modify: `app/services/sources/cleanup/plan.rb`, `app/services/sources/cleanup/apply.rb`,
  `config/locales/sources_cleanup.{en,it}.yml` (`rules.*`, the intro lines, the undo line)
- Test: `spec/services/sources/cleanup/plan_spec.rb`, `spec/services/sources/cleanup/apply_spec.rb`

**Interfaces:**
- Consumes: `Group` (`:leftover`, Task 1), `Safety#file_refusal(allowed_protected:)` (Task 3).
- Produces: `Plan::RULES` += `:duplicate_manifest :committed_leftover`;
  - `:duplicate_manifest` items: action `:move`, destination `<backup placeholder>/duplicates/manifests/<name>`,
    `companion:` its `.txt`, `keep:` the archived name; checked before rule (b), for linked and unlinked meetings alike;
    refusals: `fin_refusal`, `file_refusal(path)`;
  - `:committed_leftover` items: action `:archive`, destination `results.done/<s>/<name>` (identical there →
    `<backup placeholder>/duplicates/results.new/<name>`, `duplicate: true`; different → refused `:name_collision`);
    refusals: `base_refusal(base)`, `file_refusal(path, allowed_protected: %i[backup_copy commit_log])`;
  - `Apply`: `:duplicate_manifest` → `@mover.to_backup(path, subfolder: 'duplicates/manifests')` then its `.txt`;
    `:committed_leftover` → a second mover with `allowed_protected: %i[backup_copy commit_log]`,
    `.call(path, dir: results.done/<s>, duplicate_origin: 'results.new')`; `item_base` gives the leftover's base; the
    event counts gain `'results_done'`.

- [ ] **Step 1: Write the failing tests**

```ruby
# plan_spec.rb
it 'sends a manifest identical to one archived under another name to the duplicates folder, linked or not' do
  old_file('manifests', 'manifest-old_name.pdf', '%PDF same')
  old_file('manifests.done', 'manifest-new_name.pdf', '%PDF same')
  expect(item_for('manifest-old_name.pdf')).to have_attributes(rule: :duplicate_manifest, keep: 'manifest-new_name.pdf',
                                                               destination: end_with('/duplicates/manifests/manifest-old_name.pdf'))
end

it 'moves the leftovers of a committed set to results.done, never those of an active one' do
  old_json('results.done', 'c-lt4.json', lt4_hash(fin_id:))
  old_file('results.new', 'c-lt4.log', 'log'); old_file('results.new', 'c-lt4.orig.json', '{}')
  old_file('results.new', 'a-lt4.log', 'log'); old_json('results.new', 'a-lt4.json', lt4_hash(fin_id:))
  expect(item_for('c-lt4.log')).to have_attributes(rule: :committed_leftover, action: :archive, destination: 'results.done/262/c-lt4.log')
  expect(item_for('c-lt4.orig.json')).to have_attributes(rule: :committed_leftover)
  expect(item_for('a-lt4.log')).to be_nil
end

# apply_spec.rb
it 'applies both rules: the duplicate manifest to the backup folder with its TXT, the leftover next to its set' do
  # same files as above, then Apply with the plan digest
  expect(File).to exist(File.join(data_dir, 'results.done/262/c-lt4.log'))
  expect(Dir.glob(File.join(data_dir, 'results.backup/262/cleanup-*/duplicates/manifests/manifest-old_name.pdf'))).to be_present
end
```

- [ ] **Step 2: Run them to see them fail**

Run: `bundle exec rspec spec/services/sources/cleanup/plan_spec.rb spec/services/sources/cleanup/apply_spec.rb`
Expected: the new examples FAIL (no such rules).

- [ ] **Step 3: Implement** the rules and copy (rules: "manifest PDF identical to one already archived (other name)",
  "log or backup of a committed meeting (goes next to it)"; intro lines for both; the undo line adds "from
  results.done/<s>/ to results.new/<s>/ for the logs and backups").

- [ ] **Step 4: Run them to see them pass** (same command, plus `spec/requests/sources/cleanups_spec.rb spec/i18n_parity_spec.rb`).
  Expected: PASS.

---

### Task 7: Clean-up rules for result PDFs

**Files:**
- Modify: `app/services/sources/cleanup/plan.rb`, `app/services/sources/cleanup/apply.rb`, `config/locales/sources_cleanup.{en,it}.yml`
- Test: `spec/services/sources/cleanup/duplicate_pdf_spec.rb`, `spec/services/sources/cleanup/apply_spec.rb`

**Interfaces:**
- Consumes: `PdfResults::ExtractionPaths.lt4_path_for(pdf)`, `Plan#pdf_siblings`, `Plan#identical_groups`.
- Produces: `Plan::RULES` += `:duplicate_archived_pdf :committed_pdf`, evaluated in `plan_result_pdfs` after
  `:duplicate_pdf`, on the PDFs it left:
  - `:duplicate_archived_pdf`: content equal to a PDF of `pdfs.done/<s>` (size, then SHA-256; any name) → action `:move`,
    destination `<backup placeholder>/pdfs/<name>`, `companions:` siblings, `keep:` `pdfs.done/<s>/<archived name>`;
  - `:committed_pdf`: `<base>-lt4.json` in `results.done/<s>` and not in `results.new/<s>` → action `:archive`,
    destination `pdfs.done/<s>/<name>` (identical there → `<backup placeholder>/duplicates/pdfs/<name>`; different →
    refused `:name_collision`), `companions:` siblings;
  - both refused by `file_refusal` / `pdf_scan_refusal` like `:duplicate_pdf`; the rest stays `:result_pdf`;
  - `Apply`: `:duplicate_archived_pdf` → like `move_duplicate_pdf` without the ledger alias; `:committed_pdf` →
    `@mover.call(pdf, dir: pdfs.done/<s>, duplicate_origin: 'pdfs')` then each sibling the same way; `item_refusal` adds
    `pdf_scan_refusal` for both; the event counts gain `'pdfs_done'`.

- [ ] **Step 1: Write the failing tests**

```ruby
it 'archives the PDF of a committed extraction with its siblings, and keeps one whose extraction is still in results.new' do
  old_file('pdfs', 'done-res.pdf', '%PDF 1'); old_file('pdfs', 'done-res.txt', 'txt')
  old_json('results.done', 'done-res-lt4.json', lt4_hash(fin_id:, results: true))
  old_file('pdfs', 'open-res.pdf', '%PDF 2'); old_json('results.new', 'open-res-lt4.json', lt4_hash(fin_id:, results: true))
  expect(item_for('done-res.pdf')).to have_attributes(rule: :committed_pdf, destination: 'pdfs.done/262/done-res.pdf',
                                                      companions: ['pdfs/262/done-res.txt'])
  expect(item_for('open-res.pdf')).to have_attributes(rule: :result_pdf, action: :list_only)
end

it 'moves a PDF identical to an archived one (other name) to the backup folder' do
  old_file('pdfs', 'old_name-res.pdf', '%PDF same'); old_file('pdfs.done', 'new_name-res.pdf', '%PDF same')
  expect(item_for('old_name-res.pdf')).to have_attributes(rule: :duplicate_archived_pdf, keep: 'pdfs.done/262/new_name-res.pdf')
end
```
plus an `apply_spec.rb` example: after Apply, `pdfs.done/262/done-res.{pdf,txt}` exist, `downloads.json` unchanged.

- [ ] **Step 2: Run them to see them fail**

Run: `bundle exec rspec spec/services/sources/cleanup/duplicate_pdf_spec.rb spec/services/sources/cleanup/apply_spec.rb`
Expected: the new examples FAIL.

- [ ] **Step 3: Implement** the rules and copy (rules: "result PDF of a committed extraction", "result PDF identical to
  an archived one"; intro line: "Result PDFs whose extraction was committed go to pdfs.done; copies of an archived PDF
  go to the backup folder"; the `listed.result_pdf` text says the rest stay because they may carry corrections).

- [ ] **Step 4: Run them to see them pass** (same command, plus `spec/services/sources/cleanup/plan_spec.rb spec/requests/sources/cleanups_spec.rb spec/i18n_parity_spec.rb`).
  Expected: PASS.

---

### Task 8: Crawler ledger: archived PDFs

**Files:**
- Modify: `crawler/server/pdf-ledger.js`
- Test: `crawler/test/pdf-ledger.test.js`

**Interfaces:**
- Produces: `archivedDir(dir) -> String | null` (`<root>/pdfs.done/<season>` when the parent of `dir` is named `pdfs`,
  else null); `syncArchived(dir, ledger) -> boolean`; ledger key `archived` (`{ name: { sha256, size, mtimeMs, aliases } }`,
  optional for `isValidLedger`); `saveResultPdf` action `'archived'` (file: the archived name); both exported.

- [ ] **Step 1: Write the failing tests** (a `describe('archived PDFs')` with `root = mkdtemp`, `dir = root/pdfs/262`,
  `done = root/pdfs.done/262`)

```js
it('drops a download identical to an archived PDF (any name) and records the alias', async () => {
  fs.writeFileSync(path.join(done, 'a-res.pdf'), 'AAA');
  expect(await save('a_renamed-res.pdf', 'AAA')).to.deep.equal({ action: 'archived', file: 'a-res.pdf' });
  expect(fs.readdirSync(dir).sort()).to.deep.equal(['downloads.json']);
  expect(ledger().archived['a-res.pdf'].aliases).to.deep.equal(['a_renamed-res.pdf']);
});

it('downloads a republished PDF (other content under an archived name)', async () => {
  fs.writeFileSync(path.join(done, 'a-res.pdf'), 'AAA');
  expect((await save('a-res.pdf', 'BBB')).action).to.equal('new');
});

it('forgets an archived PDF moved back, and keeps working without pdfs.done or with an old ledger', async () => {
  fs.writeFileSync(path.join(done, 'a-res.pdf'), 'AAA');
  await save('x-res.pdf', 'XXX');
  fs.renameSync(path.join(done, 'a-res.pdf'), path.join(dir, 'a-res.pdf'));
  expect(await save('a2-res.pdf', 'AAA')).to.deep.equal({ action: 'aliased', file: 'a-res.pdf' });
  expect(ledger().archived).to.deep.equal({});
});
```

- [ ] **Step 2: Run them to see them fail**

Run: `cd crawler && npx mocha --exit --require test/support/isolate-status.js test/pdf-ledger.test.js`
Expected: FAIL (action `'new'` instead of `'archived'`).

- [ ] **Step 3: Implement**: `saveResultPdf` calls `syncArchived` after `syncFolder`; the `'archived'` branch comes after
  the `findExistingCopy` branch and before `'new'`; the header comment documents the map and the new action.

- [ ] **Step 4: Run them to see them pass**: `cd crawler && npm test`. Expected: PASS (every older test too).

---

### Task 9: Docs, release, full verification

**Files:**
- Modify: `docs/pdf_processing/result_extraction.md` (archived PDFs), `docs/operator_guide.md` (Sources: **Redundant files** paragraph, the Files tab), `docs/season_board.md`
  (*Redundant files and the clean-up*: the `:edited` fix, the four rules, Archive / Move back), `crawler/README.md` or
  the ledger section of `docs/crawler/` that describes `downloads.json`, `CLAUDE.md` (Sources bullet: `Sources::Archive`,
  Archive / Move back), `CHANGELOG.md`, `lib/version.rb`.

- [ ] **Step 1:** write the docs and the 0.20.18 CHANGELOG entry (what the operator gets: Archive / Move back, the
  edited fix with the season-262 example, the four rules, the crawler ledger; class names in parentheses). The
  operator guide and `docs/pdf_processing/result_extraction.md` say that an archived result PDF is extracted again only
  after a **Move back** (the extraction reads the season from `pdfs/<season>`), e.g. for a re-import correction.
- [ ] **Step 2:** `bundle exec rubocop <touched Ruby files>` and `bundle exec haml-lint <touched templates>`. Expected:
  no new offense.
- [ ] **Step 3:** full suite (coordinator): `bundle exec rspec > <workspace>/full-suite.log 2>&1`. Expected:
  `0 failures`. `cd crawler && npm test`. Expected: passing.
- [ ] **Step 4:** read-only dry run on the real season 262:
  `bin/rails runner 'p Sources::Cleanup::Plan.new(season_id: 262).items.map { [_1.rule, File.basename(_1.path)] }'`.
  Expected: the 7 manifests of the design table (3 to `manifests.done` or the duplicates folder as the new rule says,
  4 duplicates), Brunelleschi refused `:name_collision`, `:committed_leftover` items for the logs and `.orig` copies of
  committed sets.

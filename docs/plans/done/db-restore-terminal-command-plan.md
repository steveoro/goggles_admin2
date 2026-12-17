# Terminal DB refresh command (+ live top-bar pills) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `bin/rails db_restore:rebuild` in goggles_admin2 fetches a production dump (cap), names it after the last applied Outbox script, loads it with the restore wizard's own path and post-steps, and prints the DB sync verdict; the top-bar status pills reload as soon as a check finishes.

**Architecture:** A new orchestrator `DbRestore::TerminalRebuild` (called by the rake task) drives the existing wizard pieces inline in the rake process: `DbRestore::Preconditions` → `DbRestore::DumpFetcher` (new: cap + rename + development copy) → `DbRestore::DumpInspector` → y/N → `Ops::RestoreRun#confirm!` → `DbRestore::Restorer` (mode `load`, which runs `Loader` + `PostSteps`). Two small extractions from the wizard keep one code path (`Ops::RestoreRun#confirm!`, `#store_inspection!`). The pills fix is one Stimulus change in `shell_controller.js`.

**Tech Stack:** Rails 8.1 / Ruby 3.4, ops SQLite DB (`Ops::*`), RSpec (+ Capybara/Chrome system specs), Stimulus.

**Spec:** `docs/plans/done/db-restore-terminal-command-design.md` (read it first; this plan argues from it).

## Global Constraints

- Every Ruby file starts with `# frozen_string_literal: true`.
- Task name `db_restore:rebuild`; options `from=<basename or path>`, `yes=1`, `discard_reviews=1`, `snapshot=1` (any other value = off).
- Dump name `production-%04d-backup.sql.bz2`; clash → `production-%04d-backup-2.sql.bz2`, `-3`, ...; copy `development.sql.bz2` (overwritten). Never overwrite a numbered dump.
- Index = highest `Ops::SqlScript#seq` in state `applied` or `executed_unreported`.
- Cap commands, in the goggles_main root (`Rails.root.join('../goggles_main')`), unbundled env: `bundle exec cap production db:dump`, then `bundle exec cap production db:dump[get]` (download: `db/dump/production.sql.bz2`).
- Nothing is fetched, renamed or locked when the preconditions refuse.
- Specs never start `cap`, SSH, `mariadb`/`mysql` or `bunzip2` on real dumps, and never touch the real `goggles_main/db/dump` (tmp dirs, injected runners).
- Rake output is plain English text, like `db_restore:status` / `abandon`; new locale keys go in both `config/locales/db_restore.en.yml` and `.it.yml` (`i18n_parity` spec).
- No commits during the work: Steve commits the release himself (one commit, e.g. `DB restore: one terminal command fetches, names and loads a production dump (0.20.14)`).
- Run specs targeted per task; the full suite only in Task 6 (shared test DBs).

## Review Focus

1. A stale `production.sql.bz2` left by an earlier manual download, then a failing `cap ... db:dump[get]` → the stale file is neither renamed nor loaded (Task 3 test).
2. A closed or piped stdin (no answer to the prompt) → read as "no": run cancelled, lock never taken, nothing loaded (Task 4 test).
3. Ctrl-C before the drop → run failed, lock released, queues resumed; after the drop → run interrupted, lock kept, recovery printed (Task 2 + Task 4 tests).
4. `from=` as a basename without extension, with `.sql.bz2`, or an absolute path outside the dump folders → all load; an unknown name → refusal naming the folders searched (Task 4 tests).
5. A burst of notifications (board pings every few seconds during crawls) → one pill reload per burst, no JS error (Task 5 test).

---

### Task 1: `Ops::RestoreRun`: command mode, log listener, shared confirm and inspection store

**Files:**
- Modify: `app/models/ops/restore_run.rb`
- Modify: `app/jobs/db_restore/inspect_job.rb` (uses `store_inspection!`)
- Modify: `app/controllers/db_restore_controller.rb` (`start_run!` uses `confirm!`)
- Test: `spec/models/ops/restore_run_spec.rb`; regression: `spec/jobs/db_restore/inspect_and_snapshot_jobs_spec.rb`, `spec/requests/db_restore_controller_spec.rb`

**Interfaces:**
- Produces:
  - `Ops::RestoreRun::MODES == %w[wizard terminal command]`
  - `Ops::RestoreRun#log_listener` / `#log_listener=` (non-persisted; a callable receiving each appended line, scrubbed and squished, without the `[HH:MM:SS]` prefix)
  - `Ops::RestoreRun#store_inspection!(result) -> self` (`result`: `DbRestore::DumpInspector::Result`; body moved from `InspectJob#store` + `#error_text`)
  - `Ops::RestoreRun#confirm!(mode:, confirmations:) -> self`: one `Ops::ApplicationRecord.transaction` doing `update!(status: 'confirmed', step: 'confirmed', mode:, confirmations: <current merged with given>, error: nil)` + `DbRestore::Lock.acquire!(self)`; then `append_log!(I18n.t('db_restore.log.confirmed', mode:))` and the `db_restore.confirmed` event (same data as today: dump, database, mode)

- [ ] **Step 1: Write the failing tests** in `spec/models/ops/restore_run_spec.rb` (use `create_restore_run` from `DbRestoreHelpers`, `after { Ops::Database.reset_state! }` as the other restore specs do)

```ruby
it 'accepts the command mode' do
  expect(create_restore_run(mode: 'command')).to be_valid
end

it 'passes each appended log line to the log listener' do
  run = create_restore_run
  lines = []
  run.log_listener = ->(line) { lines << line }
  run.append_log!('Loading    the dump')
  expect(lines).to eq(['Loading the dump'])
  expect(run.reload.log).to include('Loading the dump')
end

it 'confirm! confirms in the given mode, merges the confirmations, takes the lock and records the event' do
  run = create_restore_run(confirmations: { 'discard_reviews' => true })
  run.confirm!(mode: 'command', confirmations: { 'confirmed_via' => 'rake' })
  expect(run.reload).to have_attributes(status: 'confirmed', step: 'confirmed', mode: 'command')
  expect(run.confirmations).to include('discard_reviews' => true, 'confirmed_via' => 'rake')
  expect(DbRestore::Lock.current_run).to eq(run)
  expect(Ops::Event.where(kind: 'db_restore.confirmed').last.data['mode']).to eq('command')
end
```

- [ ] **Step 2: Run them, expect 3 failures** — `bundle exec rspec spec/models/ops/restore_run_spec.rb` (unknown mode / no `log_listener=` / no `confirm!`).
- [ ] **Step 3: Implement** the four interface items; `InspectJob#perform` calls `run.store_inspection!(result)`; `DbRestoreController#start_run!` builds the same confirmations hash as today, calls `@run.confirm!(mode: terminal ? 'terminal' : 'wizard', confirmations:)`, then returns `@run.issue_token!` (the token moves out of the transaction: it only gates the progress page).
- [ ] **Step 4: Run** `bundle exec rspec spec/models/ops/restore_run_spec.rb spec/requests/db_restore_controller_spec.rb spec/jobs/db_restore` — all green (the wizard's confirm and inspection behave as before).
- [ ] **Step 5: Checkpoint** — no commit (see Global Constraints).

### Task 2: `DbRestore::Restorer` records a Ctrl-C like a failure

**Files:**
- Modify: `app/services/db_restore/restorer.rb`
- Modify: `config/locales/db_restore.en.yml`, `config/locales/db_restore.it.yml` (key `db_restore.errors.interrupted`: en "Interrupted from the terminal (Ctrl-C)", it "Interrotto dal terminale (Ctrl-C)")
- Test: `spec/services/db_restore/restorer_spec.rb`

**Interfaces:**
- Produces: `Restorer#call` rescues `Interrupt`, records it through the existing `handle_failure` (message `I18n.t('db_restore.errors.interrupted')`), then re-raises it. Nothing else changes.

- [ ] **Step 1: Write the failing tests** (existing helpers of that spec: `restorer`, `queues`, `loader`, `run`)

```ruby
it 'records a Ctrl-C during the load as interrupted, keeps the lock and re-raises it' do
  allow(loader).to receive(:call).and_raise(Interrupt)
  expect { restorer('load', job_id: nil).call }.to raise_error(Interrupt)
  expect(run.reload).to have_attributes(status: 'interrupted')
  expect(run.error).to include('Ctrl-C')
  expect(DbRestore::Lock.active?).to be(true)
  expect(Ops::Event.where(kind: 'db_restore.interrupted').count).to eq(1)
end

it 'records a Ctrl-C before the drop as failed, releasing the lock and resuming the queues' do
  allow(DbRestore::Preserver).to receive(:capture!).and_raise(Interrupt)
  expect { restorer('load', job_id: nil).call }.to raise_error(Interrupt)
  expect(run.reload).to have_attributes(status: 'failed')
  expect(DbRestore::Lock.active?).to be(false)
  expect(queues.resumed).to eq(DbRestore::PAUSED_QUEUES)
end
```

- [ ] **Step 2: Run, expect 2 failures** — `bundle exec rspec spec/services/db_restore/restorer_spec.rb`.
- [ ] **Step 3: Implement** the `rescue Interrupt` in `#call` (use the interrupted text as the failure message instead of `"Interrupt: "`).
- [ ] **Step 4: Run** the same spec file plus `bundle exec rspec spec/i18n_parity_spec.rb` — green.
- [ ] **Step 5: Checkpoint** — no commit.

### Task 3: `DbRestore::DumpFetcher`: cap dump + download, numbered name, development copy

**Files:**
- Create: `app/services/db_restore/dump_fetcher.rb`
- Test: `spec/services/db_restore/dump_fetcher_spec.rb`

**Interfaces:**
- Produces:

```ruby
module DbRestore
  class DumpFetcher
    CAP_DUMP = %w[bundle exec cap production db:dump].freeze
    CAP_GET = ['bundle', 'exec', 'cap', 'production', 'db:dump[get]'].freeze
    DOWNLOADED = 'production.sql.bz2'
    DEVELOPMENT_COPY = 'development.sql.bz2'

    def self.default_main_root  # => String, Rails.root.join('../goggles_main').expand_path.to_s
    def self.last_applied_seq   # => Integer (0 when none)
    def self.numbered_name(dir, index) # => String basename, first free of production-%04d-backup[-N].sql.bz2

    # runner: #call(argv, chdir:) -> Boolean (true = exit 0); index_source: -> Integer
    def initialize(main_root: self.class.default_main_root, runner: SystemRunner, out: $stdout,
                   index_source: -> { self.class.last_applied_seq })
    def call # => String, absolute path of the numbered dump; raises DbRestore::CommandFailed / DbRestore::Refused
  end
end
```

  `DbRestore::DumpFetcher::SystemRunner.call(argv, chdir:)` = `Bundler.with_unbundled_env { system(*argv, chdir:) }` (terminal attached: SSH prompts work). `#call`: refuse when `<main_root>/db/dump` is not a directory; run `CAP_DUMP`, then `CAP_GET` (a `false` → `CommandFailed` naming the command, nothing renamed); refuse when `DOWNLOADED` is missing; read the index **after** the download; rename to `numbered_name`; copy to `DEVELOPMENT_COPY`; print one line per step to `out` (`- Fetched production-0545-backup.sql.bz2 (copied as development.sql.bz2)`).

- [ ] **Step 1: Write the failing tests** (a `Dir.mktmpdir` as `main_root` with `db/dump`; a fake runner recording `[argv, chdir]` that writes `"fresh"` to `db/dump/production.sql.bz2` on `CAP_GET` unless told to fail; `out: StringIO.new`)

```ruby
it 'runs the two cap commands in goggles_main, then names the download after the last applied script' do
  path = fetcher(index: 545).call
  expect(runner.calls).to eq([[described_class::CAP_DUMP, main_root], [described_class::CAP_GET, main_root]])
  expect(path).to eq(File.join(main_root, 'db/dump/production-0545-backup.sql.bz2'))
  expect(File.read(path)).to eq('fresh')
  expect(File).not_to exist(File.join(main_root, 'db/dump/production.sql.bz2'))
  expect(File.read(File.join(main_root, 'db/dump/development.sql.bz2'))).to eq('fresh')
end

it 'never overwrites a numbered dump: adds -2, then -3' do
  File.write(File.join(dump_dir, 'production-0545-backup.sql.bz2'), 'old')
  File.write(File.join(dump_dir, 'production-0545-backup-2.sql.bz2'), 'older')
  expect(File.basename(fetcher(index: 545).call)).to eq('production-0545-backup-3.sql.bz2')
  expect(File.read(File.join(dump_dir, 'production-0545-backup.sql.bz2'))).to eq('old')
end

it 'stops before renaming when a cap command fails, leaving a stale download alone' do  # Review Focus 1
  File.write(File.join(dump_dir, 'production.sql.bz2'), 'stale')
  runner.fail_on = described_class::CAP_GET
  expect { fetcher(index: 545).call }.to raise_error(DbRestore::CommandFailed, /db:dump\[get\]/)
  expect(File.read(File.join(dump_dir, 'production.sql.bz2'))).to eq('stale')
  expect(Dir.children(dump_dir)).to contain_exactly('production.sql.bz2')
end

it 'refuses when the download is missing after the cap commands' do
  runner.write_download = false
  expect { fetcher(index: 545).call }.to raise_error(DbRestore::Refused)
end

it '.last_applied_seq is the highest applied or executed_unreported script' do
  %w[0007-a-lt4.sql:applied 0008-b-lt4.sql:executed_unreported 0009-c-lt4.sql:pending].each do |item|
    name, state = item.split(':')
    create_sql_script(data_root, "results.new/262/#{name}", state:)  # (OutboxHelpers; data_root = a tmp dir)
  end
  expect(described_class.last_applied_seq).to eq(8)
end
```

- [ ] **Step 2: Run, expect failures** — `bundle exec rspec spec/services/db_restore/dump_fetcher_spec.rb` (uninitialized constant).
- [ ] **Step 3: Implement** `app/services/db_restore/dump_fetcher.rb` per the interface.
- [ ] **Step 4: Run** the spec — green.
- [ ] **Step 5: Checkpoint** — no commit.

### Task 4: `DbRestore::TerminalRebuild` + the `db_restore:rebuild` rake task

**Files:**
- Create: `app/services/db_restore/terminal_rebuild.rb`
- Modify: `lib/tasks/db_restore.rake` (new task + `desc` with the options; header comment updated: this task does touch MySQL, through the wizard's own path)
- Test: `spec/services/db_restore/terminal_rebuild_spec.rb`, `spec/tasks/db_restore_rake_spec.rb`

**Interfaces:**
- Consumes: Task 1 (`MODES` `command`, `log_listener=`, `store_inspection!`, `confirm!`), Task 2 (Interrupt re-raised), Task 3 (`DumpFetcher#call`), `DbRestore::Preconditions.new(confirmations:, target:, queues:).call(stage: :entry)`, `DbRestore::DumpCatalog#dirs`, `DbRestore::DumpInspector.call(path)`, `DbRestore::Snapshot.new(run:, target:).call`, `DbRestore::Restorer.new(run:, mode: 'load', target:, queues:).call`, `Ops::BackgroundCredentials.new.user_id`, `Drift::ReasonText.call(reason)`.
- Produces:

```ruby
DbRestore::TerminalRebuild.new(env: ENV, out: $stdout, input: $stdin, target: DbRestore::Target.current,
                               queues: DbRestore::Queues.new, fetcher: nil, catalog: DbRestore::DumpCatalog.new,
                               inspector: DbRestore::DumpInspector, snapshot_class: DbRestore::Snapshot,
                               restorer_class: DbRestore::Restorer)
#call # => Integer exit status: 0 finished; 1 refused, failed or cancelled; 130 Ctrl-C
# (fetcher nil = DbRestore::DumpFetcher.new(out:), built only when no from= is given)
```

  Sequence (design "Goals", steps 1-6): preconditions (`'discard_reviews' => env['discard_reviews'] == '1'`; refused → `Refused:` + one `  - <message>` per `result.messages`, return 1, fetcher never built) → dump path (`from=`: an existing file path, else `<dir>/<from>` or `<dir>/<from>.sql.bz2` in `catalog.dirs`; none → `Refused: dump '<from>' not found in <dirs joined by ', '>`; no `from=`: `fetcher.call`, `Refused`/`CommandFailed` → printed, return 1) → `Ops::RestoreRun.create!(status: 'inspecting', step: 'inspect', mode: 'command', user_id:, dump_path:, dump_bytes: File.size(dump_path), target_database: target.database, confirmations: { 'discard_reviews' => ..., 'skip_snapshot' => !snapshot, 'via' => 'rake' })` → `run.store_inspection!(inspector.call(dump_path))` (not ok → `Inspection failed: <run.error>`, return 1) → summary lines (`Dump....: <basename> (taken <dump_taken_at, UTC, %Y-%m-%d %H:%M> UTC)`, `Target..: <database>`, `Sign-in.: kept (user #<id>)` or `Sign-in.: no admin token to keep: sign in again after the load`, inspection warnings) → `Proceed? [y/N] ` unless `yes=1` (anything but `y`, `nil` included → run `cancelled` (step `cancelled`, `finished_at`), `Cancelled: nothing changed.`, return 1) → `snapshot=1`: status `snapshotting`, `snapshot_class.new(run:, target:).call`, back to `ready` / step `snapshot_done`, path printed → `run.confirm!(mode: 'command', confirmations: { 'api_url_choice' => 'keep', 'confirmed_by' => user_id, 'confirmed_at' => <utc iso8601>, 'confirmed_via' => 'rake' })` → `token = run.issue_token!`, print `Progress page: <db_restore_url(run, token:, host: 'localhost', port: 3000)>` → `run.log_listener = ->(line) { out.puts("  #{line}") }` → `restorer_class.new(run:, mode: 'load', target:, queues:).call` → report: `run.reload`; finished → `Remote writes covered until <time> UTC` (when `outcome['remote_writes_covered_until']`), pending migrations (when `outcome['pending_migrations']` is present), `DB sync: <outcome['drift_verdict'] || 'not checked'>` + one `  - <Drift::ReasonText>` per reason of `Ops::DbFingerprint.find_by(id: outcome['db_fingerprint_id'])`, return 0; otherwise `Failed: <run.error>` + recovery, return 1. `rescue Interrupt` → recovery, return 130. Recovery text (status `interrupted`): the progress page URL (Resume / Load snapshot / Abandon), or `bin/rails db_restore:abandon database=<db>` then `bin/rails db_restore:rebuild from=<dump basename without .sql.bz2>`.

  Rake: `task rebuild: :environment` → `abort('The ops DB is not available (bin/rails ops:prepare).') unless Ops.available?`; `status = DbRestore::TerminalRebuild.new(env: ENV).call`; `exit(status) unless status.zero?`.

- [ ] **Step 1: Write the failing service tests** (`passing_target`, `DbRestoreHelpers::FakeQueues`, `out = StringIO.new`; `fetcher = instance_double(DbRestore::DumpFetcher, call: <tmp copy of spec/fixtures/db_restore/production-0001-tiny.sql.bz2>)`; real `DumpInspector` on that fixture; a fake `restorer_class` (`.new(**)` keeps the instance in `instances`) whose `#call` raises `raise_on_call` when set, else stores on the fake class `seen = run.reload.attributes.slice('status', 'mode').merge('lock_holder' => DbRestore::Lock.current_run)` and marks the run `finished` with outcome `{ 'drift_verdict' => 'green', 'remote_writes_covered_until' => '2026-12-12T09:00:00Z' }`; `snapshot_class = class_double(DbRestore::Snapshot, new: instance_double(DbRestore::Snapshot, call: '/tmp/snap.sql.bz2'))`; `data_root = Dir.mktmpdir`; `allow(DataFix::SessionIndex).to receive(:new).and_return(empty_session_index)`; `after { Ops::Database.reset_state! }`; helper `def rebuild(env: {}, input: StringIO.new, **options) = described_class.new(env:, out:, input:, target: passing_target, queues:, fetcher:, restorer_class:, snapshot_class:, **options)`, `catalog_on(dir) = DbRestore::DumpCatalog.new(dirs: [dir])`, `fixture_dir = Rails.root.join('spec/fixtures/db_restore').to_s`, `absolute_tmp_copy` = the fixture copied into `data_root`)

```ruby
it 'refuses before fetching when a precondition fails' do
  create_sql_script(data_root, 'results.new/262/0001-x-lt4.sql', state: 'pending')  # Outbox not empty
  expect(rebuild(env: { 'yes' => '1' }).call).to eq(1)
  expect(fetcher).not_to have_received(:call)
  expect(out.string).to include('Refused:')
  expect(Ops::RestoreRun.count).to eq(0)
end

it 'fetches, inspects, asks, then loads through the Restorer in a confirmed command run holding the lock' do
  expect(rebuild(input: StringIO.new("y\n")).call).to eq(0)
  expect(restorer_class.seen).to eq('status' => 'confirmed', 'mode' => 'command', 'lock_holder' => Ops::RestoreRun.last)
  expect(out.string).to include('Proceed? [y/N]', 'Progress page:', 'Remote writes covered until', 'DB sync: green')
end

it 'loads an existing dump with from= and asks nothing with yes=1' do  # Review Focus 4
  %w[production-0001-tiny production-0001-tiny.sql.bz2].each do |name|
    expect(rebuild(env: { 'from' => name, 'yes' => '1' }, catalog: catalog_on(fixture_dir)).call).to eq(0)
  end
  expect(rebuild(env: { 'from' => absolute_tmp_copy, 'yes' => '1' }).call).to eq(0)
  expect(fetcher).not_to have_received(:call)
  expect(out.string).not_to include('Proceed?')
end

it 'refuses an unknown from=, naming the folders searched' do  # Review Focus 4
  expect(rebuild(env: { 'from' => 'production-9999-nope' }, catalog: catalog_on(fixture_dir)).call).to eq(1)
  expect(out.string).to include("dump 'production-9999-nope' not found in #{fixture_dir}")
end

it 'cancels on anything but y, a closed stdin included, without taking the lock' do  # Review Focus 2
  expect(rebuild(input: StringIO.new('')).call).to eq(1)
  expect(Ops::RestoreRun.last).to have_attributes(status: 'cancelled')
  expect(restorer_class.instances).to be_empty
  expect(DbRestore::Lock.active?).to be(false)
end

it 'stops when the inspection fails' do
  allow(fetcher).to receive(:call).and_return(File.join(data_root, 'production-0002-bad.sql.bz2').tap { |path| File.write(path, 'not bzip2') })
  expect(rebuild(env: { 'yes' => '1' }).call).to eq(1)
  expect(out.string).to include('Inspection failed:')
  expect(Ops::RestoreRun.last).to have_attributes(status: 'failed')
end

it 'says to sign in again when no admin token can be kept' do
  allow(Ops::BackgroundCredentials).to receive(:new).and_return(instance_double(Ops::BackgroundCredentials, user_id: nil))
  rebuild(env: { 'yes' => '1' }).call
  expect(out.string).to include('sign in again after the load')
end

it 'prints the recovery and exits 130 on Ctrl-C' do  # Review Focus 3
  restorer_class.raise_on_call = Interrupt
  expect(rebuild(env: { 'yes' => '1' }).call).to eq(130)
  expect(out.string).to include('db_restore:abandon database=goggles_development', 'db_restore:rebuild from=')
end

it 'takes the safety snapshot only with snapshot=1' do
  rebuild(env: { 'yes' => '1' }).call
  expect(snapshot_class).not_to have_received(:new)
  rebuild(env: { 'yes' => '1', 'snapshot' => '1' }).call
  expect(snapshot_class).to have_received(:new).once
end
```

- [ ] **Step 2: Write the failing rake test** in `spec/tasks/db_restore_rake_spec.rb` (load tasks as `spec/tasks/ops_rake_spec.rb` does)

```ruby
it 'runs the terminal rebuild with ENV and exits with its status when not zero' do
  allow(DbRestore::TerminalRebuild).to receive(:new).with(env: ENV).and_return(instance_double(DbRestore::TerminalRebuild, call: 1))
  expect { invoke_task('db_restore:rebuild') }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
end

it 'returns normally on success' do
  allow(DbRestore::TerminalRebuild).to receive(:new).and_return(instance_double(DbRestore::TerminalRebuild, call: 0))
  expect { invoke_task('db_restore:rebuild') }.not_to raise_error
end
```

- [ ] **Step 3: Run, expect failures** — `bundle exec rspec spec/services/db_restore/terminal_rebuild_spec.rb spec/tasks/db_restore_rake_spec.rb`.
- [ ] **Step 4: Implement** `DbRestore::TerminalRebuild` and the rake task per the interface.
- [ ] **Step 5: Run** both spec files plus `bundle exec rspec spec/services/db_restore` — green.
- [ ] **Step 6: Checkpoint** — no commit.

### Task 5: Live top-bar pills

**Files:**
- Modify: `app/javascript/controllers/shell_controller.js`
- Test: `spec/system/app_shell_spec.rb`

**Interfaces:**
- Produces: on every `app-notification` document event, `shell_controller` schedules one reload of `turbo-frame#shell-status` after `STATUS_PING_DELAY = 1000` ms (debounced: a burst gives one reload); the event-driven reload ignores the page visibility check of the 5-minute timer; nothing happens while the frame has no `src` yet (lazy, not loaded). The header comment lists the new behaviour. Listener and timeout are removed in `disconnect()`.

- [ ] **Step 1: Write the failing system tests** (in the `describe` that already stubs `SystemStatus::Registry.results` with `ok_results`)

```ruby
it 'reloads the status pills when a check finishes (app notification)' do
  allow(SystemStatus::Registry).to receive(:results).and_return(ok_results)
  visit(settings_path)
  expect(page).to have_css('turbo-frame#shell-status .app-status-pill', count: 1)
  results = ok_results.dup
  results[1] = SystemStatus::Result.new(key: :db_sync, label: 'DB sync', level: :warn, detail: 'Amber')
  allow(SystemStatus::Registry).to receive(:results).and_return(results)
  page.execute_script("document.dispatchEvent(new CustomEvent('app-notification', { detail: { dom_id: 'db-sync-ping' } }))")
  expect(page).to have_css('#status-pill-db_sync[data-status-level="warn"]')
  expect_no_js_errors
end

it 'reloads the pills once for a burst of notifications' do  # Review Focus 5
  allow(SystemStatus::Registry).to receive(:results).and_return(ok_results)
  visit(settings_path)
  expect(page).to have_css('turbo-frame#shell-status .app-status-pill', count: 1)
  page.execute_script(<<~JS)
    window.statusLoads = 0
    document.getElementById('shell-status').addEventListener('turbo:frame-load', () => { window.statusLoads += 1 })
    for (let i = 0; i < 3; i++) document.dispatchEvent(new CustomEvent('app-notification', { detail: { dom_id: 'season-board-ping' } }))
  JS
  expect(page).to have_css('turbo-frame#shell-status:not([busy])')
  sleep(1.5) # (let the debounce fire)
  expect(evaluate_script('window.statusLoads')).to eq(1)
  expect_no_js_errors
end
```

- [ ] **Step 2: Run, expect failures** — `bundle exec rspec spec/system/app_shell_spec.rb` (needs Chrome; `bin/rails dartsass:build` first if the CSS build is missing).
- [ ] **Step 3: Implement** the listener in `shell_controller.js` (standard JS style of the other controllers).
- [ ] **Step 4: Run** the spec file — green (both themes not needed).
- [ ] **Step 5: Checkpoint** — no commit.

### Task 6: Docs, changelog, version, full verification

**Files:**
- Modify: `docs/db_restore.md` (new section `## Terminal command (db_restore:rebuild)` after "Terminal fallback": the sequence, the options, the dump naming rule, the recovery), `docs/operator_guide.md` (section "DB sync and the guided restore": the routine is now `bin/rails db_restore:rebuild` in goggles_admin2; the wizard stays for a dump picked by hand), `docs/db_sync.md` (one sentence next to **Restore local DB...**), `CLAUDE.md` (one clause in the "Guided local DB restore" bullet: `bin/rails db_restore:rebuild`, `DbRestore::TerminalRebuild` + `DumpFetcher`), `CHANGELOG.md` (entry **0.20.14** [Claude] on top, in the style of the previous ones: what the operator does now, the naming rule, the options, the pills fix), `lib/version.rb` (`PATCH = '14'`, `BUILD` = the release date `YYYYMMDD`).

- [ ] **Step 1: Write the docs, changelog and version bump** as listed.
- [ ] **Step 2: Lint** — `bundle exec rubocop` on the changed Ruby files: no offenses.
- [ ] **Step 3: Full suite** — `bundle exec rspec` (system specs included). Expected: 0 failures (a 'database is locked' error: re-run that file alone).
- [ ] **Step 4: Manual smoke (Steve, optional)** — `bin/rails db_restore:rebuild from=production-0545-backup` with an empty Outbox: the summary, `n` cancels with "nothing changed".
- [ ] **Step 5: Hand over** — report the changed files and the suite result; Steve commits.

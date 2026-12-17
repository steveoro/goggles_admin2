# DB sync "Fetch production dump" Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A button on /db_sync fetches a fresh production dump in the background (cap dump + download, numbered name), shows its progress in a card, then offers "Restore from this dump"; an amber hint says what to do about remote writes.

**Architecture:** `DbRestore::FetchJob` (`maintenance` queue) runs the existing `DbRestore::DumpFetcher` with a new output-capturing runner (`DbRestore::CommandCapture`: no stdin, timeout, output tail). The fetch state lives in one ops snapshot (`DbRestore::FetchState`, key `db_restore.fetch`) written by the controller, the job and the terminal command, and read by the DB sync frame. "Restore from this dump" posts to the wizard's existing `POST /db_restore` (dump=<path>).

**Tech Stack:** Rails 8.1, Solid Queue, ops SQLite DB (`Ops::Snapshot`), HAML, RSpec.

**Spec:** `docs/plans/done/db-sync-fetch-dump-design.md`

## Global Constraints

- Work on `main`, uncommitted: Steve commits the release himself. No commit steps.
- Ships inside the uncommitted 0.20.14: no version bump; extend the 0.20.14 CHANGELOG entry.
- Every Ruby file starts with `# frozen_string_literal: true`.
- Specs never run cap, never SSH, never touch the real `goggles_main/db/dump` (stub `DbRestore::DumpFetcher.new`; request specs only enqueue the job: test adapter).
- New jobs inherit `ApplicationJob`; queue `maintenance` (already in `config/queue.yml`).
- Copy in en + it (`spec/i18n_parity_spec.rb`); new db_sync keys go in the `db_sync:` block of `config/locales/db_restore.{en,it}.yml`, event texts under `ops.events.db_restore`.
- Bootstrap 5 native markup only; no new stylesheet (else rebuild `app/assets/builds/application.css`).
- Specs that move the clock add `include ActiveSupport::Testing::TimeHelpers` (as `spec/models/ops/snapshot_spec.rb`); specs writing ops rows keep `after(:each) { Ops::Database.reset_state! }` where their neighbours do.
- Run targeted specs per task; the full suite (`bundle exec rspec`) only at the end. Rubocop clean on changed files.

## Review Focus

1. The web server can't use the SSH key without a prompt → cap must fail fast with its output on the card, never hang (Task 1: stdin closed test; timeout test).
2. Server restarted mid-fetch → after 30 min without activity the card says the fetch was lost and the button works again (Tasks 2, 4).
3. Fetch job dropped because a DB restore holds the lock → state failed, never stuck on running (Task 3).
4. Page fetch and terminal fetch at the same time → the second is refused, both ways; a Ctrl-C in the terminal fetch leaves the state failed (Tasks 2, 4, 5).
5. The fetched file moved or deleted before "Restore from this dump" → no button, the card says the file is gone (Task 4).

---

### Task 1: `DbRestore::CommandCapture`

**Files:**
- Create: `app/services/db_restore/command_capture.rb`
- Test: `spec/services/db_restore/command_capture_spec.rb`

**Interfaces:**
- Produces: `DbRestore::CommandCapture.new(timeout: 20.minutes, tail_lines: 40, on_activity: nil, activity_every: 60)`; `#call(argv, chdir:) -> Boolean` (the `DumpFetcher` runner contract); `#puts(line)` (so it can also be the fetcher's `out:`); `#tail -> Array<String>` (last `tail_lines` lines of everything printed or run, scrubbed with `DbRestore.scrub`).

- [ ] **Step 1: Write the failing tests** (commands are plain `sh -c`, in a tmp dir)

```ruby
it 'returns true and keeps the output of a successful command' do
  expect(capture.call(['sh', '-c', 'echo hello; echo oops >&2'], chdir: dir)).to be(true)
  expect(capture.tail).to include('hello', 'oops')
end
it 'returns false on a non-zero exit' do
  expect(capture.call(['sh', '-c', 'exit 3'], chdir: dir)).to be(false)
end
it 'gives the command no input, so a prompt fails instead of waiting' do
  expect(capture.call(['sh', '-c', 'read answer || echo no-input; exit 1'], chdir: dir)).to be(false)
  expect(capture.tail).to include('no-input')
end
it 'kills a command running past the timeout' do
  quick = described_class.new(timeout: 0.5)
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  expect(quick.call(['sh', '-c', 'sleep 10'], chdir: dir)).to be(false)
  expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 5
  expect(quick.tail.last).to match(/killed after/i)
end
it 'runs outside this app bundle' do
  capture.call(['sh', '-c', 'echo "gemfile=${BUNDLE_GEMFILE:-none}"'], chdir: dir)
  expect(capture.tail).to include('gemfile=none')
end
it 'keeps only the last lines, puts included' do
  small = described_class.new(tail_lines: 2)
  small.puts('- Running cap')
  small.call(['sh', '-c', 'echo a; echo b; echo c'], chdir: dir)
  expect(small.tail).to eq(%w[b c])
end
```

- [ ] **Step 2: Run** `bundle exec rspec spec/services/db_restore/command_capture_spec.rb` — Expected: FAIL (uninitialized constant).
- [ ] **Step 3: Implement** — `Bundler.with_unbundled_env`, spawn in its own process group with stdin `File::NULL`, stdout+stderr into one pipe read line by line; on timeout TERM then KILL the group and append "killed after <N> s".
- [ ] **Step 4: Run** the same spec — Expected: PASS (6 examples).

### Task 2: `DbRestore::FetchState`

**Files:**
- Create: `app/services/db_restore/fetch_state.rb`
- Test: `spec/services/db_restore/fetch_state_spec.rb`

**Interfaces:**
- Produces: `KEY = 'db_restore.fetch'`, `LOST_AFTER = 30.minutes` (without activity); `.touch!` (activity, running only);
  `.current -> FetchState | nil` (nil without the snapshot or the ops DB);
  `.start!(via: 'page' | 'terminal') -> FetchState` (raises `DbRestore::Refused` when `.running?`);
  `.finish!(path) -> FetchState` (status done, bytes = file size); `.fail!(error, output: []) -> FetchState`;
  `.running? -> Boolean`;
  readers `status via started_at finished_at dump_path bytes error output`;
  `#running?(now: Time.current)` (running and not lost), `#lost?(now:)`, `#done?`, `#failed?`,
  `#dump_basename`, `#dump_present?` (the file still exists).

- [ ] **Step 1: Write the failing tests**

```ruby
it 'is nil before any fetch' do
  expect(described_class.current).to be_nil
end
it 'starts, then finishes with the dump size' do
  described_class.start!(via: 'page')
  expect(described_class.current).to have_attributes(status: 'running', via: 'page', running?: true)
  described_class.finish!(dump)   # a tmp file of 5 bytes
  expect(described_class.current).to have_attributes(status: 'done', dump_basename: File.basename(dump), bytes: 5, dump_present?: true)
end
it 'refuses a second start while one runs' do
  described_class.start!(via: 'terminal')
  expect { described_class.start!(via: 'page') }.to raise_error(DbRestore::Refused)
end
it 'counts a fetch running for more than an hour as lost, and lets a new one start' do
  described_class.start!(via: 'page')
  travel(61.minutes) do
    expect(described_class.current).to have_attributes(lost?: true, running?: false)
    expect(described_class.start!(via: 'page')).to be_running
  end
end
it 'records a failure with the output tail' do
  described_class.start!(via: 'page')
  described_class.fail!("'cap production db:dump' failed", output: ['Permission denied (publickey)'])
  expect(described_class.current).to have_attributes(failed?: true, output: ['Permission denied (publickey)'])
end
it 'says the dump is gone when the file was moved' do
  described_class.start!(via: 'page')
  described_class.finish!(dump)
  FileUtils.rm(dump)
  expect(described_class.current.dump_present?).to be(false)
end
```

- [ ] **Step 2: Run** `bundle exec rspec spec/services/db_restore/fetch_state_spec.rb` — Expected: FAIL (uninitialized constant).
- [ ] **Step 3: Implement** over `Ops::Snapshot.write!/read` (payload keys = the readers, times as ISO 8601), every call through `Ops.safely`; `start!` checks and writes inside one `Ops::Snapshot.transaction`.
- [ ] **Step 4: Run** — Expected: PASS (6 examples).

### Task 3: `DbRestore::FetchJob`

**Files:**
- Create: `app/jobs/db_restore/fetch_job.rb`
- Modify: `config/locales/db_restore.{en,it}.yml` (`ops.events.db_restore.fetched` "Production dump fetched", `fetch_failed` "Production dump fetch failed"; `db_sync.fetch.skipped` "Dropped: a local DB restore started")
- Test: `spec/jobs/db_restore/fetch_job_spec.rb`

**Interfaces:**
- Consumes: `CommandCapture` (Task 1), `FetchState` (Task 2), `DbRestore::DumpFetcher.new(runner:, out:)`.
- Produces: `DbRestore::FetchJob.perform_later` (no arguments); it acts only when `FetchState.current&.running?`.

- [ ] **Step 1: Write the failing tests** (stub `DbRestore::DumpFetcher.new` to yield `runner:`/`out:` and return a double; never the real fetcher)

```ruby
it 'fetches, records the dump, logs the event and pings the pages' do
  DbRestore::FetchState.start!(via: 'page')
  allow(DbRestore::DumpFetcher).to receive(:new).and_return(instance_double(DbRestore::DumpFetcher, call: dump))
  allow(Drift::Notifier).to receive(:ping)
  described_class.perform_now
  expect(DbRestore::FetchState.current).to have_attributes(status: 'done', dump_path: dump)
  expect(Ops::Event.last).to have_attributes(kind: 'db_restore.fetched')
  expect(Drift::Notifier).to have_received(:ping)
end
it 'records a failed command with the output tail' do
  DbRestore::FetchState.start!(via: 'page')
  allow(DbRestore::DumpFetcher).to receive(:new) do |runner:, out:, **|
    out.puts('Permission denied (publickey)')
    instance_double(DbRestore::DumpFetcher).tap do |fetcher|
      allow(fetcher).to receive(:call).and_raise(DbRestore::CommandFailed, "'bundle exec cap production db:dump' failed")
    end
  end
  described_class.perform_now
  expect(DbRestore::FetchState.current).to have_attributes(failed?: true, error: include('cap production db:dump'),
                                                           output: include('Permission denied (publickey)'))
  expect(Ops::Event.last).to have_attributes(kind: 'db_restore.fetch_failed', level: 'error')
end
it 'does nothing when no fetch was started (or it was lost)' do
  expect(DbRestore::DumpFetcher).not_to receive(:new)
  described_class.perform_now
end
it 'marks the fetch failed when a DB restore drops the job' do
  DbRestore::FetchState.start!(via: 'page')
  allow(DbRestore::JobGuard).to receive(:skip?).and_return(true)
  described_class.perform_now
  expect(DbRestore::FetchState.current).to have_attributes(failed?: true, error: I18n.t('db_sync.fetch.skipped'))
end
it 'runs on the maintenance queue' do
  expect(described_class.new.queue_name).to eq('maintenance')
end
```

- [ ] **Step 2: Run** `bundle exec rspec spec/jobs/db_restore/fetch_job_spec.rb` — Expected: FAIL (uninitialized constant).
- [ ] **Step 3: Implement** — `capture = CommandCapture.new; DumpFetcher.new(runner: capture, out: capture).call`; error text = the message for `Refused`/`CommandFailed`, else "Class: message"; `Drift::Notifier.ping` in `ensure`; `skipped_by_db_restore` fails a running state. No retries.
- [ ] **Step 4: Run** the job spec + `spec/config/queue_names_spec.rb` + `spec/i18n_parity_spec.rb` — Expected: PASS.

### Task 4: DB sync page: button, card, amber hint

**Files:**
- Modify: `config/routes.rb` (`post 'db_sync/fetch', to: 'db_sync#fetch', as: 'db_sync_fetch'`)
- Modify: `app/controllers/db_sync_controller.rb` (action `fetch`; `frame_locals` gains `fetch:`; header doc)
- Modify: `app/views/db_sync/show.html.haml` (header button `#btn-db-sync-fetch`, outline-primary, `turbo_confirm`)
- Create: `app/views/db_sync/_fetch.html.haml` (`#db-sync-fetch[data-fetch-status]`, rendered at the top of the frame)
- Modify: `app/views/db_sync/_frame.html.haml` (busy marker = `check_pending || fetch&.running?`; render the card)
- Modify: `app/views/db_sync/_verdict.html.haml` (`#db-sync-remote-writes-hint` when the reasons include `remote_writes` or `remote_updated`)
- Modify: `config/locales/db_restore.{en,it}.yml` (`db_sync.actions.fetch` "Fetch production dump", `db_sync.fetch.confirm|running|running_terminal|lost|done|gone|failed|terminal_hint|restore`, `db_sync.flash.fetch_queued|fetch_running`, `db_sync.remote_writes_hint` = the approved sentence)
- Test: `spec/requests/db_sync_controller_spec.rb`

**Interfaces:**
- Consumes: `FetchState` (Task 2), `FetchJob` (Task 3); the wizard's `db_restores_path` (POST, param `dump`).

- [ ] **Step 1: Write the failing request examples** (inside the logged-in context)

```ruby
it 'POST fetch records a running fetch and queues the job' do
  expect { post(db_sync_fetch_path) }.to have_enqueued_job(DbRestore::FetchJob).on_queue('maintenance')
  expect(DbRestore::FetchState.current).to have_attributes(status: 'running', via: 'page')
  expect(flash[:notice]).to eq(I18n.t('db_sync.flash.fetch_queued'))
end
it 'POST fetch refuses while a fetch runs (page or terminal)' do
  DbRestore::FetchState.start!(via: 'terminal')
  expect { post(db_sync_fetch_path) }.not_to have_enqueued_job(DbRestore::FetchJob)
  expect(flash[:alert]).to eq(I18n.t('db_sync.flash.fetch_running'))
end
it 'shows the fetch button whatever the verdict' do
  FactoryBot.create(:ops_db_fingerprint, api_base_url: api_url)   # green
  get(db_sync_path)
  expect(page_body.at_css('form[action="/db_sync/fetch"] #btn-db-sync-fetch')).to be_present
end
it 'shows a running fetch and keeps the frame polling' do
  DbRestore::FetchState.start!(via: 'page')
  get(db_sync_path)
  expect(page_body.at_css('#db-sync-fetch')['data-fetch-status']).to eq('running')
  expect(page_body.at_css('[data-outbox-busy="true"]')).to be_present
end
it 'offers to restore the fetched dump through the wizard' do
  DbRestore::FetchState.start!(via: 'page')
  DbRestore::FetchState.finish!(dump)
  get(db_sync_path)
  form = page_body.at_css('#db-sync-fetch form[action="/db_restore"]')
  expect(form.at_css('input[name="dump"]')['value']).to eq(dump)
  expect(page_body.at_css('#db-sync-fetch').text).to include(File.basename(dump))
end
it 'says the fetched dump is gone when the file was moved' do
  DbRestore::FetchState.start!(via: 'page')
  DbRestore::FetchState.finish!(dump)
  FileUtils.rm(dump)
  get(db_sync_path)
  expect(page_body.at_css('#db-sync-fetch form[action="/db_restore"]')).to be_nil
  expect(page_body.at_css('#db-sync-fetch').text).to include(I18n.t('db_sync.fetch.gone'))
end
it 'shows a failed fetch with the command output and the terminal command' do
  DbRestore::FetchState.start!(via: 'page')
  DbRestore::FetchState.fail!("'bundle exec cap production db:dump' failed", output: ['Permission denied (publickey)'])
  get(db_sync_path)
  card = page_body.at_css('#db-sync-fetch')
  expect(card['data-fetch-status']).to eq('failed')
  expect(card.text).to include('cap production db:dump', 'Permission denied (publickey)', 'bin/rails db_restore:rebuild')
end
it 'says a fetch running for more than an hour was lost' do
  DbRestore::FetchState.start!(via: 'page')
  travel(61.minutes) { get(db_sync_path) }
  expect(page_body.at_css('#db-sync-fetch')['data-fetch-status']).to eq('lost')
end
it 'explains what to do about remote writes on an amber check' do
  FactoryBot.create(:ops_db_fingerprint, :amber, api_base_url: api_url)
  get(db_sync_path)
  expect(page_body.at_css('#db-sync-remote-writes-hint').text).to eq(I18n.t('db_sync.remote_writes_hint'))
end
it 'shows no remote-writes hint on a red check' do
  FactoryBot.create(:ops_db_fingerprint, :red, api_base_url: api_url)
  get(db_sync_path)
  expect(page_body.at_css('#db-sync-remote-writes-hint')).to be_nil
end
```

(`data-fetch-status` values: `running`, `lost`, `done`, `failed`; `running_terminal` copy when `via == 'terminal'`. `dump` = a tmp file `production-0547-backup.sql.bz2`; the specs never write in goggles_main.)

- [ ] **Step 2: Run** `bundle exec rspec spec/requests/db_sync_controller_spec.rb` — Expected: the new examples FAIL (no route / no card).
- [ ] **Step 3: Implement** — `fetch`: ops missing → `ops_missing` alert; `FetchState.start!(via: 'page')` then `DbRestore::FetchJob.perform_later`; `DbRestore::Refused` → `fetch_running` alert. The card: the done state shows dump name, `number_to_human_size(bytes)`, finished time and `button_to(t('db_sync.fetch.restore'), db_restores_path, params: { dump: path }, form: { data: { turbo: false } })` only when `dump_present?`.
- [ ] **Step 4: Run** the request spec + `spec/services/shell/navigation_spec.rb` + `spec/i18n_parity_spec.rb` + `spec/bs4_leftovers_spec.rb` — Expected: PASS.

### Task 5: Terminal command shares the fetch state

**Files:**
- Modify: `app/services/db_restore/terminal_rebuild.rb` (`dump_path`)
- Test: `spec/services/db_restore/terminal_rebuild_spec.rb`

**Interfaces:**
- Consumes: `FetchState.start!(via: 'terminal')`, `.finish!`, `.fail!` (Task 2).

- [ ] **Step 1: Write the failing examples**

```ruby
it 'refuses to fetch while a fetch started from the DB sync page runs' do
  DbRestore::FetchState.start!(via: 'page')
  expect(rebuild(env: { 'yes' => '1' }).call).to eq(1)
  expect(fetcher).not_to have_received(:call)
  expect(out.string).to include('Refused: a production dump is being fetched', 'from=')
end
it 'still loads an existing dump with from= while a page fetch runs' do
  DbRestore::FetchState.start!(via: 'page')
  expect(rebuild(env: { 'yes' => '1', 'from' => 'production-0545-backup' }).call).to eq(0)
end
it 'records its own fetch, so the DB sync page shows it and refuses a second one' do
  expect(rebuild(env: { 'yes' => '1' }).call).to eq(0)
  expect(DbRestore::FetchState.current).to have_attributes(status: 'done', via: 'terminal')
end
it 'marks its fetch failed on a Ctrl-C during the fetch' do
  allow(fetcher).to receive(:call).and_raise(Interrupt)
  expect(rebuild(env: { 'yes' => '1' }).call).to eq(130)
  expect(DbRestore::FetchState.current).to have_attributes(failed?: true)
end
it 'marks its fetch failed when cap fails' do
  allow(fetcher).to receive(:call).and_raise(DbRestore::CommandFailed, "'bundle exec cap production db:dump' failed")
  expect(rebuild(env: { 'yes' => '1' }).call).to eq(1)
  expect(DbRestore::FetchState.current).to have_attributes(failed?: true, error: include('cap production db:dump'))
end
```

- [ ] **Step 2: Run** `bundle exec rspec spec/services/db_restore/terminal_rebuild_spec.rb` — Expected: the 5 new examples FAIL (the `from=` one may already pass: it pins the exception).
- [ ] **Step 3: Implement** — in `dump_path` (fetch branch only): `FetchState.start!(via: 'terminal')` (Refused → "Refused: a production dump is being fetched (from the DB sync page since HH:MM): wait for it, or load an existing dump with from=<name>."), then `finish!` / `fail!` (also on `Interrupt`, re-raised).
- [ ] **Step 4: Run** `bundle exec rspec spec/services/db_restore spec/tasks/db_restore_rake_spec.rb` — Expected: PASS.

### Task 6: Docs and changelog

**Files:**
- Modify: `docs/db_sync.md` ("The page": the fetch button and card, the amber hint), `docs/db_restore.md` (the page fetch; the terminal command refuses during a page fetch), `docs/operator_guide.md` (DB sync paragraph: amber → Fetch production dump → Restore from this dump), `CHANGELOG.md` (extend the 0.20.14 entry), `CLAUDE.md` (DB sync bullet: one clause on the fetch button / `DbRestore::FetchJob` / `FetchState`)

- [ ] **Step 1: Write the docs** (no test).
- [ ] **Step 2: Run** `bundle exec rubocop` on every changed Ruby file — Expected: no offenses.

## Final checks

- Run: `bundle exec rspec` (full suite, system specs included) — Expected: 0 failures.
- Manual (Steve, optional): on /db_sync click **Fetch production dump**, watch the card, then **Restore from this dump** → the wizard's inspection of that dump.

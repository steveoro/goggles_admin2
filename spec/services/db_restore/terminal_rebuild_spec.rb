# frozen_string_literal: true

require 'rails_helper'

# bin/rails db_restore:rebuild end to end with the fetch, the load and the post-steps faked (no cap, no SSH, no
# MySQL client, no real goggles_main folder); the inspection reads the tiny fixture dump.
RSpec.describe DbRestore::TerminalRebuild do
  let(:fixture_dir) { Rails.root.join('spec/fixtures/db_restore').to_s }
  let(:data_root) { Dir.mktmpdir('terminal-rebuild') }
  let(:tiny_dump) { File.join(fixture_dir, 'production-0001-tiny.sql.bz2') }
  let(:fetched_path) { File.join(data_root, 'production-0545-backup.sql.bz2').tap { |path| FileUtils.cp(tiny_dump, path) } }
  let(:absolute_tmp_copy) { fetched_path }
  let(:fetcher) { instance_double(DbRestore::DumpFetcher, call: fetched_path) }
  let(:queues) { DbRestoreHelpers::FakeQueues.new }
  let(:out) { StringIO.new }
  let(:snapshot_class) { class_double(DbRestore::Snapshot, new: instance_double(DbRestore::Snapshot, call: '/tmp/snap.sql.bz2')) }
  let(:credentials) { instance_double(Ops::BackgroundCredentials, user_id: 1, status: :valid) }
  # Fake DbRestore::Restorer: remembers what it saw, then finishes the run as the post-steps would.
  let(:restorer_class) do
    Class.new do
      class << self
        attr_accessor :seen, :raise_on_call, :status_before_raise, :extra_outcome

        def instances = (@instances ||= [])

        def new(**options)
          super().tap do |instance|
            instance.options = options
            instances << instance
          end
        end
      end

      attr_accessor :options

      def call
        run = options[:run]
        if self.class.raise_on_call
          run.update!(status: self.class.status_before_raise) if self.class.status_before_raise
          raise self.class.raise_on_call
        end

        self.class.seen = run.reload.attributes.slice('status', 'mode').merge('lock_holder' => DbRestore::Lock.current_run)
        finish!(run)
      end

      def finish!(run) # rubocop:disable Naming/PredicateMethod
        run.append_log!('post-steps done')
        run.update!(status: 'finished', step: 'finished', finished_at: Time.current,
                    outcome: { 'drift_verdict' => 'green', 'remote_writes_covered_until' => '2026-12-12T09:00:00Z' }
                               .merge(self.class.extra_outcome.to_h))
        DbRestore::Lock.release!(run)
        true
      end
    end
  end

  before(:each) do
    allow(DataFix::SessionIndex).to receive(:new).and_return(empty_session_index)
    allow(Ops::BackgroundCredentials).to receive(:new).and_return(credentials)
  end

  after(:each) do
    FileUtils.rm_rf(data_root)
    Ops::Database.reset_state!
  end

  def rebuild(env: {}, input: StringIO.new, **options)
    described_class.new(env:, out:, input:, target: passing_target, queues:, fetcher:, restorer_class:, snapshot_class:, **options)
  end

  def catalog_on(dir) = DbRestore::DumpCatalog.new(dirs: [dir])

  it 'refuses before fetching when a precondition fails' do
    create_sql_script(data_root, 'results.new/262/0001-x-lt4.sql', state: 'pending')
    expect(rebuild(env: { 'yes' => '1' }).call).to eq(1)
    expect(fetcher).not_to have_received(:call)
    expect(out.string).to include('Refused:')
    expect(Ops::RestoreRun.count).to eq(0)
  end

  it 'fetches, inspects, asks, then loads through the Restorer in a confirmed command run holding the lock' do
    expect(rebuild(input: StringIO.new("y\n")).call).to eq(0)
    run = Ops::RestoreRun.last
    expect(restorer_class.seen).to eq('status' => 'confirmed', 'mode' => 'command', 'lock_holder' => run)
    expect(restorer_class.instances.first.options).to include(run:, mode: 'load', queues:)
    expect(run).to have_attributes(dump_path: fetched_path, user_id: 1, dump_taken_at: be_present)
    expect(run.confirmations).to include('confirmed_via' => 'rake', 'api_url_choice' => 'keep', 'skip_snapshot' => true)
    expect(out.string).to include('Dump....: production-0545-backup.sql.bz2', 'Proceed? [y/N]', 'Progress page: http://localhost:3000/db_restore/',
                                  'post-steps done', 'Remote writes covered until 2026-12-12 09:00 UTC', 'DB sync: green')
  end

  it 'loads an existing dump with from= (basename, full name or path) and asks nothing with yes=1' do
    %w[production-0001-tiny production-0001-tiny.sql.bz2].each do |name|
      expect(rebuild(env: { 'from' => name, 'yes' => '1' }, catalog: catalog_on(fixture_dir)).call).to eq(0)
      expect(Ops::RestoreRun.last.dump_path).to eq(File.join(fixture_dir, 'production-0001-tiny.sql.bz2'))
    end
    expect(rebuild(env: { 'from' => absolute_tmp_copy, 'yes' => '1' }).call).to eq(0)
    expect(Ops::RestoreRun.last.dump_path).to eq(absolute_tmp_copy)
    expect(fetcher).not_to have_received(:call)
    expect(out.string).not_to include('Proceed?')
  end

  it 'refuses an unknown from=, naming the folders searched' do
    expect(rebuild(env: { 'from' => 'production-9999-nope' }, catalog: catalog_on(fixture_dir)).call).to eq(1)
    expect(out.string).to include("dump 'production-9999-nope' not found in #{fixture_dir}")
    expect(Ops::RestoreRun.count).to eq(0)
  end

  it 'reports a failed fetch, with nothing locked' do
    allow(fetcher).to receive(:call).and_raise(DbRestore::CommandFailed, "'bundle exec cap production db:dump' failed")
    expect(rebuild(env: { 'yes' => '1' }).call).to eq(1)
    expect(out.string).to include("Failed: 'bundle exec cap production db:dump' failed")
    expect(Ops::RestoreRun.count).to eq(0)
    expect(DbRestore::Lock.active?).to be(false)
  end

  it 'cancels on anything but y, a closed stdin included, without taking the lock' do
    expect(rebuild(input: StringIO.new('')).call).to eq(1)
    expect(Ops::RestoreRun.last).to have_attributes(status: 'cancelled')
    expect(out.string).to include('Cancelled: nothing changed.')
    expect(restorer_class.instances).to be_empty
    expect(DbRestore::Lock.active?).to be(false)
  end

  it 'stops when the inspection fails' do
    allow(fetcher).to receive(:call).and_return(File.join(data_root, 'production-0002-bad.sql.bz2').tap { |path| File.write(path, 'not bzip2') })
    expect(rebuild(env: { 'yes' => '1' }).call).to eq(1)
    expect(Ops::RestoreRun.last).to have_attributes(status: 'failed')
    expect(out.string).to include('Inspection failed:')
    expect(restorer_class.instances).to be_empty
  end

  it 'says to sign in again when no admin token can be kept' do
    allow(Ops::BackgroundCredentials).to receive(:new).and_return(instance_double(Ops::BackgroundCredentials, user_id: nil, status: :missing))
    expect(rebuild(env: { 'yes' => '1' }).call).to eq(0)
    expect(out.string).to include('sign in again after the load')
  end

  it 'on a Ctrl-C during the load (run interrupted, lock held) prints the terminal resume first, then the last resort' do
    restorer_class.raise_on_call = Interrupt
    restorer_class.status_before_raise = 'interrupted'
    expect(rebuild(env: { 'yes' => '1' }).call).to eq(130)
    expect(out.string).to include('bin/rails db_restore:rebuild resume=1', 'db_restore:abandon database=goggles_development',
                                  'db:rebuild from=production-0545-backup')
    expect(out.string.index('resume=1')).to be < out.string.index('db_restore:abandon')
  end

  it 'closes the run on a Ctrl-C at the prompt, so that the next rebuild is not refused' do
    input = Object.new.tap { |stdin| stdin.define_singleton_method(:gets) { raise Interrupt } }
    expect(rebuild(input:).call).to eq(130)
    expect(Ops::RestoreRun.last).to have_attributes(status: 'cancelled', finished_at: be_present)
    expect(out.string).to include('nothing changed')
    expect(DbRestore::Lock.active?).to be(false)
    expect(rebuild(env: { 'yes' => '1' }).call).to eq(0)
  end

  it 'fails the run on an unexpected error after it was created, so that the next rebuild is not refused' do
    inspector = class_double(DbRestore::DumpInspector)
    allow(inspector).to receive(:call).and_raise(RuntimeError, 'boom')
    expect(rebuild(env: { 'yes' => '1' }, inspector:).call).to eq(1)
    expect(Ops::RestoreRun.last).to have_attributes(status: 'failed', finished_at: be_present)
    expect(out.string).to include('Failed: RuntimeError: boom')
    expect(rebuild(env: { 'yes' => '1' }).call).to eq(0)
  end

  it 'releases the lock and resumes the queues when the load fails before the Restorer claims the confirmed run' do
    restorer_class.raise_on_call = RuntimeError
    expect(rebuild(env: { 'yes' => '1' }).call).to eq(1)
    expect(Ops::RestoreRun.last).to have_attributes(status: 'failed')
    expect(DbRestore::Lock.active?).to be(false)
    expect(queues.resumed).to eq(DbRestore::PAUSED_QUEUES)
    expect(out.string).to include('Nothing was loaded')
  end

  it 'leaves a finished run alone when only printing its report fails' do
    allow(Drift::ReasonText).to receive(:call).and_raise(RuntimeError, 'report boom')
    fingerprint = instance_double(Ops::DbFingerprint, reason_list: [{ code: 'in_sync' }])
    allow(Ops::DbFingerprint).to receive(:find_by).and_return(fingerprint)
    restorer_class.extra_outcome = { 'db_fingerprint_id' => 7 }
    expect(rebuild(env: { 'yes' => '1' }).call).to eq(1)
    run = Ops::RestoreRun.last
    expect(run).to have_attributes(status: 'finished')
    expect(run.log).not_to include('report boom')
    expect(out.string).to include('Failed: RuntimeError: report boom', 'The restore itself finished')
  end

  it 'says nothing changed on a Ctrl-C before any run exists' do
    allow(fetcher).to receive(:call).and_raise(Interrupt)
    expect(rebuild(env: { 'yes' => '1' }).call).to eq(130)
    expect(out.string).to include('Interrupted: nothing changed.')
    expect(Ops::RestoreRun.count).to eq(0)
  end

  it 'lists the Outbox scripts pushed after the dump without crashing' do
    create_sql_script(data_root, 'results.new/262/0545-late-lt4.sql', state: 'applied', pushed_at: 1.minute.from_now)
    expect(rebuild(env: { 'yes' => '1' }).call).to eq(0)
    expect(out.string).to include('Warning.: 1 Outbox script(s) were pushed after this dump was taken (0545-late-lt4.sql)')
    expect(out.string.scan('0545-late-lt4.sql').size).to eq(1)
  end

  describe 'the fetch record shared with the DB sync page' do
    before(:each) { Ops::Snapshot.where(key: DbRestore::FetchState::KEY).delete_all }

    it 'refuses to fetch while a fetch started from the DB sync page runs' do
      DbRestore::FetchState.start!(via: 'page')
      allow(fetcher).to receive(:call)
      expect(rebuild(env: { 'yes' => '1' }).call).to eq(1)
      expect(fetcher).not_to have_received(:call)
      expect(out.string).to include('Refused: a production dump is being fetched (from the DB sync page since', 'from=<name>')
      expect(Ops::RestoreRun.count).to eq(0)
      expect(DbRestore::FetchState.current).to have_attributes(status: 'running', via: 'page')
    end

    it 'still loads an existing dump with from= while a page fetch runs' do
      DbRestore::FetchState.start!(via: 'page')
      expect(rebuild(env: { 'yes' => '1', 'from' => fetched_path }).call).to eq(0)
      expect(DbRestore::FetchState.current).to have_attributes(status: 'running', via: 'page')
    end

    it 'records its own fetch, so the DB sync page shows it and refuses a second one' do
      expect(rebuild(env: { 'yes' => '1' }).call).to eq(0)
      expect(DbRestore::FetchState.current).to have_attributes(status: 'done', via: 'terminal', dump_path: fetched_path)
    end

    it 'reports each progress line of the fetcher as activity' do
      allow(DbRestore::DumpFetcher).to receive(:new) do |out:, **|
        out.puts("- Running 'bundle exec cap production db:dump'")
        instance_double(DbRestore::DumpFetcher, call: fetched_path)
      end
      expect(rebuild(env: { 'yes' => '1' }, fetcher: nil).call).to eq(0)
      expect(out.string).to include("- Running 'bundle exec cap production db:dump'")
      expect(DbRestore::FetchState.current.active_at).to be_present
    end

    it 'marks its fetch failed on a Ctrl-C during the fetch' do
      allow(fetcher).to receive(:call).and_raise(Interrupt)
      expect(rebuild(env: { 'yes' => '1' }).call).to eq(130)
      expect(DbRestore::FetchState.current).to have_attributes(failed?: true, error: I18n.t('db_restore.errors.interrupted', locale: :en))
    end

    it 'marks its fetch failed when cap fails' do
      allow(fetcher).to receive(:call).and_raise(DbRestore::CommandFailed, "'bundle exec cap production db:dump' failed")
      expect(rebuild(env: { 'yes' => '1' }).call).to eq(1)
      expect(DbRestore::FetchState.current).to have_attributes(failed?: true, error: "'bundle exec cap production db:dump' failed")
    end
  end

  describe 'resume=1' do
    it 'resumes the interrupted run holding the lock, reloading its dump inline' do
      run = lock_with_run(status: 'interrupted', mode: 'command', dump_path: tiny_dump)
      expect(rebuild(env: { 'resume' => '1' }).call).to eq(0)
      expect(restorer_class.instances.first.options).to include(run:, mode: 'resume', queues:)
      expect(out.string).to include("Resuming run ##{run.id}", 'DB sync: green')
      expect(fetcher).not_to have_received(:call)
    end

    it 'refuses when no restore waits to be resumed' do
      expect(rebuild(env: { 'resume' => '1' }).call).to eq(1)
      expect(out.string).to include('no interrupted restore to resume')
      expect(restorer_class.instances).to be_empty
    end
  end

  it 'takes the safety snapshot only with snapshot=1' do
    rebuild(env: { 'yes' => '1' }).call
    expect(snapshot_class).not_to have_received(:new)
    rebuild(env: { 'yes' => '1', 'snapshot' => '1' }).call
    expect(snapshot_class).to have_received(:new).once
    expect(Ops::RestoreRun.last.confirmations).to include('skip_snapshot' => false)
  end
end

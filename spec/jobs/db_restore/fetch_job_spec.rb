# frozen_string_literal: true

require 'rails_helper'

# DbRestore::DumpFetcher is always stubbed: never cap, never SSH, never the real goggles_main/db/dump.
RSpec.describe DbRestore::FetchJob do
  include ActiveSupport::Testing::TimeHelpers

  let(:dir) { Dir.mktmpdir('fetch-job') }
  let(:dump) { File.join(dir, 'production-0547-backup.sql.bz2').tap { |path| File.write(path, 'dump') } }

  before(:each) do
    Ops::Snapshot.where(key: DbRestore::FetchState::KEY).delete_all
    allow(Drift::Notifier).to receive(:ping)
  end

  after(:each) do
    FileUtils.rm_rf(dir)
    Ops::Database.reset_state!
  end

  # Stubs DbRestore::DumpFetcher.new: the fetcher prints +lines+ on its +out+, then returns +dump+ or raises +error+.
  def stub_fetcher(lines: [], error: nil)
    allow(DbRestore::DumpFetcher).to receive(:new) do |runner:, out:, **|
      expect(runner).to be_a(DbRestore::CommandCapture)
      lines.each { |line| out.puts(line) }
      instance_double(DbRestore::DumpFetcher).tap do |fetcher|
        error ? allow(fetcher).to(receive(:call).and_raise(error)) : allow(fetcher).to(receive(:call).and_return(dump))
      end
    end
  end

  it 'runs on the maintenance queue' do
    expect(described_class.new.queue_name).to eq('maintenance')
  end

  it 'fetches, records the dump, logs the event and pings the pages' do
    state = DbRestore::FetchState.start!(via: 'page')
    stub_fetcher
    described_class.perform_now(fetch_id: state.id)
    expect(DbRestore::FetchState.current).to have_attributes(status: 'done', dump_path: dump, bytes: 4)
    expect(Ops::Event.last).to have_attributes(kind: 'db_restore.fetched', level: 'info')
    expect(Ops::Event.last.data).to include('dump' => File.basename(dump))
    expect(Drift::Notifier).to have_received(:ping)
  end

  it 'reports the output lines as activity of the running fetch' do
    state = DbRestore::FetchState.start!(via: 'page')
    stub_fetcher(lines: ["- Running 'bundle exec cap production db:dump'"])
    described_class.perform_now(fetch_id: state.id)
    expect(DbRestore::FetchState.current.active_at).to be_present
  end

  it 'records a failed command with the output tail' do
    state = DbRestore::FetchState.start!(via: 'page')
    stub_fetcher(lines: ['Permission denied (publickey)'],
                 error: DbRestore::CommandFailed.new("'bundle exec cap production db:dump' failed"))
    described_class.perform_now(fetch_id: state.id)
    expect(DbRestore::FetchState.current).to have_attributes(failed?: true, error: "'bundle exec cap production db:dump' failed",
                                                             output: include('Permission denied (publickey)'))
    expect(Ops::Event.last).to have_attributes(kind: 'db_restore.fetch_failed', level: 'error')
    expect(Drift::Notifier).to have_received(:ping)
  end

  it 'names the class of an unexpected error' do
    state = DbRestore::FetchState.start!(via: 'page')
    stub_fetcher(error: Errno::EACCES.new('db/dump'))
    described_class.perform_now(fetch_id: state.id)
    expect(DbRestore::FetchState.current.error).to start_with('Errno::EACCES:')
  end

  it 'does nothing when no fetch was started' do
    allow(DbRestore::DumpFetcher).to receive(:new)
    described_class.perform_now(fetch_id: 'none')
    expect(DbRestore::DumpFetcher).not_to have_received(:new)
    expect(DbRestore::FetchState.current).to be_nil
  end

  it 'leaves a lost fetch alone' do
    state = DbRestore::FetchState.start!(via: 'page')
    allow(DbRestore::DumpFetcher).to receive(:new)
    travel(31.minutes) { described_class.perform_now(fetch_id: state.id) }
    expect(DbRestore::DumpFetcher).not_to have_received(:new)
    expect(DbRestore::FetchState.current.status).to eq('running')
  end

  it 'does nothing for another fetch (a stale job)' do
    state = DbRestore::FetchState.start!(via: 'terminal')
    allow(DbRestore::DumpFetcher).to receive(:new)
    described_class.perform_now(fetch_id: 'stale')
    expect(DbRestore::DumpFetcher).not_to have_received(:new)
    expect(DbRestore::FetchState.current).to have_attributes(status: 'running', id: state.id)
  end

  it 'marks its start before running cap' do
    state = DbRestore::FetchState.start!(via: 'page')
    allow(DbRestore::DumpFetcher).to receive(:new) do
      expect(DbRestore::FetchState.current.job_started_at).to be_present
      instance_double(DbRestore::DumpFetcher, call: dump)
    end
    described_class.perform_now(fetch_id: state.id)
    expect(DbRestore::DumpFetcher).to have_received(:new)
  end

  it 'never starts cap again when re-run after a server restart: the fetch fails instead' do
    state = DbRestore::FetchState.start!(via: 'page')
    DbRestore::FetchState.mark_job_started!(id: state.id)
    allow(DbRestore::DumpFetcher).to receive(:new)
    described_class.perform_now(fetch_id: state.id)
    expect(DbRestore::DumpFetcher).not_to have_received(:new)
    expect(DbRestore::FetchState.current).to have_attributes(failed?: true, error: I18n.t('db_sync.fetch.restarted'))
  end

  it 'leaves another fetch alone when a DB restore drops the job' do
    state = DbRestore::FetchState.start!(via: 'terminal')
    lock_with_run
    described_class.perform_now(fetch_id: 'stale')
    expect(DbRestore::FetchState.current).to have_attributes(status: 'running', id: state.id)
  end

  it 'marks the fetch failed when a DB restore drops the job' do
    state = DbRestore::FetchState.start!(via: 'page')
    lock_with_run
    allow(DbRestore::DumpFetcher).to receive(:new)
    described_class.perform_now(fetch_id: state.id)
    expect(DbRestore::DumpFetcher).not_to have_received(:new)
    expect(DbRestore::FetchState.current).to have_attributes(failed?: true, error: I18n.t('db_sync.fetch.skipped'))
  end
end

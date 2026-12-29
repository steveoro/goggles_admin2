# frozen_string_literal: true

require 'rails_helper'
require_relative '../services/season_board/disk_fixtures'

RSpec.describe MeetingCrawlJob do
  include SeasonBoardDiskFixtures

  # Scriptable stand-in for CrawlerClient: #status returns the head of +statuses+ (the last one
  # repeats; Procs are called with the fake clock time); #pull_meeting runs +on_pull+ and
  # switches to +after_pull+.
  let(:fake_crawler_class) do
    Class.new do
      attr_accessor :statuses, :after_pull, :on_pull, :pull_result
      attr_reader :pulls

      def initialize(clock)
        @clock = clock
        @pulls = []
        @statuses = []
        @after_pull = []
        @pull_result = CrawlerClient::Result.new(ok: true, code: 200, body: {}, error: nil)
      end

      def status
        item = @statuses.size > 1 ? @statuses.shift : @statuses.first
        item.respond_to?(:call) ? item.call(@clock.call) : item
      end

      def pull_meeting(season_id:, url:)
        @pulls << { season_id:, url: }
        on_pull&.call
        @statuses = after_pull.dup if pull_result.ok?
        pull_result
      end
    end
  end

  let(:data_dir) { Dir.mktmpdir('meeting-crawl-job') }
  let(:fin_id) { '150091' }
  let(:url) { results_url(fin_id) }
  let(:season) { FactoryBot.build_stubbed(:season, id: 262) }
  let(:activity_log) { SeasonBoard::ActivityLog.new }
  let(:calendar) { nil }
  let(:db_index) { instance_double(SeasonBoard::DbIndex, calendar_for: calendar) }
  let(:launch_result) { :already_running }
  let(:launcher) { instance_double(CrawlerLauncher, ensure_running!: launch_result, ensure_current!: :current) }
  # (in the past, so that the files written by the fake crawl have a real mtime after the fake-clock start)
  let(:start_time) { 10.minutes.ago.change(usec: 0) }
  let(:clock_state) { { now: start_time, slept: [] } }
  let(:clock) { -> { clock_state[:now] } }
  let(:crawler) { fake_crawler_class.new(clock) }

  def ts(time) = time.utc.strftime('%Y%m%d-%H%M%S')

  def idle_status(time = start_time - 1.hour) = { 'timestamp' => ts(time), 'status' => 'OK, done, idle', 'detail' => 'Done.' }

  def running_status(time) = { 'timestamp' => ts(time), 'status' => 'OK, processing 1/1', 'detail' => 'Processing' }

  # Crawl end status, written "now" (fake clock)
  def done_now = ->(now) { { 'timestamp' => ts(now), 'status' => 'OK, done, idle', 'detail' => 'Direct URL processing done' } }

  def write_snapshot(rows)
    FedernuotoWatch::StateStore.new.update { |state| state.merge('rows' => rows) }
  end

  def linked_calendar
    meeting = SeasonBoard::DbIndex::MeetingInfo.new(id: 19_000, description: 'M', code: 'm', header_date: nil, cancelled: false,
                                                    results_acquired: false, manifest: true, mir_count: 0, mrr_count: 0)
    SeasonBoard::DbIndex::CalendarInfo.new(id: 1700, fin_event_id: fin_id, meeting_id: 19_000, meeting_code: 'm', meeting_name: 'M',
                                           meeting_place: 'X', scheduled_date: '8', year: '2026', month: 'Nov', cancelled: false,
                                           results_link: nil, meeting:)
  end

  def age!(path, time = 2.hours.ago.to_time)
    File.utime(time, time, path)
    path
  end

  def perform(job_url = url)
    described_class.perform_now(season_id: 262, fin_event_id: fin_id, url: job_url)
  end

  def crawl_entry = activity_log.entry(fin_id, :crawl)

  before(:each) do
    FileUtils.rm_f([SeasonBoard::ActivityLog.default_path, FedernuotoWatch::StateStore.default_path])
    write_snapshot([{ 'key' => 'k', 'url' => url, 'date' => '08/11', 'year' => '2026' }])
    allow(GogglesDb::Season).to receive(:find_by).with(id: 262).and_return(season)
    allow(SeasonBoard::DbIndex).to receive(:new).and_return(db_index)
    allow(SeasonBoard::Notifier).to receive(:ping)
    allow(SeasonBoard::Snapshot).to receive(:invalidate!)
    # (0.10.104: the tidy-up reads the crawler status file; none here = idle)
    allow(SystemStatus::CrawlerProbe).to receive(:status_path).and_return(Pathname.new(data_dir).join('no-crawler-status.json'))
    state = clock_state
    described_class.clock = clock
    described_class.sleeper = lambda { |seconds|
      state[:slept] << seconds
      state[:now] += seconds
    }
    described_class.crawler_client_factory = -> { crawler }
    described_class.launcher_factory = -> { launcher }
    described_class.data_dir = data_dir
    crawler.statuses = [idle_status]
    crawler.after_pull = [idle_status, running_status(start_time), done_now]
  end

  after(:each) do
    described_class.clock = -> { Time.current }
    described_class.sleeper = ->(seconds) { sleep(seconds) }
    described_class.crawler_client_factory = -> { CrawlerClient.new }
    described_class.launcher_factory = -> { CrawlerLauncher.new }
    described_class.data_dir = nil
    FileUtils.rm_rf(data_dir)
    FileUtils.rm_f([SeasonBoard::ActivityLog.default_path, FedernuotoWatch::StateStore.default_path])
  end

  it 'is enqueued on the background queue' do
    expect { described_class.perform_later(season_id: 262, fin_event_id: fin_id, url:) }
      .to have_enqueued_job(described_class).on_queue('background')
  end

  it 'keeps the concurrency limit above the crawl timeout' do
    expect(described_class.concurrency_duration).to be > described_class::CRAWL_TIMEOUT + described_class::IDLE_WAIT_TIMEOUT
  end

  context 'when the crawl yields results (unlinked meeting)' do
    before(:each) do
      crawler.on_pull = lambda {
        write_json('results.new', 'm.json', lt2_hash(fin_id:, results: true))
        write_file('manifests', 'manifest-m.pdf', '%PDF')
      }
    end

    it 'crawls the snapshot URL in layout-2 direct mode & closes the activity as done' do
      perform
      expect(crawler.pulls).to eq([{ season_id: 262, url: }])
      expect(crawl_entry).to have_attributes(status: :done, message: 'results found')
      expect(File).to exist(path_for('results.new', 'm.json'))
      expect(File).to exist(path_for('manifests', 'manifest-m.pdf'))
      expect(SeasonBoard::Notifier).to have_received(:ping)
      expect(SeasonBoard::Snapshot).to have_received(:invalidate!).with(262)
    end

    it 'enqueues a pipeline planner pass at the end (phase 10: the crawled source gets prepared)' do
      expect { perform }.to have_enqueued_job(PipelinePlannerJob).with(trigger: 'MeetingCrawlJob')
    end

    it 'refuses an automatic crawl while the automation master switch is off' do
      activity_log.queue!(fin_id, kind: :crawl, origin: :auto, url:)
      DataFix::Automation.store!(:enabled, false)
      perform
      expect(crawler.pulls).to eq([])
      expect(crawl_entry).to have_attributes(status: :failed, message: I18n.t('pipeline_automation.reasons.automation_paused'))
    end

    it 'reads the origin passed by the Scheduler; a manual crawl runs with the automation off' do
      DataFix::Automation.store!(:enabled, false)
      described_class.perform_now(season_id: 262, fin_event_id: fin_id, url:, origin: 'manual')
      expect(crawler.pulls).to eq([{ season_id: 262, url: }])
    end

    it 'fails closed: an unreadable switch refuses an automatic crawl' do
      allow(Ops::Setting).to receive(:fetch).and_call_original
      allow(Ops::Setting).to receive(:fetch).with('automation.enabled', true).and_raise(ActiveRecord::StatementInvalid, 'database is locked')
      described_class.perform_now(season_id: 262, fin_event_id: fin_id, url:, origin: 'auto')
      expect(crawler.pulls).to eq([])
    end

    it 'pauses after the crawl' do
      perform
      expect(clock_state[:slept].last).to eq(described_class::PAUSE_AFTER_CRAWL)
    end

    it 'inherits the origin of the queued entry' do
      activity_log.queue!(fin_id, kind: :crawl, origin: :auto, url:)
      perform
      expect(crawl_entry).to have_attributes(origin: :auto, status: :done)
    end
  end

  context 'when the crawl yields results for a linked meeting' do
    let(:calendar) { linked_calendar }

    it 'moves only the re-downloaded manifest PDF to manifests.done' do
      crawler.on_pull = lambda {
        write_json('results.new', 'm.json', lt2_hash(fin_id:, results: true))
        write_file('manifests', 'manifest-m.pdf', '%PDF')
      }
      perform
      expect(crawl_entry).to have_attributes(status: :done, message: 'results found')
      expect(File).to exist(path_for('results.new', 'm.json'))
      expect(File).not_to exist(path_for('manifests', 'manifest-m.pdf'))
      expect(File).to exist(path_for('manifests.done', 'manifest-m.pdf'))
    end
  end

  context 'when the crawl is result-free for a linked meeting' do
    let(:calendar) { linked_calendar }

    # (0.10.104: moved, never deleted: the LT2 to the run backup folder, the PDF to manifests.done)
    it 'moves away only the fresh redundant LT2 & manifest PDF' do
      old_lt2 = age!(write_json('results.new', 'old.json', lt2_hash(fin_id:)))
      old_pdf = age!(write_file('manifests', 'manifest-old.pdf', '%PDF'))
      other = write_json('results.new', 'other.json', lt2_hash(fin_id: '150092'))
      crawler.on_pull = lambda {
        write_json('results.new', 'm.json', lt2_hash(fin_id:))
        write_file('manifests', 'manifest-m.pdf', '%PDF')
      }
      perform
      expect(crawl_entry.status).to eq(:done)
      expect(crawl_entry.message).to start_with('no results yet')
      expect(File).not_to exist(path_for('results.new', 'm.json'))
      expect(File).not_to exist(path_for('manifests', 'manifest-m.pdf'))
      expect(Dir.glob(File.join(data_dir, 'results.backup', '262', 'cleanup-*', 'm.json')).size).to eq(1)
      expect([old_lt2, old_pdf, other]).to all(satisfy { |path| File.exist?(path) })
      journal = Dir.glob(File.join(data_dir, 'results.backup', '262', 'cleanup-*', 'MOVES.txt')).first
      expect(File.readlines(journal).map { |line| line.chomp.split("\t").last }).to contain_exactly(
        start_with('results.new/262/m.json -> results.backup/262/cleanup-'), 'manifests/262/manifest-m.pdf -> manifests.done/262/manifest-m.pdf'
      )
      expect(Ops::Event.where(kind: 'board.crawl_finished').last.data['cleanup']).to include('moves' => 2, 'backup_dir' => start_with('results.backup/262/'))
    end

    it 'survives a failing tidy-up: the crawl still ends done, the error is reported' do
      crawler.on_pull = -> { write_json('results.new', 'm.json', lt2_hash(fin_id:)) }
      allow_any_instance_of(Sources::Cleanup::Mover).to receive(:to_backup).and_raise(Errno::EIO, 'disk trouble') # rubocop:disable RSpec/AnyInstance
      perform
      expect(crawl_entry).to have_attributes(status: :done, message: 'no results yet (clean-up stopped by an error)')
      expect(File).to exist(path_for('results.new', 'm.json'))
      expect(Ops::Event.where(kind: 'board.crawl_finished').last.data.dig('cleanup', 'skipped').join).to include('disk trouble')
    end

    it 'tidies nothing while a preparation of the same FIN id is queued (Sources::Cleanup::Safety)' do
      crawler.on_pull = -> { write_json('results.new', 'm.json', lt2_hash(fin_id:)) }
      activity_log.queue!(fin_id, kind: :prepare, origin: :manual)
      perform
      expect(crawl_entry).to have_attributes(status: :done, message: 'no results yet (clean-up skipped: busy_activity)')
      expect(File).to exist(path_for('results.new', 'm.json'))
    end

    it 'keeps a fresh LT2 having an LT4 working copy or phase files' do
      write_json('results.new', 'm-lt4.json', lt4_hash(fin_id:))
      crawler.on_pull = -> { write_json('results.new', 'm.json', lt2_hash(fin_id:)) }
      perform
      expect(crawl_entry).to have_attributes(status: :done, message: 'no results yet')
      expect(File).to exist(path_for('results.new', 'm.json'))
    end
  end

  context 'when the result-free crawl is for an unlinked meeting' do
    it 'keeps every file (0.20.8: and says the page gave the manifest)' do
      crawler.on_pull = lambda {
        write_json('results.new', 'm.json', lt2_hash(fin_id:))
        write_file('manifests', 'manifest-m.pdf', '%PDF')
      }
      perform
      expect(crawl_entry).to have_attributes(status: :done, message: 'manifest found, no results yet')
      expect(File).to exist(path_for('results.new', 'm.json'))
      expect(File).to exist(path_for('manifests', 'manifest-m.pdf'))
    end
  end

  it 'fails when no fresh output file shows up for the FIN id' do
    age!(write_json('results.new', 'old.json', lt2_hash(fin_id:, results: true)))
    perform
    expect(crawl_entry).to have_attributes(status: :failed, message: 'no output file found for this FIN id')
  end

  # (0.20.61) The server keeps the code of its start: it is renewed before the crawl, once no other crawl runs.
  it 'checks the code of the crawler server before starting the crawl' do
    order = []
    allow(launcher).to receive(:ensure_running!) { order << :running and :already_running }
    allow(launcher).to receive(:ensure_current!) { order << :current and :restarted }
    crawler.on_pull = -> { order << :pull }
    perform
    expect(order).to eq(%i[running current pull])
  end

  it 'fails without starting the crawl when the server runs older code and cannot be renewed' do
    allow(launcher).to receive(:ensure_current!).and_return(:busy)
    perform
    expect(crawl_entry).to have_attributes(status: :failed, message: a_string_including('older code', 'busy'))
    expect(crawler.pulls).to be_empty
  end

  it 'fails when the crawler server cannot be started' do
    allow(launcher).to receive(:ensure_running!).and_return(:failed)
    perform
    expect(crawl_entry.status).to eq(:failed)
    expect(crawl_entry.message).to include('cannot be started')
    expect(crawler.pulls).to be_empty
    expect(SeasonBoard::Notifier).to have_received(:ping)
  end

  it 'fails with a timeout when the crawl never ends' do
    crawler.after_pull = [->(now) { running_status(now) }]
    perform
    expect(crawl_entry).to have_attributes(status: :failed, message: 'timeout after 30 min')
    expect(clock_state[:now] - start_time).to be >= described_class::CRAWL_TIMEOUT
  end

  it 'fails when the crawler reports an error' do
    crawler.after_pull = [->(now) { { 'timestamp' => ts(now), 'status' => 'ERROR', 'detail' => 'TimeoutError: boom' } }]
    perform
    expect(crawl_entry).to have_attributes(status: :failed, message: 'crawler error: TimeoutError: boom')
  end

  it 'fails when the crawler API call is refused' do
    crawler.pull_result = CrawlerClient::Result.new(ok: false, code: nil, body: nil, error: 'Errno::ECONNREFUSED')
    perform
    expect(crawl_entry.status).to eq(:failed)
    expect(crawl_entry.message).to include('ECONNREFUSED')
  end

  it 'does not mistake the previous (unchanged) final status for the end of the crawl' do
    crawler.on_pull = -> { write_json('results.new', 'm.json', lt2_hash(fin_id:, results: true)) }
    same_second = idle_status(start_time)
    crawler.statuses = [same_second]
    crawler.after_pull = [same_second, same_second, done_now]
    perform
    expect(crawl_entry.status).to eq(:done)
    expect(clock_state[:slept].count(described_class::POLL_INTERVAL)).to eq(3)
  end

  describe 'waiting for another crawl' do
    it 'waits until a live crawl ends before calling the API' do
      crawler.statuses = [running_status(start_time), running_status(start_time), idle_status(start_time)]
      crawler.on_pull = -> { write_json('results.new', 'm.json', lt2_hash(fin_id:, results: true)) }
      perform
      expect(crawler.pulls.size).to eq(1)
      expect(crawl_entry.status).to eq(:done)
    end

    it 'gives up when the other crawl is still running after the idle wait timeout' do
      crawler.statuses = [->(now) { running_status(now) }]
      perform
      expect(crawler.pulls).to be_empty
      expect(crawl_entry).to have_attributes(status: :failed, message: 'crawler busy with another crawl (OK, processing 1/1)')
    end

    it 'ignores a stale running status file (a dead run)' do
      crawler.statuses = [running_status(start_time - 2.hours)]
      crawler.on_pull = -> { write_json('results.new', 'm.json', lt2_hash(fin_id:, results: true)) }
      perform
      expect(crawler.pulls.size).to eq(1)
      expect(crawl_entry.status).to eq(:done)
    end
  end

  describe 'URL & season checks' do
    it 'fails without crawling when the FIN id is neither on the watcher snapshot nor on an Eventi calendar' do
      write_snapshot([{ 'key' => 'k', 'url' => results_url('150099') }])
      perform
      expect(crawler.pulls).to be_empty
      expect(crawl_entry).to have_attributes(status: :failed, message: 'FIN id neither on the watcher snapshot nor on the Eventi calendar')
    end

    it 'crawls the snapshot URL, not the given one' do
      crawler.on_pull = -> { write_json('results.new', 'm.json', lt2_hash(fin_id:, results: true)) }
      perform("https://evil.example.com/risultati/#{fin_id}:x.html")
      expect(crawler.pulls).to eq([{ season_id: 262, url: }])
    end

    # 0.10.102: a link-less snapshot row adopting the link of the FIN 'Eventi' calendar (SeasonBoard::CalendarIndex)
    context "with a link adopted from the FIN 'Eventi' calendar" do
      let(:adopted_url) { results_url(fin_id).sub('some-meeting', 'sardinia-in-water') }
      let(:linked_rows) do
        (1..3).map { |day| { 'key' => "k#{day}", 'url' => results_url("15000#{day}"), 'date' => "0#{day}/10", 'year' => '2026', 'place' => "City#{day}" } }
      end

      let(:eventi) { SeasonBoard::CalendarIndex::EVENTI_START_URL }

      def cagliari_row(url: '') = { 'key' => 'k', 'url' => url, 'date' => '22/11', 'year' => '2026', 'place' => 'Cagliari' }

      def write_snapshot(rows, last_checked: '2026-11-25T10:30:00+01:00')
        FedernuotoWatch::StateStore.new.update { |state| state.merge('rows' => rows, 'last_checked' => last_checked) }
      end

      before(:each) do
        allow(GogglesDb::Season).to receive(:find_by).with(id: 262)
                                                     .and_return(FactoryBot.build_stubbed(:season, id: 262, begin_date: Date.new(2026, 10, 1),
                                                                                                   end_date: Date.new(2027, 9, 30)))
        rows = (1..3).map { |day| "#{eventi},2026-10-0#{day},false,M#{day},City#{day} (XX),#{results_url("15000#{day}")},2026\n" }
        write_file('calendar.new', '20261125-262-2-FIN-calendar.csv',
                   "startURL,date,isCancelled,name,place,meetingUrl,year\n#{rows.join}#{eventi},2026-11-22,false,Sardinia,Cagliari (CA),#{adopted_url},2026\n")
      end

      it 'crawls the adopted URL re-derived from the calendar file, not the given one' do
        write_snapshot(linked_rows + [cagliari_row])
        crawler.on_pull = -> { write_json('results.new', 'm.json', lt2_hash(fin_id:, results: true)) }
        perform('https://evil.example.com/risultati/150091:x.html')
        expect(crawler.pulls).to eq([{ season_id: 262, url: adopted_url }])
        expect(crawl_entry.status).to eq(:done)
      end

      # 0.20.8: the 'Eventi' page as a fallback of the 'Riepilogo Eventi' one
      it 'falls back to the Eventi link of the FIN id when no snapshot row has it nor adopts it' do
        write_snapshot(linked_rows) # (e.g. FIN removed the meeting from the summary page)
        crawler.on_pull = -> { write_json('results.new', 'm.json', lt2_hash(fin_id:, results: true)) }
        perform('https://evil.example.com/risultati/150091:x.html')
        expect(crawler.pulls).to eq([{ season_id: 262, url: adopted_url }])
        expect(crawl_entry.status).to eq(:done)
      end

      it 'refuses a FIN id when the calendar is too old to lend anything' do
        write_snapshot(linked_rows + [cagliari_row], last_checked: '2026-12-20T10:30:00+01:00')
        perform
        expect(crawler.pulls).to be_empty
        expect(crawl_entry).to have_attributes(status: :failed, message: 'FIN id neither on the watcher snapshot nor on the Eventi calendar')
      end
    end

    it 'fails for an unknown season' do
      allow(GogglesDb::Season).to receive(:find_by).with(id: 262).and_return(nil)
      perform
      expect(crawl_entry).to have_attributes(status: :failed, message: 'unknown season 262')
    end
  end

  it 'closes the activity as failed (without raising) on unexpected errors' do
    allow(launcher).to receive(:ensure_running!).and_raise(ArgumentError, 'kaboom')
    expect { perform }.not_to raise_error
    expect(crawl_entry).to have_attributes(status: :failed, message: 'error: ArgumentError: kaboom')
    expect(SeasonBoard::Notifier).to have_received(:ping)
  end

  describe 'ops event log' do
    def last_event = Ops::Event.where(subject_type: 'fin_event', subject_key: fin_id).recent.first

    it 'records board.crawl_finished when the crawl ends' do
      crawler.on_pull = -> { write_json('results.new', 'm.json', lt2_hash(fin_id:, results: true)) }
      expect { perform }.to change(Ops::Event, :count).by(1)
      expect(last_event).to have_attributes(kind: 'board.crawl_finished', level: 'success', actor: 'job', season_id: 262,
                                            link_path: '/season_board')
      expect(last_event.data).to eq('status' => 'done', 'message' => 'results found')
    end

    it 'records board.crawl_failed when the crawl fails' do
      allow(GogglesDb::Season).to receive(:find_by).with(id: 262).and_return(nil)
      expect { perform }.to change(Ops::Event, :count).by(1)
      expect(last_event).to have_attributes(kind: 'board.crawl_failed', level: 'error')
      expect(last_event.data['message']).to eq('unknown season 262')
    end

    it 'still closes the activity when the event write fails' do
      allow(Ops::Event).to receive(:create!).and_raise(ActiveRecord::StatementTimeout, 'database is locked')
      crawler.on_pull = -> { write_json('results.new', 'm.json', lt2_hash(fin_id:, results: true)) }
      expect { perform }.not_to raise_error
      expect(crawl_entry).to have_attributes(status: :done, message: 'results found')
    end
  end
end

# frozen_string_literal: true

require 'rails_helper'
require 'fugit'
require_relative '../services/season_board/board_rows'

RSpec.describe SeasonRecheckJob do
  include SeasonBoardRows
  include ActiveSupport::Testing::TimeHelpers

  let(:season) { FactoryBot.build_stubbed(:season, id: 262) }
  let(:activity_log) { SeasonBoard::ActivityLog.new }
  let(:rows) { [] }
  let(:builder) { instance_double(SeasonBoard::Builder, call: board_result(rows)) }

  before(:each) do
    FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
    allow(SeasonBoard::Builder).to receive_messages(latest_season: season, new: builder)
    allow(SeasonBoard::Scheduler).to receive_messages(crawl!: true, calendar_crawl!: true)
  end

  after(:each) { FileUtils.rm_f(SeasonBoard::ActivityLog.default_path) }

  it 'is enqueued on the background queue' do
    expect { described_class.perform_later }.to have_enqueued_job(described_class).on_queue('background')
  end

  it 'is scheduled every 3 hours as season_board_recheck, on the background queue, off the watcher minutes (0.20.8)' do
    recurring = ActiveSupport::ConfigurationFile.parse(Rails.root.join('config/recurring.yml'))
    task = recurring.dig('production', 'season_board_recheck')
    expect(task).to include('class' => described_class.name, 'queue' => 'background')
    cron = Fugit.parse(task['schedule'])
    expect(cron).to be_a(Fugit::Cron)
    expect(cron.minutes).not_to include(0, 30)
    expect(cron.hours).to eq([0, 3, 6, 9, 12, 15, 18, 21])
  end

  context 'with past & future rows' do
    let(:rows) do
      [
        board_row(fin_event_id: '1', state: :structure_committed, action: :check_results, last_date: Date.current - 10),
        board_row(fin_event_id: '2', state: :structure_committed, action: nil, last_date: Date.current + 3),
        board_row(fin_event_id: '3', state: :link_not_crawled, action: :crawl, last_date: Date.current - 2),
        board_row(fin_event_id: '4', state: :link_not_crawled, action: :crawl, last_date: Date.current + 5),
        board_row(fin_event_id: '5', state: :committed_with_results, last_date: Date.current - 20),
        board_row(fin_event_id: '6', state: :link_not_crawled, action: :crawl, last_date: Date.current - 1, busy: true)
      ]
    end

    it 'auto-crawls the past rows still without results, most recent first' do
      expect(described_class.perform_now).to eq(%w[3 1])
      expect(SeasonBoard::Scheduler).to have_received(:crawl!).with(season_id: 262, fin_event_id: '3', url: rows[2].url, origin: :auto).ordered
      expect(SeasonBoard::Scheduler).to have_received(:crawl!).with(season_id: 262, fin_event_id: '1', url: rows[0].url, origin: :auto).ordered
    end

    it 'stores its board build as the board summary' do
      described_class.perform_now
      expect(SeasonBoard::Snapshot.read(262).rows.map(&:fin_event_id)).to eq(%w[1 2 3 4 5 6])
    end

    it 'skips rows crawled less than 6 hours ago' do
      activity_log.queue!('3', kind: :crawl, origin: :auto, url: rows[2].url)
      activity_log.finish!('3', kind: :crawl, status: :done)
      expect(described_class.perform_now).to eq(%w[1])
    end

    it 'crawls again after 6 hours a row whose meeting ended within the week, after 20 hours an older one (0.20.8)' do
      travel_to(7.hours.ago) do
        %w[1 3].each do |id|
          activity_log.queue!(id, kind: :crawl, origin: :auto, url: rows.first.url)
          activity_log.finish!(id, kind: :crawl, status: :done)
        end
      end
      expect(described_class.perform_now).to eq(%w[3])
    end

    it 'crawls again rows whose last attempt is older than 20 hours' do
      travel_to(21.hours.ago) do
        activity_log.queue!('3', kind: :crawl, origin: :auto, url: rows[2].url)
        activity_log.finish!('3', kind: :crawl, status: :failed)
      end
      expect(described_class.perform_now).to eq(%w[3 1])
    end
  end

  # 0.20.8: every past meeting still without results (SeasonBoard::ResultsCheck), not only the committed structures
  context 'with past meetings in review or ready to commit with their structure only' do
    let(:rows) do
      [
        board_row(fin_event_id: '150115', state: :ready_to_commit, action: :commit, last_date: Date.current - 1, flags: [:link_adopted]),
        board_row(fin_event_id: '2', state: :in_review, action: :resume_review, last_date: Date.current - 4),
        board_row(fin_event_id: '3', state: :structure_ready, action: :review_structure, last_date: Date.current - 9),
        board_row(fin_event_id: '4', state: :needs_review, action: :resume_review, last_date: Date.current + 2),
        board_row(fin_event_id: '5', state: :results_ready, action: :review_results, last_date: Date.current - 2),
        board_row(fin_event_id: '6', state: :structure_committed, last_date: Date.current - 3, flags: %i[removed_from_fin eventi_listed]),
        board_row(fin_event_id: '7', state: :structure_committed, last_date: Date.current - 3, flags: [:removed_from_fin])
      ]
    end

    it 'crawls them again (most recent first), never a future one, one with results, or one gone from both FIN pages' do
      expect(described_class.perform_now).to eq(%w[150115 6 2 3])
    end
  end

  context 'with future rows whose automatic crawl failed' do
    let(:rows) do
      [
        board_row(fin_event_id: '1', state: :link_not_crawled, action: :crawl, last_date: Date.current + 5),
        board_row(fin_event_id: '2', state: :link_not_crawled, action: :crawl, last_date: Date.current + 9),
        board_row(fin_event_id: '3', state: :link_not_crawled, action: :crawl, last_date: Date.current + 2),
        board_row(fin_event_id: '4', state: :link_not_crawled, action: :crawl, last_date: Date.current - 1),
        board_row(fin_event_id: '5', state: :link_not_crawled, action: :crawl, last_date: nil)
      ]
    end

    def attempt(fin_id, status, at:)
      travel_to(at) do
        activity_log.queue!(fin_id, kind: :crawl, origin: :auto, url: rows.find { |row| row.fin_event_id == fin_id }.url)
        activity_log.finish!(fin_id, kind: :crawl, status:)
      end
    end

    it 'retries the failed crawls older than 20 hours regardless of the date, after the past rows' do
      attempt('1', :failed, at: 21.hours.ago)
      attempt('2', :done, at: 21.hours.ago)
      attempt('3', :failed, at: 2.hours.ago)
      attempt('5', :failed, at: 2.days.ago)
      expect(described_class.perform_now).to eq(%w[4 1 5])
    end

    it 'counts the retries within the per-run cap' do
      stub_const("#{described_class}::MAX_CRAWLS_PER_RUN", 2)
      attempt('1', :failed, at: 21.hours.ago)
      attempt('5', :failed, at: 21.hours.ago)
      expect(described_class.perform_now).to eq(%w[4 1])
    end
  end

  context 'with rows whose date matches a local calendar not linked yet' do
    let(:rows) do
      [
        board_row(fin_event_id: '1', state: :link_not_crawled, action: :crawl, last_date: Date.current - 1,
                  flags: [:possible_unlinked_meeting]),
        board_row(fin_event_id: '2', state: :link_not_crawled, action: :crawl, last_date: Date.current - 2),
        board_row(fin_event_id: '3', state: :link_not_crawled, action: :crawl, last_date: Date.current + 4,
                  flags: [:possible_unlinked_meeting]),
        board_row(fin_event_id: '4', state: :structure_committed, action: :check_results, last_date: Date.current - 3,
                  flags: [:possible_unlinked_meeting])
      ]
    end

    it 'leaves them to the operator (no auto-crawl, not even as a failed retry), structure_committed rows unaffected' do
      travel_to(21.hours.ago) do
        activity_log.queue!('3', kind: :crawl, origin: :auto, url: rows[2].url)
        activity_log.finish!('3', kind: :crawl, status: :failed)
      end
      expect(described_class.perform_now).to eq(%w[2 4])
    end
  end

  # 0.10.102: a link adopted from the FIN 'Eventi' calendar
  context 'with adopted rows whose crawls keep failing' do
    let(:rows) do
      [
        board_row(fin_event_id: '150112', state: :link_not_crawled, action: :crawl, last_date: Date.current - 1, flags: [:link_adopted]),
        board_row(fin_event_id: '150115', state: :link_not_crawled, action: :crawl, last_date: Date.current + 9, flags: [:link_adopted]),
        board_row(fin_event_id: '150002', state: :link_not_crawled, action: :crawl, last_date: Date.current - 2)
      ]
    end

    def crawl_event!(fin_event_id, failed:, message: 'crawler error')
      Ops.record_event!(kind: failed ? 'board.crawl_failed' : 'board.crawl_finished', subject_type: 'fin_event', subject_key: fin_event_id,
                        data: { 'status' => failed ? 'failed' : 'done', 'message' => message })
    end

    before(:each) do
      Ops::Event.where(subject_type: 'fin_event').delete_all
      travel_to(21.hours.ago) do
        %w[150112 150115 150002].each do |id|
          activity_log.queue!(id, kind: :crawl, origin: :auto, url: rows.first.url)
          activity_log.finish!(id, kind: :crawl, status: :failed)
        end
      end
    end

    it "stops the unattended crawls after #{SeasonBoard::CrawlFailures::MAX_ADOPTED_FAILURES} consecutive failures (linked rows unaffected)" do
      2.times { crawl_event!('150112', failed: true) }
      3.times { crawl_event!('150115', failed: true) }
      3.times { crawl_event!('150002', failed: true) }
      expect(described_class.perform_now).to eq(%w[150112 150002])
      crawl_event!('150112', failed: true)
      expect(described_class.perform_now).to eq(%w[150002])
    end

    it 'counts only the failures since the last successful crawl, and never a refusal with the automation paused' do
      3.times { crawl_event!('150112', failed: true) }
      crawl_event!('150112', failed: false)
      2.times { crawl_event!('150112', failed: true) }
      3.times { crawl_event!('150115', failed: true, message: I18n.t('pipeline_automation.reasons.automation_paused', locale: :it)) }
      expect(described_class.perform_now).to eq(%w[150112 150002 150115])
    end

    it 'skips the adopted rows when the failures cannot be read (fail closed)' do
      allow(Ops).to receive(:available?).and_return(false)
      expect(described_class.perform_now).to eq(%w[150002])
    end
  end

  context 'when an enqueue fails' do
    let(:rows) do
      [
        board_row(fin_event_id: '1', state: :link_not_crawled, action: :crawl, last_date: Date.current - 1),
        board_row(fin_event_id: '2', state: :link_not_crawled, action: :crawl, last_date: Date.current - 2)
      ]
    end

    it 'logs the error and goes on with the remaining rows' do
      allow(SeasonBoard::Scheduler).to receive(:crawl!).with(hash_including(fin_event_id: '1')).and_raise(StandardError, 'queue DB missing')
      allow(Rails.logger).to receive(:error)
      expect(described_class.perform_now).to eq(%w[2])
      expect(Rails.logger).to have_received(:error).with(/FIN 1.*queue DB missing/)
    end
  end

  context 'with many candidates' do
    let(:rows) do
      (1..20).map { |idx| board_row(fin_event_id: idx.to_s, state: :link_not_crawled, action: :crawl, last_date: Date.current - idx) }
    end

    it 'caps the crawls per run' do
      expect(described_class.perform_now.size).to eq(described_class::MAX_CRAWLS_PER_RUN)
      expect(SeasonBoard::Scheduler).to have_received(:crawl!).exactly(described_class::MAX_CRAWLS_PER_RUN).times
    end

    it 'queues only what the ceiling of 15 outstanding automatic crawls leaves (0.10.103)' do
      (1..12).each { |id| activity_log.queue!("90#{id}", kind: :crawl, origin: :auto) }
      expect(described_class.perform_now.size).to eq(3)
    end
  end

  it 'does nothing without a season' do
    allow(SeasonBoard::Builder).to receive(:latest_season).and_return(nil)
    expect(described_class.perform_now).to eq([])
  end

  it 'queues nothing with the automation master switch off (phase 10)' do
    DataFix::Automation.store!(:enabled, false)
    expect(described_class.perform_now).to eq([])
    expect(builder).not_to have_received(:call)
    expect(SeasonBoard::Scheduler).not_to have_received(:crawl!)
    expect(SeasonBoard::Scheduler).not_to have_received(:calendar_crawl!)
  end

  describe "the daily FIN 'Eventi' calendar crawl (0.10.103)" do
    # (not the 'Eventi' calendar files of the real crawler/data folder: one written there today would answer :crawled_recently)
    before(:each) { allow(SeasonBoard::CalendarIndex).to receive(:candidate_paths).and_return([]) }

    it 'asks for one crawl a day, automatic' do
      described_class.perform_now
      described_class.perform_now
      expect(SeasonBoard::Scheduler).to have_received(:calendar_crawl!).with(season:, origin: :auto).once
      travel(21.hours) { described_class.perform_now }
      expect(SeasonBoard::Scheduler).to have_received(:calendar_crawl!).twice
    end

    it "obeys the 'auto_calendar' switch, the meeting crawls going on" do
      rows << board_row(fin_event_id: '3', state: :link_not_crawled, action: :crawl, last_date: Date.current - 2)
      DataFix::Automation.store!(:auto_calendar, false)
      expect(described_class.perform_now).to eq(%w[3])
      expect(SeasonBoard::Scheduler).not_to have_received(:calendar_crawl!)
    end

    it 'goes on with the meeting crawls when the calendar crawl cannot be queued' do
      rows << board_row(fin_event_id: '3', state: :link_not_crawled, action: :crawl, last_date: Date.current - 2)
      allow(SeasonBoard::CalendarPlanner).to receive(:new).and_raise(RuntimeError, 'boom')
      expect(described_class.perform_now).to eq(%w[3])
    end
  end

  it 'never crawls a row FIN removed from the page (0.10.103)' do
    rows << board_row(fin_event_id: '9', state: :link_not_crawled, action: :crawl, last_date: Date.current - 2, flags: [:removed_from_fin])
    expect(described_class.perform_now).to eq([])
  end
end

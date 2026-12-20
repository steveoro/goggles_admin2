# frozen_string_literal: true

require 'rails_helper'

# 0.20.34 (E3): the automatic crawl of the sure FICR / Go&Swim matches, behind the opt-in switch auto_external_crawl.
RSpec.describe ExternalWatch::CrawlPlanner do
  include ActiveSupport::Testing::TimeHelpers

  let(:season) { Struct.new(:id, :begin_date, :end_date).new(262, Date.new(2026, 9, 1), Date.new(2027, 8, 31)) }
  let(:row_struct) { Struct.new(:fin_event_id, :state, :first_date, :last_date, :name, :busy) }
  let(:open_row) { row_struct.new('150645', :structure_committed, Date.new(2026, 11, 22), Date.new(2026, 11, 22), 'Campionato Indoor', false) }
  let(:rows) { [open_row] }
  let(:activity_log) { SeasonBoard::ActivityLog.new }

  before(:each) do
    FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
    allow(SeasonBoard::Notifier).to receive(:ping)
    allow(SeasonBoard::Snapshot).to receive(:invalidate!)
    travel_to(Time.zone.local(2026, 12, 19, 8))
    DataFix::Automation.store!(:auto_external_crawl, true)
  end

  after(:each) { FileUtils.rm_f(SeasonBoard::ActivityLog.default_path) }

  def plan! = described_class.call(season:, rows:, activity_log:)

  # Ends the automatic crawl of +listing+ in the activity log (its own request key, not the row's FIN slot): with it
  # still queued the scheduler refuses a second one, whatever the trace says (final review of 0.20.40).
  def finish_crawl!(listing, status: :done)
    key = Sources::CrawlRequest.from(kind: listing.site, season_id: season.id, url: listing.url, fin_event_id: listing.fin_event_id).key
    activity_log.finish!(key, kind: :crawl, status:)
  end

  it 'queues the crawl of a sure listing of an ended meeting whose row has no results, under its own key, and leaves a trace' do
    listing = external_listing!(external_id: '2026/22/2000')

    request_key = Sources::CrawlRequest.from(kind: 'ficr', season_id: season.id, url: listing.url, fin_event_id: '150645').key
    expect { expect(plan!).to eq(['150645']) }
      .to have_enqueued_job(SourceCrawlJob).with(hash_including(kind: 'ficr', url: listing.url, fin_event_id: '150645', key: request_key, origin: 'auto'))
    expect(activity_log.reload!.entry(request_key, :crawl)).to have_attributes(status: :queued, origin: :auto, url: listing.url)
    expect(activity_log.entry('150645', :crawl)).to be_nil # (the row's FIN crawl slot, final review of 0.20.34)
    expect(Ops::Event.order(:id).last).to have_attributes(kind: 'external_watch.auto_crawl_queued', subject_type: 'external_listing',
                                                          subject_key: listing.id.to_s, season_id: 262)
  end

  it 'also crawls a listing the operator confirmed, once its meeting has ended' do
    external_listing!(verdict: 'probable', status: 'confirmed')
    expect { expect(plan!).to eq(['150645']) }.to have_enqueued_job(SourceCrawlJob).with(hash_including(origin: 'auto'))
  end

  it 'queues nothing with the switch off (or the master switch off)' do
    external_listing!
    DataFix::Automation.store!(:auto_external_crawl, false)
    expect { expect(plan!).to eq([]) }.not_to have_enqueued_job(SourceCrawlJob)
    DataFix::Automation.store!(:auto_external_crawl, true)
    DataFix::Automation.store!(:enabled, false)
    expect { expect(plan!).to eq([]) }.not_to have_enqueued_job(SourceCrawlJob)
  end

  it 'leaves out the doubtful and decided listings, the meetings not ended yet and the rows with results' do
    rows << row_struct.new('150646', :committed_with_results, Date.new(2026, 11, 29), Date.new(2026, 11, 29), 'Done', false)
    rows << row_struct.new('150647', :link_not_crawled, Date.new(2026, 12, 19), Date.new(2026, 12, 20), 'Today', false)
    external_listing!(external_id: '1', verdict: 'probable')
    external_listing!(external_id: '2', status: 'dismissed')
    external_listing!(external_id: '3', fin_event_id: '150646', first_date: Date.new(2026, 11, 29))
    external_listing!(external_id: '4', fin_event_id: '150647', first_date: Date.new(2026, 12, 19), last_date: Date.new(2026, 12, 20))

    expect { expect(plan!).to eq([]) }.not_to have_enqueued_job(SourceCrawlJob)
  end

  it 'tries a listing once: never again after its automatic crawl, never while the row has a crawl queued or running' do
    listing = external_listing!
    plan!
    finish_crawl!(listing)
    expect { expect(plan!).to eq([]) }.not_to have_enqueued_job(SourceCrawlJob)

    other = external_listing!(external_id: '2026/22/3000', site: 'goandswim', fin_event_id: '150648')
    rows << row_struct.new('150648', :link_not_crawled, Date.new(2026, 11, 22), Date.new(2026, 11, 22), 'Busy', false)
    activity_log.queue!('150648', kind: :crawl, origin: :manual)
    expect { expect(plan!).to eq([]) }.not_to have_enqueued_job(SourceCrawlJob).with(hash_including(url: other.url))
  end

  # (0.20.39 deferred, E2) the trace decides "never twice": unreadable, it must not read as "never tried"
  it 'queues nothing when the trace of the earlier attempts cannot be read' do
    external_listing!
    allow(Ops::Event).to receive(:where).and_call_original
    allow(Ops::Event).to receive(:where).with(hash_including(kind: described_class::EVENT_KIND)).and_raise(ActiveRecord::StatementInvalid, 'disk I/O error')

    expect { expect(plan!).to eq([]) }.not_to have_enqueued_job(SourceCrawlJob)
  end

  # (0.20.39 deferred, E2) a crawl refused at start (switch turned off meanwhile) or dropped by a DB restore never ran
  it 'tries again a listing whose automatic crawl was released after its last queueing, not before', :aggregate_failures do
    listing = external_listing!
    plan!
    finish_crawl!(listing, status: :failed)
    travel(1.minute)
    Ops.record_event!(kind: described_class::RELEASED_KIND, actor: 'job', season_id: 262, subject_type: 'external_listing', subject_key: listing.id)
    travel(1.minute)

    expect { expect(plan!).to eq(['150645']) }.to have_enqueued_job(SourceCrawlJob).with(hash_including(url: listing.url))
    finish_crawl!(listing, status: :failed)
    expect { expect(plan!).to eq([]) }.not_to have_enqueued_job(SourceCrawlJob)
  end

  # (final review of 0.20.40) the trace is written before the crawl is queued: a trace that cannot be written queues
  # nothing (else the same crawl came back at every check); a crawl the scheduler refuses gives its attempt back
  it 'queues nothing when the trace of the attempt cannot be written' do
    external_listing!
    allow(Ops).to receive(:record_event!).and_call_original
    allow(Ops).to receive(:record_event!).with(hash_including(kind: described_class::EVENT_KIND)).and_return(nil)

    expect { expect(plan!).to eq([]) }.not_to have_enqueued_job(SourceCrawlJob)
  end

  it 'tries again a listing whose crawl the scheduler refused', :aggregate_failures do
    listing = external_listing!
    allow(SeasonBoard::Scheduler).to receive(:provider_crawl!).and_return(false)
    expect(plan!).to eq([])
    expect(Ops::Event.order(:id).last(2).map(&:kind)).to eq([described_class::EVENT_KIND, described_class::RELEASED_KIND])

    allow(SeasonBoard::Scheduler).to receive(:provider_crawl!).and_call_original
    travel(1.minute)
    expect { expect(plan!).to eq(['150645']) }.to have_enqueued_job(SourceCrawlJob).with(hash_including(url: listing.url))
  end

  it 'queues one crawl per row (FICR first) and no more than the crawl budget allows' do
    external_listing!(external_id: '1', site: 'goandswim')
    external_listing!(external_id: '2')
    allow(SeasonBoard::CrawlBudget).to receive(:remaining).and_return(1)
    rows << row_struct.new('150649', :link_not_crawled, Date.new(2026, 11, 22), Date.new(2026, 11, 22), 'Other', false)
    external_listing!(external_id: '3', fin_event_id: '150649')

    expect { expect(plan!.size).to eq(1) }.to have_enqueued_job(SourceCrawlJob).with(hash_including(kind: 'ficr')).exactly(:once)
  end
end

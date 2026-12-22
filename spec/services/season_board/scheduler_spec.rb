# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SeasonBoard::Scheduler do
  let(:activity_log) { SeasonBoard::ActivityLog.new }
  let(:fin_id) { '150091' }
  let(:url) { 'https://www.federnuoto.it/home/master/circuito-supermaster/eventi-circuito-supermaster.html#/risultati/150091:m.html' }

  before(:each) do
    FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
    allow(SeasonBoard::Notifier).to receive(:ping)
    allow(SeasonBoard::Snapshot).to receive(:invalidate!)
  end

  after(:each) { FileUtils.rm_f(SeasonBoard::ActivityLog.default_path) }

  describe '.crawl!' do
    def crawl!(origin: :manual)
      described_class.crawl!(season_id: 262, fin_event_id: fin_id, url:, origin:)
    end

    it 'records the queued attempt, enqueues the job, pings & returns true' do
      expect { expect(crawl!(origin: :auto)).to be true }
        .to have_enqueued_job(MeetingCrawlJob).with(season_id: 262, fin_event_id: fin_id, url:, origin: 'auto').on_queue('background')
        .at_priority(described_class::AUTO_PRIORITY)
      expect(activity_log.entry(fin_id, :crawl)).to have_attributes(status: :queued, origin: :auto, url:)
      expect(SeasonBoard::Notifier).to have_received(:ping)
      expect(SeasonBoard::Snapshot).to have_received(:invalidate!).with(262)
    end

    it "queues the operator's crawl first (0.10.103): board 0, Sources 10, automatic calendar 15, automatic crawls 20" do
      crawl!(origin: :manual)
      job = ActiveJob::Base.queue_adapter.enqueued_jobs.last
      expect(job).to include(job: MeetingCrawlJob)
      expect(job[:priority].to_i).to eq(0)
      expect(SourceCrawlJob.new.priority).to eq(10)
      expect([described_class::AUTO_CALENDAR_PRIORITY, described_class::AUTO_PRIORITY]).to eq([15, 20])
    end

    it 'gives an automatic extraction the automatic priority unless one is asked' do
      allow(described_class).to receive(:create_run).and_return(instance_double(Ops::PipelineRun, id: 7))
      expect { described_class.extract!(season_id: 262, fin_event_id: fin_id, origin: :auto, pdf_path: '/x/m.pdf') }
        .to have_enqueued_job(ManifestExtractJob).at_priority(described_class::AUTO_PRIORITY)
    end

    it 'does nothing & returns false when a crawl is already queued or running' do
      activity_log.start!(fin_id, kind: :crawl, origin: :auto, url:)
      expect { expect(crawl!).to be false }.not_to have_enqueued_job(MeetingCrawlJob)
      expect(activity_log.entry(fin_id, :crawl)).to have_attributes(status: :running, origin: :auto)
      expect(SeasonBoard::Notifier).not_to have_received(:ping)
      expect(SeasonBoard::Snapshot).not_to have_received(:invalidate!)
    end

    it 'is not blocked by a running extraction' do
      activity_log.start!(fin_id, kind: :extract)
      expect(crawl!).to be true
    end

    it 'closes the entry as failed & re-raises when the enqueue fails' do
      allow(MeetingCrawlJob).to receive(:perform_later).and_raise(ActiveRecord::ConnectionNotEstablished, 'no queue db')
      expect { crawl! }.to raise_error(ActiveRecord::ConnectionNotEstablished)
      expect(activity_log.entry(fin_id, :crawl)).to have_attributes(status: :failed, message: 'enqueue failed: no queue db')
    end
  end

  describe '.extract!' do
    it 'records the queued extraction & enqueues the job with the engine' do
      expect { expect(described_class.extract!(season_id: 262, fin_event_id: fin_id, engine: 'ollama')).to be true }
        .to have_enqueued_job(ManifestExtractJob).with(season_id: 262, fin_event_id: fin_id, engine: 'ollama').on_queue('background')
      expect(activity_log.entry(fin_id, :extract)).to have_attributes(status: :queued, origin: :manual)
    end

    it 'does nothing & returns false while an extraction is busy' do
      activity_log.queue!(fin_id, kind: :extract, origin: :manual)
      expect { expect(described_class.extract!(season_id: 262, fin_event_id: fin_id)).to be false }
        .not_to have_enqueued_job(ManifestExtractJob)
    end

    it 'writes an extract run row for an automatic attempt and passes its id to the job (phase 10)' do
      expect { described_class.extract!(season_id: 262, fin_event_id: fin_id, origin: :auto, pdf_path: '/m/manifest-x.pdf') }
        .to have_enqueued_job(ManifestExtractJob).with(season_id: 262, fin_event_id: fin_id, engine: nil, run_id: Integer)
      expect(Ops::PipelineRun.last).to have_attributes(kind: 'extract', origin: 'auto', subject_key: 'manifest-x.pdf', status: 'queued')
      expect(activity_log.entry(fin_id, :extract)).to have_attributes(status: :queued, origin: :auto)
    end
  end

  describe '.prepare!' do
    let(:source_path) { '/tmp/results.new/262/m-lt4.json' }

    def prepare!(**options)
      described_class.prepare!(season_id: 262, source_path:, origin: :auto, fin_event_id: fin_id, **options)
    end

    it 'writes the queued prepare run, logs it, enqueues DataFixPrepareJob on the pipeline queue and pings' do
      run = nil
      expect { run = prepare!(up_to: 1, mode: 'rebuild_stale', phases: [5]) }
        .to have_enqueued_job(DataFixPrepareJob).on_queue('pipeline')
        .with(source_path:, season_id: 262, origin: 'auto', up_to: 1, mode: 'rebuild_stale', phases: [5], fin_event_id: fin_id, run_id: Integer)
      expect(run).to have_attributes(kind: 'prepare', origin: 'auto', status: 'queued', subject_key: 'm', message: 'rebuild_stale')
      expect(run.pipeline_source).to have_attributes(season_id: 262, base: 'm')
      expect(run.job_id).to be_present
      expect(activity_log.entry(fin_id, :prepare)).to have_attributes(status: :queued, origin: :auto, run_id: run.id)
      expect(SeasonBoard::Snapshot).to have_received(:invalidate!).with(262)
    end

    it 'passes the FIN id to the job (0.10.99: the job closes the board entry itself), nil for a non-FIN source' do
      expect { prepare! }.to have_enqueued_job(DataFixPrepareJob).with(hash_including(fin_event_id: fin_id))
      expect { described_class.prepare!(season_id: 262, source_path: '/tmp/results.new/262/n-lt4.json', origin: :operator) }
        .to have_enqueued_job(DataFixPrepareJob).with(hash_including(fin_event_id: nil))
    end

    it 'passes stop_if_imported and the priority to the prepare job (the catch-up)' do
      expect { prepare!(up_to: 4, stop_if_imported: true, priority: described_class::CATCH_UP_PRIORITY) }
        .to have_enqueued_job(DataFixPrepareJob).with(hash_including(up_to: 4, stop_if_imported: true)).at_priority(30)
    end

    it 'enqueues the same job arguments as before without them' do
      expect { prepare! }.to have_enqueued_job(DataFixPrepareJob)
        .with(source_path:, season_id: 262, origin: 'auto', up_to: 5, mode: 'prepare', phases: nil, fin_event_id: fin_id, run_id: Integer)
    end

    it 'refuses a second request while the first run is queued' do
      prepare!
      expect { expect(prepare!).to be false }.not_to have_enqueued_job(DataFixPrepareJob)
    end

    it 'refuses while the source lease is held or a commit of it is pending' do
      Ops::PipelineSource.for_path!(source_path).acquire_lease!('operator:1:x')
      expect(prepare!).to be false
      Ops::PipelineSource.for_path!(source_path).release_lease!('operator:1:x')
      FactoryBot.create(:ops_commit_report, source_base: 'm', status: 'queued')
      expect(prepare!).to be false
    end

    it 'is refused without the ops DB' do
      allow(Ops).to receive(:available?).and_return(false)
      expect { expect(prepare!).to be false }.not_to have_enqueued_job(DataFixPrepareJob)
    end

    it 'logs an operator request as manual' do
      described_class.prepare!(season_id: 262, source_path:, origin: :operator, fin_event_id: fin_id)
      expect(activity_log.entry(fin_id, :prepare).origin).to eq(:manual)
      expect(Ops::PipelineRun.last.origin).to eq('operator')
    end

    it 'closes the run as failed and re-raises when the enqueue fails' do
      allow(DataFixPrepareJob).to receive(:perform_later).and_raise(ActiveRecord::ConnectionNotEstablished, 'no queue db')
      expect { prepare! }.to raise_error(ActiveRecord::ConnectionNotEstablished)
      expect(Ops::PipelineRun.last).to have_attributes(status: 'failed', error: 'enqueue failed: no queue db')
      expect(activity_log.entry(fin_id, :prepare)).to have_attributes(status: :failed)
    end
  end

  describe '.calendar_crawl! (0.10.103)' do
    let(:season) { GogglesDb::Season.last_season_by_type(GogglesDb::SeasonType.mas_fin) || GogglesDb::Season.last }
    let(:request) { Sources::CrawlRequest.eventi_calendar(season) }

    it "queues the crawler tab's default 'Eventi' calendar crawl, automatic, after the operator's crawls and before the automatic ones" do
      expect { expect(described_class.calendar_crawl!(season:, origin: :auto)).to be true }
        .to have_enqueued_job(SourceCrawlJob).with(kind: 'calendar', season_id: season.id, sub_menu_type: 'Eventi',
                                                   year_text: Sources::CrawlKinds.year_text_for(season), key: request.key,
                                                   label: request.label, origin: 'auto').on_queue('background').at_priority(described_class::AUTO_CALENDAR_PRIORITY)
      expect(activity_log.entry(request.key, :crawl)).to have_attributes(status: :queued, origin: :auto, url: request.target, label: request.label)
      expect(SeasonBoard::Notifier).to have_received(:ping)
    end

    it 'shares the key of the manual crawl of the crawler tab: never twice' do
      activity_log.queue!(request.key, kind: :crawl, origin: :manual, url: request.target)
      expect { expect(described_class.calendar_crawl!(season:, origin: :auto)).to be false }.not_to have_enqueued_job(SourceCrawlJob)
    end

    it 'queues a manual request at the default priority, as an operator run' do
      expect { described_class.calendar_crawl!(season:, origin: :manual) }
        .to have_enqueued_job(SourceCrawlJob).with(hash_including(origin: 'operator')).at_priority(10)
    end

    it 'refuses a season unknown to the local DB' do
      unknown = FactoryBot.build_stubbed(:season, id: 999_999)
      expect { expect(described_class.calendar_crawl!(season: unknown, origin: :auto)).to be false }.not_to have_enqueued_job(SourceCrawlJob)
    end

    it 'closes the entry as failed and re-raises when the enqueue fails' do
      allow(SourceCrawlJob).to receive(:set).and_raise(ActiveRecord::ConnectionNotEstablished, 'no queue db')
      expect { described_class.calendar_crawl!(season:, origin: :auto) }.to raise_error(ActiveRecord::ConnectionNotEstablished)
      expect(activity_log.entry(request.key, :crawl)).to have_attributes(status: :failed)
    end
  end

  # P11b: the only automatic enqueue point of PdfExtractJob (called by SeasonBoard::PdfExtractPlanner only).
  describe '.provider_crawl! (0.20.33)' do
    let(:ficr_url) { 'https://nuoto.ficr.it/#/NUO/programma/x/2026/22/2000' }

    def provider_request(kind: 'ficr', url: ficr_url) = Sources::CrawlRequest.from(kind:, season_id: 262, url:, fin_event_id: fin_id)

    # (final review of 0.20.34: never in the row's FIN crawl slot, which the FIN checks read as a FIN crawl)
    it "queues the operator's crawl under its own key, linked to the row, leaving the row's FIN crawl slot alone" do
      req = provider_request
      expect { expect(described_class.provider_crawl!(request: req)).to be true }
        .to have_enqueued_job(SourceCrawlJob).with(hash_including(kind: 'ficr', url: ficr_url, fin_event_id: fin_id, season_id: 262, key: req.key,
                                                                  origin: 'operator'))
      expect(activity_log.entry(req.key, :crawl)).to have_attributes(status: :queued, origin: :manual, url: ficr_url)
      expect(activity_log.entry(fin_id, :crawl)).to be_nil
      expect(SeasonBoard::Snapshot).to have_received(:invalidate!).with(262)
    end

    it 'queues an automatic one behind the operator, with origin auto' do
      expect { described_class.provider_crawl!(request: provider_request, origin: :auto) }
        .to have_enqueued_job(SourceCrawlJob).with(hash_including(origin: 'auto')).at_priority(described_class::AUTO_PRIORITY)
    end

    it 'refuses another kind, an invalid URL and a crawl already queued' do
      expect(described_class.provider_crawl!(request: Sources::CrawlRequest.from(kind: 'microplus', season_id: 262, url: 'https://x.microplustiming.com/a.php')))
        .to be false
      expect(described_class.provider_crawl!(request: provider_request(url: 'https://example.com/x'))).to be false
      described_class.provider_crawl!(request: provider_request)
      expect { expect(described_class.provider_crawl!(request: provider_request)).to be false }.not_to have_enqueued_job(SourceCrawlJob)
      activity_log.finish!(fin_id, kind: :crawl, status: :done)
      activity_log.queue!(fin_id, kind: :crawl, origin: :auto) # (a FIN crawl of the same row)
      expect(described_class.provider_crawl!(request: provider_request)).to be false
    end
  end

  describe '.pdf_extract!' do
    let(:pdf_path) { '/data/pdfs/262/2026-11-08-meeting-res.pdf' }

    def pdf_extract! = described_class.pdf_extract!(season_id: 262, fin_event_id: fin_id, pdf_path:)

    it "logs the automatic extraction under the row's FIN id, marks the PDF queued (origin auto) and enqueues the job" do
      expect { expect(pdf_extract!).to be true }
        .to have_enqueued_job(PdfExtractJob).with(pdf_path:, origin: 'auto', fin_event_id: fin_id, season_id: 262)
                                            .on_queue('pipeline').at_priority(described_class::AUTO_PRIORITY)
      expect(activity_log.entry(fin_id, :extract))
        .to have_attributes(status: :queued, origin: :auto, pdf: 'pdfs/262/2026-11-08-meeting-res.pdf', pdf_extraction?: true)
      expect(PdfResults::ScanState.read(pdf_path)).to have_attributes(status: 'queued', engine: 'profile', origin: 'auto', pending?: true)
      expect(SeasonBoard::Notifier).to have_received(:ping)
      expect(SeasonBoard::Snapshot).to have_received(:invalidate!).with(262)
    end

    it 'passes a forced re-extraction with rebuild through to the job' do
      expect { described_class.pdf_extract!(season_id: 262, fin_event_id: fin_id, pdf_path:, force: true, rebuild: true) }
        .to have_enqueued_job(PdfExtractJob).with(pdf_path:, origin: 'auto', fin_event_id: fin_id, season_id: 262, force: true, rebuild: true)
    end

    it 'refuses while an extraction of the row is busy, while the PDF has a scan or extraction pending, and without a FIN id' do
      activity_log.queue!(fin_id, kind: :extract, origin: :manual)
      expect { expect(pdf_extract!).to be false }.not_to have_enqueued_job(PdfExtractJob)
      FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
      PdfResults::ScanState.queue!(pdf_path, {})
      expect { expect(pdf_extract!).to be false }.not_to have_enqueued_job(PdfExtractJob)
      expect { expect(described_class.pdf_extract!(season_id: 262, fin_event_id: nil, pdf_path: '/x-res.pdf')).to be false }
        .not_to have_enqueued_job(PdfExtractJob)
    end

    it 'closes the entry as failed and re-raises when the enqueue fails' do
      allow(PdfExtractJob).to receive(:set).and_raise(ActiveRecord::ConnectionNotEstablished, 'no queue db')
      expect { pdf_extract! }.to raise_error(ActiveRecord::ConnectionNotEstablished)
      expect(activity_log.entry(fin_id, :extract)).to have_attributes(status: :failed, message: 'enqueue failed: no queue db')
    end
  end
end

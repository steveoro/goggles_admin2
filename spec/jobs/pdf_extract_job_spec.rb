# frozen_string_literal: true

require 'rails_helper'

# The profile-engine extraction as a job. PdfResults::Extraction is stubbed (it has its own spec); the data root is a
# temporary folder, never the real crawler/data.
RSpec.describe PdfExtractJob do
  let(:data_root) { Pathname.new(Dir.mktmpdir('pdf-extract-job-')).realpath }
  let(:pdf_path) { data_root.join('pdfs', '242', 'sample.pdf') }
  let(:lt4_path) { data_root.join('results.new', '242', 'sample-lt4.json') }
  let(:report) { { 'pages' => 3, 'events' => 4, 'results' => 50, 'relays' => 2, 'errors' => 1, 'warnings' => 2, 'profile' => 'fin' } }

  def result(status, **options)
    PdfResults::Extraction::Result.new(status:, message: "#{status} message", lt4_path: lt4_path.to_s, profile_id: nil, report: nil, **options)
  end

  def perform(**options) = described_class.perform_now(pdf_path: pdf_path.to_s, **options)

  def state = PdfResults::ScanState.read(pdf_path)

  before(:each) do
    FileUtils.mkdir_p(pdf_path.dirname)
    File.write(pdf_path, '%PDF')
    described_class.data_dir = data_root
    allow(ActionCable.server).to receive(:broadcast)
  end

  after(:each) do
    described_class.data_dir = nil
    FileUtils.rm_rf(data_root)
  end

  it 'runs on the pipeline worker with priority 10, without retry handlers, inheriting ApplicationJob' do
    job = described_class.new(pdf_path: 'x')
    expect(job).to be_a(ApplicationJob)
    expect(job.queue_name).to eq('pipeline')
    expect(job.priority).to eq(10)
    expect(described_class.rescue_handlers).to be_empty
  end

  it 'stores an ok outcome with the report, records the finished event and pings the page' do
    PdfResults::ScanState.queue!(pdf_path, {}, engine: 'profile')
    allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:))
    perform
    expect(PdfResults::Extraction).to have_received(:call).with(pdf_path: pdf_path.to_s, data_root:, force: false)
    expect(state).to have_attributes(status: 'done', engine: 'profile', extraction?: true, outcome: 'ok', profile: 'fin', lt4_path: lt4_path.to_s,
                                     report:, full_parse?: false, lt4_written?: true)
    expect(state.label).to eq(I18n.t('sources.pdfs.extract.states.ok', profile: 'fin'))
    expect(ActionCable.server).to have_received(:broadcast).with(AppNotificationsChannel::STREAM, { dom_id: described_class::NOTIFY_DOM_ID, html: '' })
    event = Ops::Event.where(kind: 'sources.pdf_extract_finished', subject_key: 'sample.pdf').last
    expect(event).to have_attributes(level: 'success', season_id: 242, link_path: '/sources/pdfs/show?path=pdfs%2F242%2Fsample.pdf')
    expect(event.data).to include('outcome' => 'ok', 'profile' => 'fin', 'results' => 50, 'errors' => 1)
  end

  it 'passes force to the extraction' do
    allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:))
    perform(force: true)
    expect(PdfResults::Extraction).to have_received(:call).with(hash_including(force: true))
    expect(state.options).to eq('force' => true)
  end

  describe 'the layout profile chosen by the operator (0.20.57)' do
    before(:each) { allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'niagara', report:)) }

    it 'is passed to the extraction and stays on the state' do
      PdfResults::ScanState.queue!(pdf_path, {}, engine: 'profile', forced_profile: 'niagara')
      perform(profile: 'niagara')
      expect(PdfResults::Extraction).to have_received(:call).with(pdf_path: pdf_path.to_s, data_root:, force: false, profile: 'niagara')
      expect(state.forced_profile).to eq('niagara')
    end

    it 'is the one of the state when the run names none (Extract again and rebuild, an automatic run)' do
      PdfResults::ScanState.queue!(pdf_path, {}, engine: 'profile', forced_profile: 'niagara')
      perform(force: true)
      expect(PdfResults::Extraction).to have_received(:call).with(hash_including(force: true, profile: 'niagara'))
    end
  end

  it 'stores no_profile as a done state (a warning event, no LT4)' do
    allow(PdfResults::Extraction).to receive(:call).and_return(result(:no_profile, lt4_path: nil))
    perform
    expect(state).to have_attributes(status: 'done', outcome: 'no_profile', no_profile?: true, lt4_written?: false,
                                     short_label: I18n.t('sources.pdfs.extract.badges.no_profile'))
    expect(Ops::Event.where(kind: 'sources.pdf_extract_finished', subject_key: 'sample.pdf').last).to have_attributes(level: 'warning')
  end

  it 'stores exists as a done state with the LT4 path' do
    allow(PdfResults::Extraction).to receive(:call).and_return(result(:exists))
    perform
    expect(state).to have_attributes(status: 'done', outcome: 'exists', lt4_written?: true)
    expect(Ops::Event.where(kind: 'sources.pdf_extract_finished', subject_key: 'sample.pdf').last).to have_attributes(level: 'warning')
  end

  it 'stores a failed result as a failed state and records the failed event' do
    allow(PdfResults::Extraction).to receive(:call).and_return(result(:failed, lt4_path: nil))
    perform
    expect(state).to have_attributes(status: 'failed', outcome: 'failed', error: 'failed message')
    expect(Ops::Event.where(kind: 'sources.pdf_extract_failed', subject_key: 'sample.pdf').last).to have_attributes(level: 'error')
  end

  it 'never raises: an exception is stored as a failure' do
    allow(PdfResults::Extraction).to receive(:call).and_raise(RuntimeError, 'boom')
    expect { perform }.not_to raise_error
    expect(state).to have_attributes(status: 'failed', engine: 'profile', error: 'RuntimeError: boom')
    expect(Ops::Event.where(kind: 'sources.pdf_extract_failed', subject_key: 'sample.pdf')).to exist
  end

  it "records an operator run's origin and leaves the board alone" do
    allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:))
    allow(PipelinePlannerJob).to receive(:enqueue_after)
    perform
    expect(Ops::Event.where(kind: 'sources.pdf_extract_finished').last.data).to include('origin' => 'operator')
    expect(state.origin).to eq('operator')
    expect(state.payload).not_to have_key('origin')
    expect(state.file).to eq('size' => 4, 'mtime' => File.mtime(pdf_path).to_i)
    expect(PipelinePlannerJob).not_to have_received(:enqueue_after)
    expect(SeasonBoard::ActivityLog.new.entry('150091', :extract)).to be_nil
  end

  # P11b: the automatic run queued by SeasonBoard::Scheduler.pdf_extract!.
  describe 'followed by its prepare (prepare_up_to: the catch-up of a year pair, 0.20.53)' do
    before(:each) { allow(SeasonBoard::Scheduler).to receive(:prepare!).and_return(true) }

    it 'queues the prepare of the LT4 it wrote when prepare_up_to is given' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:))
      perform(prepare_up_to: 4)
      expect(SeasonBoard::Scheduler).to have_received(:prepare!)
        .with(season_id: 242, source_path: lt4_path.to_s, origin: :operator, up_to: 4, stop_if_imported: true, priority: 30)
    end

    it 'queues no prepare when the extraction fails' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:failed, lt4_path: nil))
      perform(prepare_up_to: 4)
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:no_profile, lt4_path: nil))
      perform(prepare_up_to: 4)
      expect(SeasonBoard::Scheduler).not_to have_received(:prepare!)
    end

    it 'queues no prepare without prepare_up_to' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:))
      perform
      expect(SeasonBoard::Scheduler).not_to have_received(:prepare!)
    end

    it 'keeps the extraction done when the prepare cannot be queued' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:))
      allow(SeasonBoard::Scheduler).to receive(:prepare!).and_raise(RuntimeError, 'ops DB gone')
      expect { perform(prepare_up_to: 4) }.not_to raise_error
      expect(PdfResults::ScanState.read(pdf_path.to_s)).to have_attributes(status: 'done')
    end
  end

  describe 'a re-extraction with rebuild' do
    let(:backup) { lt4_path.sub_ext('').to_s.sub('-lt4', '-lt4.orig.json') }

    before(:each) { allow(DataFix::PdfRebuild).to receive(:call) }

    it 'rebuilds the Data-Fix steps the new extraction changed, against the backup of the previous one' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:, backup_path: backup))
      perform(force: true, rebuild: true)
      expect(DataFix::PdfRebuild).to have_received(:call)
        .with(lt4_path: lt4_path.to_s, old_lt4_path: backup, origin: 'operator', season_id: 242, fin_event_id: nil)
    end

    it 'touches nothing when the extraction does not succeed' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:failed, lt4_path: nil))
      perform(force: true, rebuild: true)
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:no_profile, lt4_path: nil))
      perform(force: true, rebuild: true)
      expect(DataFix::PdfRebuild).not_to have_received(:call)
    end

    it 'touches nothing without rebuild' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:, backup_path: backup))
      perform(force: true)
      expect(DataFix::PdfRebuild).not_to have_received(:call)
    end

    it 'retries the rebuild later when another owner holds the build lease' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:, backup_path: backup))
      allow(DataFix::PdfRebuild).to receive(:call).and_return(DataFix::PdfRebuild::Result.new(changed: [2], discarded: [], kept: [1], refused: :leased))
      expect { perform(force: true, rebuild: true) }
        .to have_enqueued_job(DataFixPdfRebuildJob).with(lt4_path: lt4_path.to_s, old_lt4_path: backup, origin: 'operator', season_id: 242,
                                                         fin_event_id: nil, attempt: 1)
    end

    it 'keeps the extraction done and records the failure when the rebuild fails' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:, backup_path: backup))
      allow(DataFix::PdfRebuild).to receive(:call).and_raise(RuntimeError, 'boom')
      perform(force: true, rebuild: true)
      expect(state).to have_attributes(status: 'done')
      expect(Ops::Event.where(kind: 'datafix.pdf_rebuild_failed').last&.data).to include('error' => 'RuntimeError: boom')
    end
  end

  describe 'an automatic run (origin auto)' do
    let(:activity_log) { SeasonBoard::ActivityLog.new }

    def perform_auto = perform(origin: 'auto', fin_event_id: '150091', season_id: 242)

    before(:each) do
      FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
      DataFix::Automation.store!(:auto_pdf_extract, true)
      activity_log.queue!('150091', kind: :extract, origin: :auto)
      PdfResults::ScanState.queue!(pdf_path, {}, engine: 'profile', origin: 'auto')
      allow(SeasonBoard::Snapshot).to receive(:invalidate!)
      allow(SeasonBoard::Notifier).to receive(:ping)
      allow(PipelinePlannerJob).to receive(:enqueue_after)
    end

    after(:each) { FileUtils.rm_f(SeasonBoard::ActivityLog.default_path) }

    it 'closes the activity entry as done, keeps the origin on the state and the event, and lets the chain go on' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:))
      perform_auto
      expect(activity_log.reload!.entry('150091', :extract))
        .to have_attributes(status: :done, origin: :auto, message: 'sample.pdf: ok message', pdf: 'pdfs/242/sample.pdf', pdf_extraction?: true)
      expect(state).to have_attributes(status: 'done', origin: 'auto', auto?: true, outcome: 'ok')
      expect(Ops::Event.where(kind: 'sources.pdf_extract_finished').last.data).to include('origin' => 'auto')
      expect(SeasonBoard::Snapshot).to have_received(:invalidate!).with(242)
      expect(SeasonBoard::Notifier).to have_received(:ping)
      expect(PipelinePlannerJob).to have_received(:enqueue_after).with('PdfExtractJob')
    end

    it 'closes the entry as failed for a no_profile or failed outcome, and for an exception' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:no_profile, lt4_path: nil))
      perform_auto
      expect(activity_log.reload!.entry('150091', :extract)).to have_attributes(status: :failed)
      activity_log.queue!('150091', kind: :extract, origin: :auto)
      allow(PdfResults::Extraction).to receive(:call).and_raise(RuntimeError, 'boom')
      perform_auto
      expect(activity_log.reload!.entry('150091', :extract)).to have_attributes(status: :failed, message: 'error: RuntimeError: boom')
      expect(PipelinePlannerJob).to have_received(:enqueue_after).twice
    end

    it 'refuses to run with the switch off: no extraction, a refused state (no outcome), the entry failed' do
      DataFix::Automation.store!(:auto_pdf_extract, false)
      allow(PdfResults::Extraction).to receive(:call)
      perform_auto
      expect(PdfResults::Extraction).not_to have_received(:call)
      expect(state).to have_attributes(status: 'failed', refused: 'automation_paused', origin: 'auto')
      expect(activity_log.reload!.entry('150091', :extract)).to have_attributes(status: :failed, message: I18n.t('pipeline_automation.reasons.automation_paused'))
      expect(Ops::Event.where(kind: 'sources.pdf_extract_failed').last.data).to include('outcome' => 'refused', 'origin' => 'auto')
    end

    it 'marks its activity entry as a result-PDF extraction even when the queued entry is gone' do
      FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:failed, lt4_path: nil))
      perform_auto
      expect(activity_log.reload!.entry('150091', :extract)).to have_attributes(status: :failed, pdf: 'pdfs/242/sample.pdf')
    end

    it 'closes its state and entry as refused when a DB restore skips it' do
      job = described_class.new(pdf_path: pdf_path.to_s, origin: 'auto', fin_event_id: '150091', season_id: 242)
      job.send(:skipped_by_db_restore)
      expect(state).to have_attributes(status: 'failed', refused: 'db_restore')
      expect(activity_log.reload!.entry('150091', :extract)).to have_attributes(status: :failed)
    end

    it 'treats an unknown origin as an operator run' do
      allow(PdfResults::Extraction).to receive(:call).and_return(result(:ok, profile_id: 'fin', report:))
      perform(origin: 'robot', fin_event_id: '150091')
      expect(Ops::Event.where(kind: 'sources.pdf_extract_finished').last.data).to include('origin' => 'operator')
      expect(activity_log.reload!.entry('150091', :extract)).to have_attributes(status: :queued)
    end
  end

  it 'drops the data of a previous legacy scan' do
    legacy = PdfResults::ScanRunner::Result.new(checked_formats: {}, page_count: 2, last_index: 2, result_format_type: '3-finlazio',
                                                last_valid_scan: {}, json_path: '/x.json', log_path: nil, txt_path: nil, season_id: 242)
    PdfResults::ScanState.finish!(pdf_path, legacy)
    allow(PdfResults::Extraction).to receive(:call).and_return(result(:no_profile, lt4_path: nil))
    PdfResults::ScanState.queue!(pdf_path, {}, engine: 'profile')
    perform
    expect(state).to have_attributes(result_format_type: nil, json_path: nil, full_parse?: false)
  end
end

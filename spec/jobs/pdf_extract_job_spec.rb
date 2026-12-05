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

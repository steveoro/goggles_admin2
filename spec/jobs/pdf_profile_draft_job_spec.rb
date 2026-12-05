# frozen_string_literal: true

require 'rails_helper'

# The profile draft as a job. PdfResults::ProfileDraftRun is stubbed (it has its own spec); the data root is a
# temporary folder, never the real crawler/data; nothing is written into profiles/.
RSpec.describe PdfProfileDraftJob do
  let(:data_root) { Pathname.new(Dir.mktmpdir('pdf-profile-draft-job-')).realpath }
  let(:pdf_path) { data_root.join('pdfs', '262', 'De_Akker-res.pdf') }
  let(:outcome) do
    {
      'id' => 'de_akker', 'engine' => 'devin', 'pages' => 3, 'winner' => 'llm', 'yaml' => "id: de_akker\n",
      'draft' => { 'profile' => {}, 'notes' => [], 'trial' => { 'score' => 84.3 } },
      'llm' => { 'status' => 'ok', 'message' => nil, 'trial' => { 'score' => 95.5 } }
    }
  end

  def perform(**options) = described_class.perform_now(pdf_path: pdf_path.to_s, **options)

  def state = PdfResults::ProfileDraftState.read(pdf_path)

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

  it 'runs on the background worker with an LLM engine, on the pipeline worker without, priority 10, no retry handler' do
    expect(described_class.new(pdf_path: 'x', engine: 'devin').queue_name).to eq('background')
    expect(described_class.new(pdf_path: 'x', engine: 'ollama').queue_name).to eq('background')
    expect(described_class.new(pdf_path: 'x', engine: 'none').queue_name).to eq('pipeline')
    expect(described_class.new.queue_name).to eq('pipeline')
    expect(described_class.new(pdf_path: 'x')).to be_a(ApplicationJob).and(have_attributes(priority: 10))
    expect(described_class.rescue_handlers).to be_empty
  end

  it 'reloads the registry, stores the outcome, records the finished event and pings the page' do
    allow(PdfResults::ProfileRegistry).to receive(:reload!)
    allow(PdfResults::ProfileDraftRun).to receive(:call).and_return(outcome)
    PdfResults::ProfileDraftState.queue!(pdf_path, engine: 'devin', id: 'de_akker')
    perform(engine: 'devin', id: 'de_akker')
    expect(PdfResults::ProfileRegistry).to have_received(:reload!)
    expect(PdfResults::ProfileDraftRun).to have_received(:call).with(pdf_path: pdf_path.to_s, id: 'de_akker', engine: 'devin')
    expect(state).to have_attributes(done?: true, winner: 'llm', yaml: "id: de_akker\n", engine: 'devin')
    expect(ActionCable.server).to have_received(:broadcast).with(AppNotificationsChannel::STREAM, { dom_id: described_class::NOTIFY_DOM_ID, html: '' })
    event = Ops::Event.where(kind: 'sources.pdf_profile_draft_finished', subject_key: 'De_Akker-res.pdf').last
    expect(event).to have_attributes(level: 'success', season_id: 262, link_path: '/sources/pdfs/profile?path=pdfs%2F262%2FDe_Akker-res.pdf')
    expect(event.data).to include('winner' => 'llm', 'draft_score' => 84.3, 'llm_score' => 95.5, 'llm_status' => 'ok')
  end

  it 'proposes the id from the file name when none is given, and warns when the LLM gave nothing usable' do
    allow(PdfResults::ProfileDraftRun).to receive(:call).and_return(outcome.merge('winner' => 'draft',
                                                                                  'llm' => {
                                                                                    'status' => 'invalid', 'message' => 'refused twice'
                                                                                  }))
    perform(engine: 'devin')
    expect(PdfResults::ProfileDraftRun).to have_received(:call).with(hash_including(id: 'de_akker'))
    event = Ops::Event.where(kind: 'sources.pdf_profile_draft_finished').last
    expect(event).to have_attributes(level: 'warning')
    expect(event.data).to include('llm_status' => 'invalid', 'llm_message' => 'refused twice')
  end

  it 'never raises: a failure is stored and recorded, and the page is pinged' do
    allow(PdfResults::ProfileDraftRun).to receive(:call).and_raise(RuntimeError, 'pdftotext missing')
    expect { perform }.not_to raise_error
    expect(state).to have_attributes(failed?: true, error: 'RuntimeError: pdftotext missing')
    expect(Ops::Event.where(kind: 'sources.pdf_profile_draft_failed').last.data).to include('error' => 'pdftotext missing')
    expect(ActionCable.server).to have_received(:broadcast)
  end
end

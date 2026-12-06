# frozen_string_literal: true

require 'rails_helper'

# One profile draft end to end (the job's work), on TSV fixture pages (no pdftotext) and an LLM client double; the
# draft state in the ops DB.
RSpec.describe PdfResults::ProfileDraftRun do
  include PdfTsvFixtures

  let(:words) { tsv_pages('deakker_p1') }
  let(:client) do
    instance_double(PdfManifests::OllamaClient, available?: true, model_available?: true, engine_name: 'Ollama', model: 'gemma-test',
                                                unavailable_hint: 'start it', model_missing_hint: 'pull it')
  end

  it 'proposes an id from the PDF file name' do
    expect(described_class.suggested_id('/x/pdfs/262/2026-11-15-23°_Trofeo_De_Akker-res.pdf')).to eq('trofeo_de_akker')
    expect(described_class.suggested_id('/x/2026-11-08-Città_di_Firenze.pdf')).to eq('citta_di_firenze')
    expect(described_class.suggested_id('/x/123.pdf')).to eq('pdf_profile')
    expect(described_class.suggested_id("/x/#{'a' * 50}.pdf").size).to be <= 31
  end

  it 'keeps the deterministic draft with engine none (no LLM client built)' do
    allow(PdfManifests::ClientFactory).to receive(:build)
    outcome = described_class.call(pdf_path: '/x/a.pdf', id: 'go_swim', engine: 'none', words:)
    expect(PdfManifests::ClientFactory).not_to have_received(:build)
    expect(outcome).to include('id' => 'go_swim', 'engine' => 'none', 'pages' => 1, 'winner' => 'draft', 'llm' => nil)
    expect(outcome['draft']).to include('profile' => a_hash_including('id' => 'go_swim'), 'notes' => an_instance_of(Array))
    expect(outcome.dig('draft', 'trial')).to include('valid' => true)
    expect(YAML.safe_load(outcome['yaml'])).to eq(outcome.dig('draft', 'profile'))
    expect(JSON.parse(outcome.to_json)).to eq(outcome)
  end

  it 'keeps the LLM proposal when its trial scores higher, and says so' do
    better = PdfResults::ProfileDraft.call(words, id: 'go_swim').profile.deep_dup
    better['ignore'] = Array(better['ignore']) + ['^\. \d+ ', '^SOCIETA$', '^PUNTI$']
    allow(client).to receive(:generate).and_return(better)
    outcome = described_class.call(pdf_path: '/x/a.pdf', id: 'go_swim', engine: 'ollama', client:, words:)
    expect(outcome.dig('llm', 'status')).to eq('ok')
    expect(outcome.dig('llm', 'trial', 'score')).to be > outcome.dig('draft', 'trial', 'score')
    expect(outcome).to include('winner' => 'llm')
    expect(YAML.safe_load(outcome['yaml'])['ignore']).to include('^SOCIETA$')
  end

  it 'keeps the draft when the LLM gives nothing usable' do
    allow(client).to receive(:generate).and_raise(PdfManifests::OllamaClient::Error, 'Ollama API request failed: timeout')
    outcome = described_class.call(pdf_path: '/x/a.pdf', id: 'go_swim', engine: 'ollama', client:, words:)
    expect(outcome).to include('winner' => 'draft')
    expect(outcome['llm']).to include('status' => 'failed', 'profile' => nil, 'trial' => nil, 'engine' => 'Ollama', 'model' => 'gemma-test')
  end

  describe PdfResults::ProfileDraftState do
    let(:pdf_path) { '/data/pdfs/262/a.pdf' }

    it 'goes queued -> running -> done in its own ops snapshot, apart from the scan state' do
      described_class.queue!(pdf_path, engine: 'devin', id: 'go_swim')
      expect(described_class.read(pdf_path)).to have_attributes(status: 'queued', pending?: true, engine: 'devin', id: 'go_swim')
      expect(Ops::Snapshot.read(described_class.key(pdf_path)).source).to eq('PdfProfileDraftJob')
      expect(described_class.key(pdf_path)).not_to eq(PdfResults::ScanState.key(pdf_path))
      described_class.start!(pdf_path, engine: 'devin', id: 'go_swim')
      expect(described_class.read(pdf_path)).to have_attributes(running?: true, queued_at: be_present)
      outcome = { 'winner' => 'draft', 'yaml' => "id: go_swim\n", 'draft' => { 'trial' => { 'score' => 90.0 } } }
      described_class.finish!(pdf_path, outcome)
      state = described_class.read(pdf_path)
      expect(state).to have_attributes(done?: true, pending?: false, winner: 'draft', yaml: "id: go_swim\n", trial: { 'score' => 90.0 }, llm: nil)
      expect(state.payload['pdf_path']).to eq(pdf_path)
    end

    it 'stores a failure, and no longer counts a stale pending draft' do
      described_class.queue!(pdf_path, engine: 'none', id: 'x')
      described_class.fail!(pdf_path, 'boom')
      expect(described_class.read(pdf_path)).to have_attributes(failed?: true, error: 'boom', pending?: false)
      stale = described_class.new({ 'status' => 'running', 'started_at' => 2.hours.ago.iso8601 })
      expect(stale.pending?).to be(false)
    end
  end
end

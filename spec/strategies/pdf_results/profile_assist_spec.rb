# frozen_string_literal: true

require 'rails_helper'

# The LLM proposal of a profile: the client is a double (no real LLM call), the pages are TSV fixtures.
RSpec.describe PdfResults::ProfileAssist do
  include PdfTsvFixtures

  let(:pages) { tsv_pages('calvino_p1', 'calvino_p7') }
  let(:known) { PdfResults::ProfileRegistry.all.reject { |profile| profile.id == 'fin' } }
  let(:draft) { PdfResults::ProfileDraft.call(pages, id: 'fin_like', known_profiles: known) }
  let(:answer) { PdfResults::ProfileRegistry.find('fin').to_h.merge('id' => 'whatever', 'name' => 'FIN-like results') }
  let(:client) do
    instance_double(PdfManifests::DevinClient, available?: true, model_available?: true, engine_name: 'Devin CLI', model: 'swe-test',
                                               unavailable_hint: 'log in', model_missing_hint: 'list the models')
  end

  def assist(**options) = described_class.call(pages, draft: draft.profile, id: 'fin_like', client:, notes: draft.notes, examples: known, **options)

  it 'returns the valid answer with the id forced, after one call' do
    allow(client).to receive(:generate).and_return(answer)
    result = assist
    expect(result).to have_attributes(status: :ok, ok?: true, attempts: 1, engine: 'Devin CLI', model: 'swe-test', message: nil)
    expect(result.profile).to include('id' => 'fin_like', 'name' => 'FIN-like results')
    expect(result.prompt_chars).to be_between(1000, described_class::Prompt::MAX_CHARS)
    expect(client).to have_received(:generate).once.with(prompt: a_string_including('SCHEMA', 'DRAFT', 'SAMPLE PAGE', '"fin_like"'))
  end

  it 'unwraps a {"profile": ...} answer and fills a missing version and name' do
    allow(client).to receive(:generate).and_return('profile' => answer.except('version', 'name'))
    expect(assist.profile).to include('version' => 1, 'name' => draft.profile['name'])
  end

  it 'retries once with the validator error (and where the key belongs), then keeps the corrected answer' do
    misplaced = answer.merge('lap_labels' => answer.dig('header', 'lap_labels'))
    allow(client).to receive(:generate).and_return(misplaced, answer)
    result = assist
    expect(result).to have_attributes(status: :corrected, attempts: 2)
    expect(result.message).to include("'lap_labels' is not a profile key")
    expect(client).to have_received(:generate).with(prompt: a_string_including('refused by the profile validator', 'the schema has it at header.lap_labels'))
  end

  it 'gives up after a second invalid answer' do
    allow(client).to receive(:generate).and_return(answer.merge('colour' => 'red'), %w[not a mapping])
    result = assist
    expect(result).to have_attributes(status: :invalid, ok?: false, profile: nil, attempts: 2)
    expect(result.message).to include('answer refused twice', 'not a JSON object')
  end

  it 'reports a client error without retrying' do
    allow(client).to receive(:generate).and_raise(PdfManifests::DevinClient::Error, 'devin CLI timed out after 900s')
    result = assist
    expect(result).to have_attributes(status: :failed, profile: nil, attempts: 1)
    expect(result.message).to include('timed out')
    expect(client).to have_received(:generate).once
  end

  it 'stops at the preflight when the engine or the model is not available' do
    allow(client).to receive_messages(available?: false, generate: answer)
    expect(assist).to have_attributes(status: :engine_unavailable, attempts: 0, message: 'Devin CLI: engine unavailable (log in)')
    expect(client).not_to have_received(:generate)
  end

  describe PdfResults::ProfileAssist::Prompt do
    let(:lines_by_page) { pages.map { |words| PdfResults::Geometry::LineBuilder.call(words) } }
    let(:trial) { PdfResults::ProfileTrial.call(pages, draft.profile) }

    it 'renders the sample lines as cells with their x position, the page with most rank lines first' do
      text = described_class.new(lines_by_page:, draft: draft.profile, id: 'fin_like', trial:, examples: known).call
      expect(text).to match(/^SAMPLE PAGE \d+ \(\d+ lines\)$/)
      expect(text).to match(/^L\d\d \| x=\d+ "/)
      expect(text).to include("DRAFT TRIAL (the reader run with the draft)\npages detected: 2/2; records: 29")
    end

    it 'stays within MAX_CHARS by trimming the sample lines first, never the schema' do
      many = lines_by_page * 30
      text = described_class.new(lines_by_page: many, draft: draft.profile, id: 'fin_like', trial:, examples: known * 3).call
      expect(text.size).to be <= described_class::MAX_CHARS
      expect(text).to include(PdfResults::ProfileAssist::SchemaGuide.text)
    end
  end

  describe PdfResults::ProfileAssist::SchemaGuide do
    it 'describes every key path and every field of the profile schema' do
      expect(described_class.missing_paths).to eq([])
      expect(described_class.text).to include('- header.lap_labels (regexp):', 'nation_or_category:')
    end

    it 'catches a schema key added without a description' do
      stub_const('PdfResults::Profile::Schema::TREE', PdfResults::Profile::Schema::TREE.merge('colour' => :string))
      expect(described_class.missing_paths).to eq(['colour'])
    end
  end
end

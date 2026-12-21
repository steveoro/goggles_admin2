# frozen_string_literal: true

require 'rails_helper'

# The deterministic draft of a layout profile (no LLM), on the pdftotext TSV fixtures of four PDF families, each with
# its shipped profile hidden (known_profiles: the other ones): the draft must be a valid profile and read the same
# records as the hand-written profile of the family.
RSpec.describe PdfResults::ProfileDraft do
  include PdfTsvFixtures

  def draft_of(names, family)
    known = PdfResults::ProfileRegistry.all.reject { |profile| profile.id == family }
    described_class.call(tsv_pages(*names), id: 'drafted', known_profiles: known)
  end

  def trial(names, hash) = PdfResults::ProfileTrial.call(tsv_pages(*names), hash)

  shared_examples 'a draft as good as the hand-written profile' do |names, family|
    it "is a valid profile reading the records of the #{family} profile (#{names.join(', ')})" do
      draft = draft_of(names, family)
      expect { PdfResults::Profile.from_hash(draft.profile) }.not_to raise_error
      drafted = trial(names, draft.profile)
      hand = trial(names, PdfResults::ProfileRegistry.find(family).to_h)
      expect(drafted).to have_attributes(valid?: true, records: hand.records, detected_pages: names.size)
      expect(drafted.report['results']).to eq(hand.report['results'])
      expect(drafted.score).to be >= hand.score - 0.5
    end
  end

  it_behaves_like 'a draft as good as the hand-written profile', %w[calvino_p1 calvino_p7], 'fin'
  it_behaves_like 'a draft as good as the hand-written profile', %w[campania_p1 campania_p2 campania_p8], 'fin'
  it_behaves_like 'a draft as good as the hand-written profile', %w[verolanuova_p2 verolanuova_p3 verolanuova_p24], 'ficr'
  it_behaves_like 'a draft as good as the hand-written profile', %w[firenze_p1 firenze_p2 firenze_p52], 'dbmeeting'
  it_behaves_like 'a draft as good as the hand-written profile', %w[belluno_p1 belluno_p2], 'niagara'

  # (0.20.45 final review) a status in the heat-position cell is read only when status_in names heat_rank: a draft with
  # that column names it (every profile read it before 0.20.45)
  it 'names the heat-position column in status_in when the header has one' do
    scan = PdfResults::ProfileDraft::ColumnScan::Scan.new(labels: { 'POS' => [:rank, nil], 'POS#2' => [:heat_rank, nil], 'TEMPO' => [:timing, :right] },
                                                          anchor: [:rank], laps: nil, notes: [])
    expect(described_class.new([], id: 'x').send(:record_rule, scan)['status_in']).to eq(%w[timing rank heat_rank])
  end

  describe 'FIN (Calvino)' do
    subject(:profile) { draft_of(%w[calvino_p1 calvino_p7], 'fin').profile }

    it 'proposes the id, a default name, version 1 and the detection of the family' do
      expect(profile).to include('id' => 'drafted', 'name' => 'Draft profile drafted', 'version' => 1)
      expect(profile['detect']).to eq(
        'footer_text' => ['^Elaborazione dati a cura della FEDERAZIONE ITALIANA NUOTO Page \d+$'], 'page_text' => ['^Risultati$'],
        'header_labels' => ['POS', 'COGNOME E NOME', 'ANNO', 'ARRIVO']
      )
    end

    it 'writes the labels as printed, the repeated POS as the heat rank, the relay table and the record rules' do
      labels = profile.dig('header', 'labels')
      expect(labels).to include('POS' => { 'field' => 'rank' }, 'COGNOME E NOME' => { 'field' => 'name', 'align' => 'left' },
                                "SOCIETA'" => { 'field' => 'team', 'align' => 'left' }, 'ARRIVO' => { 'field' => 'timing', 'align' => 'right' })
      expect(profile.dig('header', 'lap_labels')).to eq('^(?<len>\d{2,4}) ?m$')
      expect(profile['record']).to include('anchor' => %w[rank lane], 'status_in' => %w[timing rank])
      expect(profile.dig('record', 'continuation')).to include('laps' => 'delta_row', 'text' => 'append', 'note' => 'dsq_reason')
      expect(profile['sections']).to include('event' => { 'match' => 'event_title' }, 'unranked' => { 'match' => '^NON CLASSIFICATI$' })
    end

    it 'never reuses a footer that a known profile detects' do
      draft = described_class.call(tsv_pages('calvino_p1', 'calvino_p7'), id: 'drafted')
      expect(Array(draft.profile.dig('detect', 'footer_text'))).to all(satisfy { |source| !source.start_with?('^Elaborazione dati a cura della FEDERAZIONE') })
    end
  end

  it 'reads the FICR two-line labels, the category headings with their continuation prefix and the FINA points' do
    profile = draft_of(%w[verolanuova_p2 verolanuova_p3 verolanuova_p24], 'ficr').profile
    expect(profile.dig('header', 'labels')).to include('Pos.' => { 'field' => 'rank' }, 'Pt Cat' => { 'field' => 'ignore' },
                                                       'FINA' => { 'field' => 'score' })
    expect(profile.dig('sections', 'category', 'match')).to start_with('^(?:» segue )?(?<cat>')
    expect(profile.dig('detect', 'page_text')).to eq(['^Riepilogo$'])
  end

  it 'reads the DBMEETING packed laps, the category heading as page text and the team ranking table' do
    draft = draft_of(%w[firenze_p1 firenze_p2 firenze_p52], 'dbmeeting')
    profile = draft.profile
    expect(profile.dig('record', 'continuation', 'laps', 'token')).to include('(?<len>', '(?<timing>')
    expect(profile.dig('detect', 'page_text')).to eq([profile.dig('sections', 'category', 'match')])
    expect(profile.dig('detect', 'footer_text')).to eq(['^Software -- "DBMEETING" --'])
    expect(profile.dig('sections', 'ranking')).to include('match' => "^CLASSIFICA SOCIETA'")
    expect(profile.dig('sections', 'ranking', 'table').values.pluck('field')).to include('rank', 'team', 'score')
    expect(draft.notes).to include('the category heading doubles as the page text of the detection')
  end

  it 'reads the Niagara relay swimmer rows' do
    profile = draft_of(%w[belluno_p1 belluno_p9], 'niagara').profile
    expect(profile.dig('detect', 'footer_text')).to eq(['^Foglio n\. \d+$'])
    expect(profile.dig('relay', 'swimmer_rows', 'fields')).to include('name')
  end

  it 'reads the Go&Swim event titles printed after a lone "." (Titles drops the mark): no title note', :aggregate_failures do
    draft = draft_of(%w[deakker_p1], 'goandswim')
    expect(draft.profile.dig('sections', 'event', 'match')).to eq('event_title')
    expect(draft.notes.join).not_to include('no event title recognised')
    expect { PdfResults::Profile.from_hash(draft.profile) }.not_to raise_error
  end

  it 'notes the event titles printed after a mark the engine does not read ("#")' do
    pages = tsv_pages('deakker_p1').map { |page| page.map { |word| word.text == '.' ? word.with(text: '#') : word } }
    draft = described_class.call(pages, id: 'drafted', known_profiles: [])
    expect(draft.notes.join).to include("titles printed after a mark ('# 50")
  end

  it 'gives a valid minimal profile for pages without any results table' do
    pages = [[PdfResults::Geometry::Word.new(page: 1, left: 10, top: 10, width: 30, height: 8, text: 'Nothing')]]
    draft = described_class.call(pages, id: 'empty_doc', known_profiles: [])
    expect { PdfResults::Profile.from_hash(draft.profile) }.not_to raise_error
    expect(draft.profile.dig('header', 'labels')).to eq(described_class::PLACEHOLDER_LABELS)
    expect(draft.notes.join).to include('placeholders')
  end
end

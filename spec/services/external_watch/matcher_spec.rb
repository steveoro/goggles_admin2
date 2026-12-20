# frozen_string_literal: true

require 'rails_helper'

# Board rows of season 262 (October-December 2026) and the FICR / Go&Swim lists of December 2026 (W1/G1 spikes).
RSpec.describe ExternalWatch::Matcher do
  subject(:matcher) { described_class.new(rows) }

  let(:row) { Struct.new(:fin_event_id, :first_date, :last_date, :name, :place) }
  let(:rows) do
    [
      ['150092', '2026-10-25', '2026-10-25', '25° Trofeo Città di Verolanuova', 'Verolanuova (BS)'],
      ['150094', '2026-11-08', '2026-11-08', '21° meeting della Solidarietà', "L'Aquila"],
      ['150093', '2026-11-08', '2026-11-08', 'Memorial Lalla Cecchi', 'Trieste'],
      ['150095', '2026-11-08', '2026-11-08', '31° Trofeo Città di Firenze', 'Firenze'],
      ['150096', '2026-11-08', '2026-11-08', '17° Trofeo Città di Saronno', 'Saronno (VA)'],
      ['150097', '2026-11-08', '2026-11-08', '2° Trofeo Nuoto Master Sporting', 'Palermo'],
      ['150101', '2026-11-08', '2026-11-08', 'Coppa FIN Calabria - 1ª tappa', 'Crotone'],
      ['150100', '2026-11-15', '2026-11-15', '23° Trofeo De Akker', 'Bologna'],
      ['150102', '2026-11-21', '2026-11-22', '7° Trofeo Gonzaga - Memorial Rascaroli', 'Lodi'],
      ['150103', '2026-11-21', '2026-11-22', '9° Trofeo Città di Belluno', 'Belluno'],
      ['150104', '2026-11-22', '2026-11-22', '14° Trofeo Coopernuoto', 'Carpi (MO)'],
      ['150105', '2026-11-22', '2026-11-22', '11° Trofeo Flegreo', 'Napoli'],
      ['150645', '2026-11-22', '2026-11-22', 'Campionato Indoor', 'Noci (BA)'],
      ['150107', '2026-11-28', '2026-11-29', '22° Trofeo Città di Riccione', 'Riccione (RN)'],
      ['150110', '2026-11-29', '2026-11-29', '9° Trofeo Roma nuoto Master', 'Tivoli (RM)'],
      ['150111', '2026-11-29', '2026-11-29', '3° Trofeo Master TLN', 'Parabiago (MI)'],
      ['150106', '2026-11-29', '2026-11-29', '3° Trofeo Nazionale Master Città di Matera', 'Matera'],
      ['150118', '2026-12-12', '2026-12-13', 'Master Christmas', 'Livorno'],
      ['150120', '2026-12-13', '2026-12-13', '2° Trofeo Città di Rovigo', 'Rovigo'],
      ['150114', '2026-12-13', '2026-12-13', '4° Trofeo Christmas Swim', 'Modugno (BA)'],
      ['150122', '2026-12-19', '2026-12-19', 'Buon Natale Master', 'Cagliari'],
      ['150121', '2026-12-19', '2026-12-20', 'Swimmicup Merry X-Master Ed.2026', 'Milano'],
      ['150123', '2026-12-20', '2026-12-20', 'XVIII° Memorial Brunelleschi', 'Roma'],
      [nil, '2026-11-22', '2026-11-22', 'A row without FIN event id', 'Noci (BA)']
    ].map { |id, first, last, name, place| row.new(id, Date.iso8601(first), Date.iso8601(last), name, place) }
  end

  let(:season) { Struct.new(:id, :begin_date, :end_date).new(262, Date.new(2026, 9, 1), Date.new(2027, 8, 31)) }
  let(:ficr) do
    stub_request(:get, %r{apinuoto\.ficr\.it/NUO/mpcache-30/get/schedule/2026/})
      .to_return(body: Rails.root.join('spec/fixtures/external_watch/ficr-schedule-2026.json').read)
    stub_request(:get, %r{apinuoto\.ficr\.it/NUO/mpcache-30/get/schedule/2027/}).to_return(body: { data: [] }.to_json)
    ExternalWatch::Sites::Ficr.new.listings(season).listings.index_by(&:external_id)
  end
  let(:gas) do
    stub_request(:get, ExternalWatch::Sites::GoAndSwim::LIST_URL)
      .to_return(body: Rails.root.join('spec/fixtures/external_watch/goandswim-eventlist.json').read)
    ExternalWatch::Sites::GoAndSwim.new.listings(season).listings.index_by(&:title)
  end

  def verdict_of(listing) = matcher.call(listing).then { |match| [match.verdict, match.fin_event_id] }

  it 'matches the FICR masters meetings of season 262 with their FIN rows, sure' do
    expected = {
      '2026/29/27' => '150092', '2026/67/10621' => '150096', '2026/74/3' => '150097', '2026/22/2000' => '150645',
      '2026/67/10633' => '150111', '2026/87/14' => '150110', '2026/31/2' => '150122', '2026/22/5500' => '150114',
      '2026/67/10627' => '150102', '2026/43/15' => '150101', '2026/39/39' => '150094'
    }
    expected.each { |id, fin_id| expect([id, verdict_of(ficr.fetch(id))]).to eq([id, [:sure, fin_id]]) }
  end

  it 'gives a probable match on the same dates and town with no common name word (Swim Mi Cup / Swimmicup)' do
    expect(verdict_of(ficr.fetch('2026/67/10639'))).to eq([:probable, '150121'])
  end

  it 'never matches an event whose edition differs from the row of the same town and dates' do
    expect(verdict_of(ficr.fetch('2026/87/16'))).to eq([:unmatched, nil]) # 3° Winter Cup, Roma: XVIII° Memorial Brunelleschi
    expect(verdict_of(ficr.fetch('2026/67/10624'))).to eq([:unmatched, nil]) # 1^ youth meet, Lodi: 7° Trofeo Gonzaga
  end

  it 'leaves the events without a FIN row unmatched (lifesaving, youth meets, other dates)' do
    titles = ['Campionati Reg Invernali Lifesaving ES B-A', 'TROFEO CITTA\' DI REGGIO EMILIA CAT. ESORDIENTI']
    ficr.values.select { |l| titles.include?(l.title) }.each { |listing| expect(verdict_of(listing)).to eq([:unmatched, nil]) }
  end

  it 'matches the Go&Swim meetings by edition and a distinctive word, sure' do
    expect(verdict_of(gas.fetch('22° TROFEO CITTÀ DI RICCIONE'))).to eq([:sure, '150107'])
    expect(verdict_of(gas.fetch('14° TROFEO COOPERNUOTO MASTER'))).to eq([:sure, '150104'])
    expect(verdict_of(gas.fetch('23° Trofeo DE AKKER'))).to eq([:sure, '150100'])
  end

  it 'never matches on a seasonal word alone ("Natale")' do
    expect(verdict_of(gas.fetch('SJR - Coppa di Natale 2026'))).to eq([:unmatched, nil])
    expect(verdict_of(gas.fetch("2^ Trofeo sotto l'albero di Natale"))).to eq([:unmatched, nil])
  end

  it 'leaves the youth meets of the same organisers on other dates unmatched' do
    expect(verdict_of(gas.fetch('15° TROFEO NUOTO RICCIONE'))).to eq([:unmatched, nil])
    expect(verdict_of(gas.fetch('6° TROFEO COOPERNUOTO (RAGAZZI JUNIOR ASSOLUTI)'))).to eq([:unmatched, nil])
  end

  it 'calls two rows that fit equally well ambiguous, with both candidates' do
    twin = row.new('150999', Date.new(2026, 11, 22), Date.new(2026, 11, 22), 'Campionato Indoor bis', 'Noci (BA)')
    match = described_class.new(rows + [twin]).call(ficr.fetch('2026/22/2000'))

    expect([match.verdict, match.fin_event_id, match.candidates.sort]).to eq([:ambiguous, nil, %w[150645 150999]])
  end

  # E1 final review, Important 1: a wrong sure match is the costly error (E3 crawls the sure ones by itself).
  describe 'what is never sure (0.20.32 review)' do
    def listing(title, first, last = first, town: nil, site: 'ficr')
      ExternalWatch::Listing.new(site:, external_id: title, title:, first_date: Date.iso8601(first), last_date: Date.iso8601(last), town:,
                                 url: 'https://example.test/x', season_key: nil)
    end

    let(:more_rows) do
      [row.new('150278', Date.new(2027, 1, 30), Date.new(2027, 2, 21), 'Regionali Lazio', 'Ostia / Viterbo'),
       row.new('150300', Date.new(2027, 1, 10), Date.new(2027, 1, 10), '2° Circuito Valdinievole Master - 1ª prova', 'Pescia (PT)'),
       row.new('150301', Date.new(2027, 2, 21), Date.new(2027, 2, 21), 'Regionali Campania', 'Napoli')]
    end
    let(:wide) { described_class.new(rows + more_rows) }

    it 'never counts the town name as the common word too (same town, no edition: probable)' do
      expect(verdict_of(listing('Trofeo Città di Saronno', '2026-11-08', town: 'Saronno'))).to eq([:probable, '150096'])
    end

    it 'counts a seasonal word only next to the same edition, never next to the town' do
      expect(verdict_of(listing('Natale in piscina', '2026-12-19', town: 'Cagliari'))).to eq([:probable, '150122'])
    end

    it 'never calls sure a youth or lifesaving meeting, even with a common word and the town' do
      expect(wide.call(listing('Campionati Regionali Lazio Esordienti A', '2027-02-06', town: 'Ostia')).verdict).to eq(:probable)
      expect(wide.call(listing('Campionato a Squadre Ragazzi - fase regionale Campania', '2027-02-21', town: 'Napoli')).verdict).to eq(:probable)
    end

    it 'never calls sure a listing spanning more than a few days (a season-long circuit)' do
      expect(wide.call(listing('2° Circuito Valdinievole Master', '2026-12-13', '2027-06-02', site: 'goandswim')).verdict).to eq(:probable)
    end

    it 'still calls sure the town with the same edition, the names sharing only the town' do
      expect(verdict_of(listing('17° Trofeo Città di Saronno', '2026-11-08', town: 'Saronno'))).to eq([:sure, '150096'])
    end
  end

  it 'lists the sure candidate too' do
    expect(matcher.call(ficr.fetch('2026/29/27')).candidates).to eq(['150092'])
  end
end

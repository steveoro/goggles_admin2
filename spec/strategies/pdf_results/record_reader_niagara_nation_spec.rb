# frozen_string_literal: true

require 'rails_helper'

# The second NIAGARA layout ("RISULTATI COMPLETI", the natatoria.com footer: 28° Trofeo delle Dolomiti 2026, season 262),
# whose header has no column for the nation: printed before the team on the pages with a team column ("ITA  BOLZANO
# NUOTO"), under the year on the lap pages (name over team). Swimmer names replaced with FFaker names, values as printed.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  def row_of(result) = result.to_h.slice(:rank, :status, :dsq_reason, :name, :year, :nation, :team, :timing, :score)
  def teams_of(document) = tsv_results(document).map(&:team)
  def nations_of(document) = tsv_results(document).map(&:nation).tally
  def nation_in?(team) = team.to_s.split.intersect?(%w[ITA GER AUT CRO GBR])

  %w[p1 p7 p20 p32].each do |page|
    it "reads #{page} with the niagara profile: every word assigned, one record per anchor, no nation in a team, no flag", :aggregate_failures do
      document = tsv_document("niagara_dolomiti26_#{page}")
      stats = document.pages.first.to_h
      expect([document.profile_id, document.profile_version]).to eq(['niagara', 3])
      expect(stats[:assigned_words]).to eq(stats[:words])
      expect(stats[:records]).to eq(stats[:anchors])
      expect(teams_of(document)).to all(be_present)
      expect(teams_of(document).select { |team| nation_in?(team) }).to be_empty
      expect(tsv_results(document).flat_map(&:flags) + document.flags).to be_empty
    end
  end

  describe 'the meeting header (the name on the line of "Foglio n. 1", the date after the event title)' do
    it 'reads the name without the page number, the place and the date' do
      expect(tsv_document('niagara_dolomiti26_p1').meeting.to_h).to eq(name: '28° Trofeo delle Dolomiti', date: '2026-11-28', place: 'Bolzano',
                                                                       pool_length: nil)
    end

    it 'takes the same line of the next pages as page furniture' do
      document = tsv_document('niagara_dolomiti26_p1', 'niagara_dolomiti26_p7')
      expect(document.meeting.name).to eq('28° Trofeo delle Dolomiti')
      expect(document.flags).to be_empty
    end
  end

  describe 'p1 (1500 m: the nation under the year, on the line of the team)' do
    subject(:document) { tsv_document('niagara_dolomiti26_p1') }

    it 'reads the nation apart from the team, with the 29 laps' do
      first = tsv_results(document).first
      expect(row_of(first)).to eq(rank: '1', status: nil, dsq_reason: nil, name: 'MESSINEO TRISTANO', year: '2000', nation: 'ITA',
                                  team: 'ASD CHIESE NUOTO', timing: '17:46.46', score: '897.65')
      expect(tsv_laps(first).map(&:first)).to eq((1..29).map { |index| index * 50 })
    end

    it 'keeps the "SSD" printed two spaces after a team in the team: the nation of the line is the "ITA" after it' do
      expect(row_of(tsv_results(document)[7])).to include(rank: '8', team: 'VILLA BONELLI SSD', nation: 'ITA')
    end
  end

  describe 'p7 (100 m: the nation between the year and the team)' do
    subject(:document) { tsv_document('niagara_dolomiti26_p7') }

    it 'reads the nation of every row, foreign swimmers included, and leaves a team starting or ending with three capitals whole', :aggregate_failures do
      results = tsv_results(document)
      expect(nations_of(document)).to eq('ITA' => 31, 'AUT' => 1)
      expect(row_of(results[8])).to include(rank: '9', nation: 'AUT', team: 'Tri-X Kufstein Schwimmverein')
      expect(teams_of(document)).to include('SSV BOZEN', 'ASD MERANO NUOTO', 'ONDABLU SSD', 'POLISPORTIVA AVI VIPITENO STERZING ASD')
    end

    it 'reads the unranked rows (ASS, SQU) with their nation and team' do
      expect(tsv_results(document).last(3).map { |result| [result.status, result.nation, result.team] }).to eq(
        [['DNS', 'ITA', 'SSV BOZEN'], ['DSQ', 'ITA', 'ASD MERANO NUOTO'], ['DSQ', 'ITA', 'ONDABLU SSD']]
      )
    end

    it 'never takes a last name of three letters for the nation' do
      pages = tsv_pages('niagara_dolomiti26_p7')
      words = pages.first
      index = words.index { |word| word.text == 'PICCOLOMINI' }
      words[index] = words[index].with(text: 'DAL', width: 14.0)
      expect(row_of(tsv_results(described_class.call(pages)).first)).to include(name: 'DAL GABRIELE', nation: 'ITA',
                                                                                team: 'POLISPORTIVA AVI VIPITENO STERZING ASD')
    end
  end

  describe 'p20 (400 m: long teams reaching the nation, a no-show)' do
    subject(:document) { tsv_document('niagara_dolomiti26_p20') }

    it 'reads the nation after a team of any length', :aggregate_failures do
      expect(nations_of(document)).to eq('ITA' => 17, 'GER' => 2)
      expect(tsv_results(document).first(2).map { |result| [result.team, result.nation] }).to eq(
        [['POLISPORTIVA AVI VIPITENO STERZING ASD', 'ITA'], ['Tri-X Kufstein Schwimmverein', 'GER']]
      )
    end

    it 'reads the line under a no-show, a team and its nation, as the team and not as a DSQ note' do
      expect(row_of(tsv_results(document).last)).to eq(rank: nil, status: 'DNS', dsq_reason: nil, name: 'GRASSINI SILVIA GREGORIO', year: '1981',
                                                       nation: 'ITA', team: 'BOLZANO NUOTO', timing: nil, score: nil)
    end
  end

  describe 'p32 (relays: the header has a "Naz" column)' do
    it 'reads each relay with its nation and its four swimmers', :aggregate_failures do
      document = tsv_document('niagara_dolomiti26_p32')
      expect(nations_of(document)).to eq('ITA' => 8)
      expect(tsv_results(document).map { |result| result.swimmers.size }).to all(eq(4))
      expect(tsv_results(document).last.to_h).to include(status: 'DNS', team: 'ASD MERANO NUOTO')
    end
  end
end

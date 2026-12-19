# frozen_string_literal: true

require 'rails_helper'

# "Non classificati" sections (F4 of docs/plans/pdf-reader-track-plan.md): where a section ends, and what its unmarked
# rows are (out of race with a time, a no-show without; a real DSQ prints its own "SQ").
# Fixtures: pages of season-262 and 252 result PDFs, swimmer names replaced with FFaker NameIT names (team names kept).
# - indoor_p6 (ficr heat sheets): heat 6 ends with a "Non Classificati" section, then "Serie 05" starts heat 5;
# - albatros_p114 (fin heat sheets of a relay): heat blocks separated by an ignored "Pubblicata:" line only;
# - ostia_p26 / ostia_p27 (fin riepilogo of relays): sections under category headings, a lane-0 row on p. 27.
# The "FC" FIN prints between the name and the nation or the year (F2 of the plan, 0.20.25): an out-of-race marker, not a
# part of the name.
# - lazio25_p3 (fin riepilogo): a "NON CLASSIFICATI" row "BERTOLA Carlotta Elisa  FC USA 1961";
# - flegreo_p76 (fin heat sheet, "Serie unica"): a ranked row "BIANCHI Michela  FC 1985".
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  def row_of(result) = result.to_h.slice(:rank, :status, :lane, :heat, :timing)

  describe 'where a section ends' do
    it 'ends a FICR "Non Classificati" at the next heat heading, and reads the heat of each row (Indoor p. 6)', :aggregate_failures do
      document = tsv_document('indoor_p6')
      expect(row_of(tsv_result(document, 'PIERVINCENTI SEGONI ADAMO'))).to eq(rank: '7', status: nil, lane: '6', heat: '06', timing: '25:31.22')
      expect(row_of(tsv_result(document, 'SANGIORGI TIRINNANZI'))).to include(status: 'DNS', heat: '06')
      expect(row_of(tsv_result(document, 'MELEGATTI TOMMASI'))).to eq(rank: '1', status: nil, lane: '3', heat: '05', timing: '25:00.77')
      expect(row_of(tsv_result(document, 'CONCHIGLIA MICCHICHÈ'))).to include(rank: '2', status: nil, heat: '05')
      expect(row_of(tsv_result(document, 'ARRIGO BARBAGALLO'))).to include(rank: '3', status: nil, heat: '05')
      expect(document.flags.map(&:message)).not_to include('Serie 05', '» segue Serie 06')
    end

    it 'ends a FIN section at a row printing a rank and a lane (Albatros p. 114: no heading between two heat blocks)' do
      rows = tsv_results(tsv_document('albatros_p114')).map { |result| [result.relay_name, result.rank, result.status] }
      expect(rows).to eq(
        [['Albatros S.C. ssd', '1', nil], ['Atleti Amatori Matera ss', '1', nil], ['Ranidae cssd', '2', nil],
         ['Mediterranea N Grottagli', nil, 'DSQ'], ['Netium ssd', nil, 'NC'],
         ['Aquarius Piscina Canosa', '1', nil], ['Mediterraneo Sport ssd', '2', nil], ['Sports and Events ssd', '3', nil],
         ['Mediterraneo Sport ssd', nil, 'DSQ'], ['Aquarius Piscina Canosa', '1', nil]]
      )
    end

    it 'does not end a FIN riepilogo section at a row printing its lane under the rank column (Ostia p. 26)' do
      nautilus = tsv_results(tsv_document('ostia_p26')).find { |result| result.relay_name == 'NAUTILUS SSD' }
      expect(row_of(nautilus)).to eq(rank: nil, status: 'NC', lane: '2', heat: nil, timing: nil)
    end
  end

  describe 'what an unmarked row of a section is (LT4 rows; the operator, 2026-12-18)' do
    def lt4_rows(document) = tsv_lt4(document)['events'].flat_map { |event| event['results'] }

    def expect_no_show(row)
      expect(row).to include('disqualified' => false, 'status' => 'NC')
      expect(row).not_to include('out_of_race', 'ranking', 'timing')
    end

    it 'leaves an untimed row of a one-category section a no-show, not a DSQ (Ostia p. 26, MASTER 80X)', :aggregate_failures do
      row = lt4_rows(tsv_document('ostia_p26')).find { |written| written['relay_name'] == 'NAUTILUS SSD' }
      expect_no_show(row)
      expect(row['lane']).to eq(2)
    end

    it 'leaves a lane-0 row without a time a no-show (Ostia p. 26 + 27, MASTER 120X)', :aggregate_failures do
      document = tsv_document('ostia_p26', 'ostia_p27')
      kolbe = tsv_results(document).find { |result| result.lane == '0' }
      expect(kolbe.to_h.slice(:status, :category, :timing)).to eq(status: 'NC', category: '120X', timing: nil)
      expect_no_show(lt4_rows(document).find { |written| written.key?('lane') && written['lane'].zero? })
    end

    it 'leaves an untimed row of a heat section a no-show (Lalla Cecchi p. 1)', :aggregate_failures do
      row = lt4_rows(tsv_document('lalla_p1')).find { |written| written['swimmer'].to_s.include?('|LICASTRO|Alfredo|') }
      expect_no_show(row)
      expect(row['heat']).to eq(3)
    end
  end

  describe 'an "FC" printed after the swimmer name (out of race)' do
    def lt4_row(document, surname) = tsv_lt4(document)['events'].flat_map { |event| event['results'] }.find { |row| row['swimmer'].include?("|#{surname}") }

    def flag_notes(result) = result.flags.map { |flag| [flag.code, flag.message] }

    it 'reads the name without it and marks the row out of race (Lazio 2025 p. 3, NON CLASSIFICATI)', :aggregate_failures do
      document = tsv_document('lazio25_p3')
      bertola = tsv_result(document, 'BERTOLA Carlotta Elisa')
      expect(bertola.to_h.slice(:status, :nation, :year, :team, :timing)).to eq(
        status: 'NC', nation: 'USA', year: '1961', team: 'Flaminio Sporting Club', timing: "3'17.15"
      )
      expect(flag_notes(bertola)).to include([:out_of_race, 'out of race: FC'])
      expect(bertola.words.map(&:text)).to include('FC')
      expect(lt4_row(document, 'BERTOLA')).to include('swimmer' => 'F|BERTOLA|Carlotta Elisa|1961|Flaminio Sporting Club', 'out_of_race' => true)
    end

    it 'reads the name without it and marks the ranked row of a heat sheet out of race (Flegreo p. 76)', :aggregate_failures do
      document = tsv_document('flegreo_p76')
      bianchi = tsv_result(document, 'BIANCHI Michela')
      expect(bianchi.to_h.slice(:rank, :lane, :year, :team, :timing)).to eq(rank: '1', lane: '2', year: '1985', team: 'CUS Bari asd', timing: "3'04.36")
      expect(flag_notes(bianchi)).to eq([[:out_of_race, 'out of race: FC']])
      expect(lt4_row(document, 'BIANCHI|')).to include('swimmer' => 'F|BIANCHI|Michela|1985|CUS Bari asd', 'out_of_race' => true)
      expect(tsv_results(document).map(&:name)).to eq(['BIANCHI Michela', 'BIANCHI MASTROGIACOMO Natalina', 'GRASSINI Caterina'])
      words, assigned = document.pages.first.to_h.values_at(:words, :assigned_words)
      expect(assigned).to eq(words)
    end

    # The pages of +name+ with the word +from+ (on the line at +top+, any line when nil) printed +to+.
    def reprinted(name, from, to, top: nil)
      tsv_pages(name).map do |words|
        words.map { |word| word.text == from && (top.nil? || (word.top - top).abs < 1) ? word.with(text: to) : word }
      end
    end

    {
      'a FIN team stacked under the name (Campania p. 1)' => ['campania_p1', 'asd', 185.4, 'PERES Salvatore', :team, 'C.S.Portici FC'],
      'a FICR team stacked under the name (Indoor p. 24)' => ['indoor_p24', 'SSD', 173.5, 'STROMAN LORENZA', :team, 'SPORTS AND EVENTS FC'],
      'a FICR relay name read from the name column (Verolanuova p. 46)' => ['verolanuova_p46', 'FRANCIACOR', nil, "ACQUARE' FRANCIACORTA ASD", :relay_name,
                                                                            "ACQUARE' FC"]
    }.each do |label, (fixture, from, top, who, field, expected)|
      it "keeps an \"FC\" ending #{label}", :aggregate_failures do
        result = tsv_result(described_class.call(reprinted(fixture, from, 'FC', top:)), who)
        expect(result[field]).to eq(expected)
        expect(result.flags.map(&:code)).not_to include(:out_of_race)
      end
    end

    it 'keeps an "FC" ending a team name (Flegreo p. 76, "Caravaggio S.V. Aqua FC")', :aggregate_failures do
      pages = tsv_pages('flegreo_p76').map do |words|
        words.map { |word| word.text == 'ssd' && words.any? { |other| other.text == 'Caravaggio' && (other.top - word.top).abs < 1 } ? word.with(text: 'FC') : word }
      end
      second = tsv_results(described_class.call(pages))[1]
      expect(second.team).to eq('Caravaggio S.V. Aqua FC')
      expect(second.flags.map(&:code)).not_to include(:out_of_race)
    end
  end

  describe PdfResults::RecordReader::Context do
    it 'ends an unranked section on its own, keeping the event, the category and the heat' do
      context = described_class.new(event: :event, category: '45M', heat: '2')
      context.enter(:unranked, 'NC')
      context.end_unranked!
      expect(context.to_h.slice(:event, :category, :heat, :unranked)).to eq(event: :event, category: '45M', heat: '2', unranked: nil)
    end
  end
end

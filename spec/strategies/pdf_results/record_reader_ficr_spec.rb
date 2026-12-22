# frozen_string_literal: true

require 'rails_helper'

# FICR result PDFs ("Riepilogo" listings of the Federazione Italiana Cronometristi, season 262: 25° Trofeo Città di
# Verolanuova, XXI Meeting della Solidarietà): the ficr profile, two-line records (name over team, the team wrapping
# onto a third line), lap deltas in brackets, FINA points under the final time, category headings ("» segue" on a
# continuation page), NP / SQ rows under "Non Classificati", relays with one row per swimmer and the year on the line
# below it. Values as printed.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  def row_of(result) = result.to_h.slice(:rank, :status, :dsq_reason, :name, :year, :nation, :team, :lane, :category, :timing, :score)

  def lt4_row(lt4, swimmer_name)
    lt4['events'].flat_map { |event| event['results'] }.find { |row| row['swimmer'].to_s.include?("|#{swimmer_name}|") }
  end

  describe 'Verolanuova p44 + p45 (400 m Misti: laps over bracketed deltas, an SQ row, NP rows, a "» segue" page)' do
    subject(:document) { tsv_document('verolanuova_p44', 'verolanuova_p45') }

    it 'detects the ficr profile, the meeting and the event, every word assigned and every anchor a record' do
      expect(document.profile_id).to eq('ficr')
      expect(document.meeting.to_h).to eq(name: '25°Trofeo Master Città di Verolanuova', date: '2026-10-25', place: 'Verolanuova', pool_length: nil)
      expect(document.pages.map(&:to_h)).to eq(
        [{ page: 44, profile_id: 'ficr', words: 468, assigned_words: 468, anchors: 15, records: 15 },
         { page: 45, profile_id: 'ficr', words: 195, assigned_words: 195, anchors: 4, records: 4 }]
      )
      event = document.events.first
      expect([event.title, event.length, event.stroke, event.gender, event.relay,
              event.results.size]).to eq(['400m Misti Master Misti', '400', 'MI', 'X', false, 19])
      expect(document.flags).to be_empty
    end

    it 'reads the cumulative laps, the bracketed deltas and the FINA points printed under the final time' do
      baiguera = tsv_result(document, 'BAIGUERA MARTA ISIDE')
      expect(row_of(baiguera)).to eq(
        rank: '1', status: nil, dsq_reason: nil, name: 'BAIGUERA MARTA ISIDE', year: '1994', nation: 'ITA', team: 'VEROLANUOTO', lane: '4',
        category: 'M30 Master Femmine 30 - 34', timing: '5:53.91', score: '831,39'
      )
      expect(tsv_laps(baiguera).values_at(0, 1, -1)).to eq([[50, '39.17', '39.17', true], [100, '1:24.44', '45.27', true], [350, '5:18.03', '38.78', true]])
      expect(tsv_results(document).flat_map(&:flags)).to be_empty
    end

    it 'reads an SQ row: the full-distance lap as its time, the wrapped team, then the note printed on the same line' do
      mattioli = tsv_result(document, 'MATTIOLI FRANCO')
      expect(row_of(mattioli)).to eq(
        rank: nil, status: 'DSQ', dsq_reason: 'Nuotata Irregolare -', name: 'MATTIOLI FRANCO', year: '2000', nation: 'ITA', team: 'VIADANA NUOTO LIBERTAS',
        lane: '2', category: 'M25 Master Maschi 25 - 29', timing: '5:14.72', score: nil
      )
      expect(tsv_laps(mattioli).values_at(0, -1)).to eq([[50, '34.77', '34.77', true], [350, '4:39.36', '36.98', true]])
    end

    it 'reads the NP rows under "Non Classificati" with no time' do
      expect(row_of(tsv_result(document, 'PARABOSCHI MARIA-GIU'))).to eq(
        rank: nil, status: 'DNS', dsq_reason: nil, name: 'PARABOSCHI MARIA-GIU', year: '1986', nation: 'ITA', team: 'IDEA SPORT SSD', lane: '3',
        category: 'M40 Master Femmine 40 - 44', timing: nil, score: nil
      )
    end

    it 'keeps the printed status token of an NP row (the marker Data-Fix keeps as the note) and of an SQ row, none for a ranked row' do
      expect(tsv_result(document, 'PARABOSCHI MARIA-GIU').status_text).to eq('NP')
      expect(tsv_result(document, 'MATTIOLI FRANCO').status_text).to eq('SQ')
      expect(tsv_result(document, 'BAIGUERA MARTA ISIDE').status_text).to be_nil
    end

    it 'goes on with the category of the "» segue" heading on the next page' do
      expect(row_of(tsv_result(document,
                               'FACCHINI ORNELLA'))).to include(rank: '2', category: 'M55 Master Femmine 55 - 59', team: 'SPORTING LODI SSD', timing: '8:37.69')
    end

    it 'writes the SQ row as a disqualified result with its time and note' do
      row = lt4_row(tsv_lt4(document), 'MATTIOLI')
      expect(row).to include('category' => 'M25', 'timing' => "5'14.72", 'disqualified' => true, 'disqualification_notes' => 'Nuotata Irregolare -')
      expect(row['ranking']).to be_nil
    end
  end

  describe 'Verolanuova p2 + p3 (a "» segue" heading, wrapped teams, NP rows)' do
    it 'reads the first rows under the continued heading and an NP row with its category' do
      document = tsv_document('verolanuova_p2')
      expect(document.pages.first.to_h).to include(words: 313, assigned_words: 313, anchors: 19, records: 19)
      expect(row_of(tsv_result(document, 'SALA FEDERICA'))).to eq(
        rank: '2', status: nil, dsq_reason: nil, name: 'SALA FEDERICA', year: '1997', nation: 'ITA', team: 'TEAM LOMBARDIA NUOTO MGM SPORT', lane: '6',
        category: 'M30 Master Femmine 30 - 34', timing: '32.53', score: '783,89'
      )
      expect(row_of(tsv_result(document,
                               'MERLI ANDREA'))).to include(status: 'DNS', team: 'STRADIVARI NUOTO ASD', category: 'M40 Master Maschi 40 - 44', timing: nil)
    end

    it 'reads the team wrapped under an NP row as team, not as a DSQ note' do
      zampolli = tsv_result(tsv_document('verolanuova_p3'), 'ZAMPOLLI ELENA')
      expect(row_of(zampolli)).to include(status: 'DNS', dsq_reason: nil, team: 'MANTOVA NUOTO MASTER ASD', year: '1974', lane: '7')
      expect(zampolli.flags).to be_empty
    end
  end

  describe 'Verolanuova p24 (200 m Dorso: the over-80 swimmers printed again under "M80 Master Misti 80 - 99")' do
    subject(:document) { tsv_document('verolanuova_p24') }

    it 'keeps one copy of each swim, the one under the heading that tells the gender, and flags the other' do
      expect(document.pages.first.to_h).to include(anchors: 11, records: 11)
      expect(tsv_results(document).size).to eq(9)
      expect(tsv_results(document).count { |result| result.name == 'MERCATI GHERARDO' }).to eq(1)
      expect(row_of(tsv_result(document, 'VILLA MARIO'))).to include(rank: '1', category: 'M80 Master Maschi 80 - 84', timing: '4:59.15')
      expect(row_of(tsv_result(document, 'MERCATI GHERARDO'))).to include(rank: '1', category: 'M85 Master Maschi 85 - 89', timing: '6:57.52')
      expect(document.flags.map { |flag| [flag.code, flag.severity] }).to eq([%i[repeated warn], %i[repeated warn]])
      expect(document.flags.map(&:message)).to include('200m Dorso Master Misti: MERCATI GHERARDO printed again (M80 Master Misti 80 - 99), left out')
    end
  end

  describe 'Verolanuova p46 (4x50 m relays: relay row, team over the bracketed deltas, one row per swimmer)' do
    subject(:document) { tsv_document('verolanuova_p46') }

    let(:ispra) { tsv_results(document).first }

    it 'reads the relay name of the relay row, the wrapped team, the laps and the points' do
      expect(document.pages.first.to_h).to include(words: 230, assigned_words: 230, anchors: 4, records: 4)
      expect(ispra.to_h.slice(:rank, :relay_name, :team, :lane, :nation, :category, :timing, :score)).to eq(
        rank: '1', relay_name: 'SPORT CLUB 12 SD - ISP', team: 'SPORT CLUB 12 SD - ISPRA', lane: '4', nation: 'ITA',
        category: 'M80 Master Misti 80 - 99', timing: '2:08.16', score: '712,70'
      )
      expect(tsv_laps(ispra)).to eq([[50, '25.88', '25.88', true], [100, '59.31', '33.43', true], [150, '1:36.61', '37.30', true]])
      expect(ispra.flags).to be_empty
    end

    it 'reads every swimmer row with the year printed on the line below it' do
      expect(ispra.swimmers.map { |swimmer| [swimmer.name, swimmer.year, swimmer.nation] }).to eq(
        [['COSTANTE GABRIELE', '2003', 'ITA'], ['PESANDO LORENZO', '2004', 'ITA'], ['CLINI CAMILLA', '2005', 'ITA'], ['DE RENZIS VITTORIA', '2006', 'ITA']]
      )
    end

    it 'never takes the end of a wrapped team ("FRANCIACORTA ASD", "NUOTO MGM SPORT") for a swimmer' do
      acquare = tsv_result(document, "ACQUARE' FRANCIACORTA ASD")
      expect(acquare.swimmers.map(&:name)).to eq(['SIMONETTI GIORGIO', 'RITARDO ANDREA', 'ZANINI FRANCESCA', 'RITARDO VERONICA'])
      lombardia = tsv_result(document, 'TEAM LOMBARDIA NUOTO MGM SPORT')
      expect(lombardia.to_h.slice(:relay_name, :category, :timing)).to eq(relay_name: 'TEAM LOMBARDIA NUOT', category: 'Master Misti 100 - 119', timing: '1:51.99')
      expect(lombardia.swimmers.map { |swimmer| [swimmer.name, swimmer.nation] }.first).to eq(['PAVLIKOVA BARBORA', 'CZE'])
      expect(tsv_results(document).flat_map(&:flags)).to be_empty
    end
  end

  # 9° Trofeo Roma Nuoto Master (Tivoli, 2026; swimmer names from FFaker): before 0.20.15 the team line
  # "FITNESS CENTER 2021 SSD" was read as the first swimmer row (the "2021" inside the name looked like a year), so the
  # four swimmers moved down one row and the last one was appended to the team.
  describe 'Trofeo Roma p58 (4x50 m relays: a team name with a year-like number inside it)' do
    subject(:document) { tsv_document('roma_p58') }

    let(:fitness) { tsv_result(document, 'FITNESS CENTER 2021 SSD') }

    it 'reads the team line as the team, not as a swimmer row' do
      expect(fitness.to_h.slice(:rank, :relay_name, :team, :lane, :category, :timing, :score)).to eq(
        rank: '5', relay_name: 'FITNESS CENTER 2021 SSD (M1', team: 'FITNESS CENTER 2021 SSD', lane: '7',
        category: 'Master Misti 120 - 159', timing: '2:32.87', score: '644,99'
      )
      expect(fitness.swimmers.map { |swimmer| [swimmer.name, swimmer.year, swimmer.nation] }).to eq(
        [['MASTROGIACOMO ADAMO ADELAIDE', '1993', 'ITA'], ['PATRIZI SABINA', '1991', 'ITA'],
         ['OLIVETTI BRIGITTA', '1989', 'ITA'], ['MOTTA GENOVEFFA', '1991', 'ITA']]
      )
      expect(tsv_laps(fitness)).to eq([[50, '33.37', '33.37', true], [100, '1:17.43', '44.06', true], [150, '1:49.57', '32.14', true]])
      expect(fitness.flags).to be_empty
    end

    it 'reads the other relays of the page as before' do
      expect(tsv_results(document).map { |result| [result.rank, result.team, result.swimmers.size] }).to eq(
        [['1', 'SSD PARCO DEI PINI A R.L.', 4], ['2', 'NAUTILUS SSD', 4], ['3', 'LE COLLINE SSD', 4],
         ['4', 'SWIMMING CLUB ASD ETS', 4], ['5', 'FITNESS CENTER 2021 SSD', 4]]
      )
      expect(document.pages.first.to_h).to include(words: 267, assigned_words: 267, anchors: 5, records: 5)
    end
  end

  describe 'Verolanuova p48 (a disqualified relay with no swimmer rows)' do
    it 'reads its time from the full-distance lap and its note' do
      document = tsv_document('verolanuova_p48')
      gam = tsv_result(document, 'G.A.M. TEAM SSD - BRES')
      expect(gam.to_h.slice(:rank, :status, :dsq_reason, :team, :category, :timing)).to eq(
        rank: nil, status: 'DSQ', dsq_reason: 'Cambio Irregolare', team: 'G.A.M. TEAM SSD - BRESCIA', category: 'Master Misti 160 - 199', timing: '2:09.19'
      )
      expect(gam.swimmers).to be_empty
      expect(tsv_result(document, 'VEROLANUOTO').swimmers.size).to eq(4)
    end
  end

  describe 'Solidarietà p1 (50 m SL: one overall ranking, ties with a blank rank, wrapped teams)' do
    subject(:document) { tsv_document('solidarieta_p1') }

    it 'anchors a tied row with no rank on its lane and reads the team wrapped onto a third line' do
      expect(document.pages.first.to_h).to eq(page: 1, profile_id: 'ficr', words: 357, assigned_words: 357, anchors: 26, records: 26)
      expect(row_of(tsv_result(document, 'POLISANO GABRIELE'))).to include(rank: '10', team: 'S.C. TUSCOLANO BY COREFIT SSD', timing: '27.34')
      expect(row_of(tsv_result(document, 'VIOLA FRANCESCO'))).to eq(
        rank: nil, status: nil, dsq_reason: nil, name: 'VIOLA FRANCESCO', year: '1982', nation: 'ITA', team: 'ROMA NUOTO MASTER SSD', lane: '3',
        category: nil, timing: '27.34', score: '856,98'
      )
      expect(row_of(tsv_result(document, 'ADAMO LORENZO'))).to include(rank: nil, team: 'CS ONDA BLU TORVAJANICA ASD', timing: '27.89')
      expect(tsv_results(document).flat_map(&:flags)).to be_empty
    end

    it 'leaves the printed overall ranks out of the LT4 (Phase 5 ranks the rows)' do
      lt4 = tsv_lt4(document)
      expect(lt4['events'].map { |event| [event['eventCode'], event['eventGender'], event['ranks']] }).to eq([['50SL', '', 'event']])
      expect(lt4_row(lt4, 'VIOLA')).to include('timing' => '27.34', 'team' => 'ROMA NUOTO MASTER SSD', 'category' => 'M40')
      expect(lt4_row(lt4, 'VIOLA')).not_to have_key('ranking')
    end
  end

  describe 'Solidarietà p15 (50 m Rana, "Non Classificati": NP and SQ rows, notes right-aligned on a line of their own)' do
    subject(:document) { tsv_document('solidarieta_p15') }

    it 'reads each SQ note and the time printed in the 50 m column as the final time' do
      expect(document.pages.first.to_h).to include(words: 94, assigned_words: 94, anchors: 5, records: 5)
      rows = tsv_results(document).map { |result| result.to_h.values_at(:status, :name, :timing, :dsq_reason) }
      expect(rows).to eq(
        [['DNS', 'BELLI PAOLOBELLI MARIO', nil, nil], ['DNS', 'ARISTEI FLAVIO', nil, nil],
         ['DSQ', 'CINTI CEPRINI MARGHERITA', '47.33', 'Arrivo Irregolare'], ['DSQ', 'COLELLA SARA', '55.21', 'Falsa Partenza'],
         ['DSQ', 'FANINI DIEGO', '42.45', 'Virata Irregolare']]
      )
      expect(tsv_result(document, 'COLELLA SARA').team).to eq('H2O TERAMO')
    end
  end

  # (0.20.54) 4° Trofeo Christmas Swim 2026 (season 262; swimmer names replaced with FFaker NameIT names, team names kept):
  # FICR prints, on a row that did not start ("NP" under "Non Classificati"), the lap times of another lane of the same
  # heat (the NP relay of lane 4 prints the four splits of the relay of lane 5, the NP swimmers of page 39 those of other
  # swimmers): before, the time under the full-distance lap label became its time (an out-of-race swim with someone
  # else's time) and the other ones its laps.
  describe 'Christmas Swim 2026 p58 + p39 (NP rows printing the lap times of another lane)' do
    subject(:document) { tsv_document('xmas_p58', 'xmas_p39') }

    let(:no_shows) { tsv_results(document).select { |result| result.status == 'DNS' } }

    it 'reads an NP row with no time and no laps, whatever lap times it prints', :aggregate_failures do
      expect(no_shows.size).to eq(4)
      expect(no_shows.map(&:status_text).uniq).to eq(['NP'])
      expect(no_shows.map(&:timing)).to all(be_nil)
      expect(no_shows.map { |result| tsv_laps(result) }).to all(be_empty)
    end

    it 'keeps the time and the laps of the ranked relay whose lap times the NP relay printed again', :aggregate_failures do
      relays = tsv_results(document).select { |result| result.swimmers.any? || result.status == 'DNS' }.first(3)
      lane_five = relays.find { |result| result.lane == '5' && result.rank == '1' }
      expect(lane_five.timing).to eq('3:18.60')
      expect(tsv_laps(lane_five).map(&:first)).to eq([50, 100, 150])
      expect(lane_five.swimmers.size).to eq(4)
      np_relay = no_shows.find { |result| result.lane == '4' && result.relay_name.present? }
      expect(np_relay).to have_attributes(timing: nil, swimmers: [], laps: [])
    end

    it 'writes the NP rows as no-shows: no time, no laps, the printed marker as the note' do
      rows = tsv_lt4(document)['events'].flat_map { |event| event['results'] }.select { |row| row['status'] == 'NP' }
      expect(rows.size).to eq(4)
      expect(rows.map { |row| [row['timing'], Array(row['laps']).size, row['disqualified']] }.uniq).to eq([[nil, 0, false]])
    end
  end
end

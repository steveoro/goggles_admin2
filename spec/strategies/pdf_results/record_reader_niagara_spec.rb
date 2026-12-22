# frozen_string_literal: true

require 'rails_helper'

# NIAGARA result PDFs (9° Trofeo Città di Belluno, season 262): the niagara profile, name over team, a team running
# past its column, '-' rows with the DSQ reason on a line of its own, relays with one row per swimmer. Values as printed.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  def row_of(result) = result.to_h.slice(:rank, :status, :dsq_reason, :name, :year, :nation, :team, :timing, :score)

  describe 'Belluno p1 (400 m, cumulative row then delta row, name over team)' do
    subject(:document) { tsv_document('belluno_p1') }

    it 'detects the niagara profile and turns every rank anchor into a record, every word assigned' do
      expect(document.profile_id).to eq('niagara')
      expect(document.pages.first.to_h).to eq(page: 1, profile_id: 'niagara', words: 713, assigned_words: 713, anchors: 27, records: 27)
      expect(document.meeting.to_h).to eq(name: "9° TROFEO CITTA' DI BELLUNO", date: '2026-11-21', place: 'Belluno', pool_length: nil)
      event = document.events.first
      expect([event.length, event.stroke, event.gender, event.relay, event.results.size]).to eq(['400', 'MI', 'X', false, 27])
    end

    it 'reads a team printed on the delta row past the name column' do
      bianchini = tsv_result(document, 'BIANCHINI GIACOMO')
      expect(row_of(bianchini)).to eq(
        rank: '6', status: nil, dsq_reason: nil, name: 'BIANCHINI GIACOMO', year: '2007', nation: 'ITA', team: 'SPORTIVAMENTE BELLUNO SSD',
        timing: '05:12.88', score: '826.45'
      )
      expect(tsv_laps(bianchini).values_at(0, 1, -1)).to eq([[50, '32.71', '32.71', true], [100, '01:10.82', '38.11', true],
                                                             [350, '04:36.57', '37.20', true]])
      expect(bianchini.flags).to be_empty
    end

    it 'reads a name running into the year column (PATRICK over 1966) and a team ending past its column before ITA' do
      expect(row_of(tsv_result(document, 'GAGNO LAURENCE PATRICK'))).to include(year: '1966', team: 'UOEI CANDIDO CABBIA - TRE', timing: '05:43.80')
      modenese = tsv_result(document, 'MODENESE MIRKO')
      expect(row_of(modenese)).to include(nation: 'ITA', team: 'RANAZZURRA CONEGLIANO SSD', timing: '06:12.10')
      expect(modenese.flags).to be_empty
    end
  end

  describe 'Belluno p1 + p2 (rows with the rank "-": the DSQ reason on a line of its own)' do
    subject(:document) { tsv_document('belluno_p1', 'belluno_p2') }

    it 'reads the reason as the DSQ note and keeps the laps printed' do
      quaggio = tsv_result(document, 'QUAGGIO EMANUELE')
      expect(row_of(quaggio)).to eq(
        rank: nil, status: 'DSQ', dsq_reason: 'frazione dorso', name: 'QUAGGIO EMANUELE', year: '1969', nation: 'ITA',
        team: 'RIVIERA NUOTO - DOLO', timing: nil, score: nil
      )
      expect(tsv_laps(quaggio).values_at(0, 1, -1)).to eq([[50, '50.78', '50.78', true], [100, '01:51.03', '01:00.25', true],
                                                           [350, '06:28.15', '43.72', true]])
      expect(tsv_result(document, 'SORDI MARIO').dsq_reason).to eq('frazione farfalla')
      expect(document.pages.map(&:assigned_words)).to eq(document.pages.map(&:words))
      expect(document.pages.map(&:records)).to eq(document.pages.map(&:anchors))
    end

    it 'flags the laps a disqualified swimmer has no time for' do
      galenda = tsv_result(document, 'GALENDA TATIANA')
      expect(galenda.status).to eq('DSQ')
      expect(galenda.flags.map(&:message)).to eq(['no lap time printed for 250, 300, 350 m'])
    end
  end

  describe 'Belluno p32 (a long team printed over the lap column)' do
    subject(:document) { tsv_document('belluno_p32') }

    it 'moves the end of the team back into it, flagged as a spill' do
      cannataro = tsv_result(document, 'CANNATARO EMILIO')
      expect(row_of(cannataro)).to include(team: 'CSS COORDINAMENTO SERVIZI PER LO SPORT SSD', timing: '01:11.94', score: '821.24')
      expect(tsv_laps(cannataro)).to eq([[50, '33.25', '33.25', true]])
      expect(cannataro.flags.map { |flag| [flag.code, flag.message] }).to eq([[:spill, 'moved: SSD -> Società']])
      expect(document.pages.first.to_h).to include(words: 710, assigned_words: 710, anchors: 53, records: 53)
    end
  end

  describe 'Belluno p9 (mixed relay: the relay row, then one row per swimmer with the cumulative and the leg time)' do
    subject(:document) { tsv_document('belluno_p9') }

    let(:stra) { tsv_results(document).first }

    it 'reads the relay row and its four swimmers, names starting left of the Società label' do
      expect(document.events.map { |event| [event.length, event.stroke, event.gender, event.relay] }).to eq([['4x50', 'MI', 'X', true]])
      expect(stra.to_h.slice(:rank, :team, :nation, :timing, :score)).to eq(rank: '1', team: 'CENTRO NUOTO STRA', nation: 'ITA', timing: '01:59.98',
                                                                            score: '821.80')
      expect(stra.swimmers.map { |member| [member.name, member.year] }).to eq(
        [['BOSCARO GIULIO', '1998'], ['TONIOLO IRENE', '1997'], ['RIZZATO SAMUELE', '1998'], ['CEOLDO GIULIA', '1991']]
      )
      expect(tsv_laps(stra)).to eq([[50, '27.28', '27.28', true], [100, '01:02.36', '35.08', true], [150, '01:29.33', '26.97', true]])
      expect(document.pages.first.to_h).to include(words: 319, assigned_words: 319, anchors: 10, records: 10)
      expect(tsv_results(document).map { |result| result.swimmers.size }).to all(eq(4))
    end

    it 'writes one LT4 lap per leg, the last leg time from the relay time' do
      row = tsv_lt4(document)['events'].first['results'].first
      expect(row['laps'].map { |lap| lap.values_at('distance', 'timing', 'delta') }).to eq(
        [['50m', '27.28', '27.28'], ['100m', "1'02.36", '35.08'], ['150m', "1'29.33", '26.97'], ['200m', "1'59.98", '30.65']]
      )
      expect(row['laps'].first['swimmer']).to eq('|BOSCARO|GIULIO|1998|CENTRO NUOTO STRA')
    end

    it 'leaves a bracketed time printed past the points unused, never in a name' do
      words = tsv_pages('belluno_p9')
      ceoldo = words.first.find { |word| word.text == 'CEOLDO' }
      words.first << ceoldo.with(left: 535.1, width: 27.3, text: '(02:24.28)')
      relay = tsv_results(described_class.call(words)).first
      expect(relay.swimmers.last.name).to eq('CEOLDO GIULIA')
      expect(relay.flags.map { |flag| [flag.code, flag.message] }).to eq([[:unused_words, 'unused: (02:24.28)']])
    end
  end

  # F1 (0.20.24): the 800 and 1500 m headers print their later lap labels on lines of their own (lap rows), moved left
  # under the year (800 m) or the name (1500 m). Values as printed.
  describe 'Verona 2026 p26 (1500 m: six lines per swim, three pairs of cumulative and delta rows)' do
    subject(:document) { tsv_document('verona26_p26') }

    it 'reads every swim of the page with the niagara profile version 3, every word assigned' do
      page = document.pages.first.to_h
      expect([document.profile_version, *page.values_at(:profile_id, :anchors, :records)]).to eq([3, 'niagara', 9, 9])
      expect(page[:assigned_words]).to eq(page[:words])
      expect(tsv_results(document).size).to eq(9)
      expect(tsv_results(document).flat_map(&:flags)).to be_empty
    end

    it 'reads the name over the team, the final time with the points, and the 29 laps from 50 to 1450 m' do
      first = tsv_results(document).first
      expect(row_of(first)).to eq(
        rank: '1', status: nil, dsq_reason: nil, name: 'LOLLI GIULIETTA', year: '1986', nation: 'ITA', team: 'H. SPORT SSD - FIRENZE',
        timing: '16:04.55', score: '1013.69'
      )
      laps = tsv_laps(first)
      expect(laps.map(&:first)).to eq((1..29).map { |index| index * 50 })
      expect(laps.values_at(0, 7, 8, 18, -1)).to eq([[50, '29.15', '29.15', true], [400, '04:11.63', '31.92', true], [450, '04:43.85', '32.22', true],
                                                     [950, '10:08.03', '32.67', true], [1450, '15:34.60', '32.53', true]])
      expect(laps.map(&:last)).to all(be(true))
    end
  end

  describe 'Veneto 2025 p7 (1500 m without laps: the final time on the line of the FINALE label, two lines below the team)' do
    subject(:document) { tsv_document('veneto25_p7') }

    it 'reads every swim with its team, final time and points' do
      results = tsv_results(document)
      expect(results.size).to eq(9)
      expect(row_of(results.first)).to eq(
        rank: '1', status: nil, dsq_reason: nil, name: 'LOLLI GIULIETTA', year: '1978', nation: 'ITA', team: 'DLF NUOTO LIVORNO',
        timing: '17:06.50', score: '999.50'
      )
      expect(row_of(results.last)).to include(rank: '9', nation: 'ITA', team: 'RIVIERA NUOTO - DOLO', timing: '19:14.00', score: '872.25')
      expect(results.map { |result| Array(result.laps) }).to all(be_empty)
      expect(results.flat_map(&:flags)).to be_empty
      page = document.pages.first.to_h
      expect(page[:assigned_words]).to eq(page[:words])
    end
  end

  # F1 spec gaps (review of 0.20.24), status tokens injected in the anonymized fixtures: what ends the extended
  # continuation gap of a swim without laps, and what bounds it.
  describe 'Veneto 2025 p7 with a status on the line of the FINALE label' do
    let(:pages) { tsv_pages('veneto25_p7') }
    let(:words) { pages.first }

    # Prints +status+ in place of the final time +timing+ and drops the points after it.
    def print_status(timing, status)
      final = words.find { |word| word.text == timing }
      words.delete(words.find { |word| (word.top - final.top).abs < 2 && word.left > final.left })
      words[words.index(final)] = final.with(text: status, width: 18.0)
    end

    it 'ends a swim on its status two lines below the team (ASS, RIT), every word assigned', :aggregate_failures do
      print_status('17:06.50', 'ASS')
      print_status('17:27.10', 'RIT')
      document = described_class.call(pages)
      results = tsv_results(document)
      expect(results.size).to eq(9)
      expect(results.first(2).map { |result| [result.status, result.status_text, result.timing] }).to eq([['DNS', 'ASS', nil], ['DNF', 'RIT', nil]])
      expect(results.flat_map(&:flags)).to be_empty
      page = document.pages.first.to_h
      expect(page[:assigned_words]).to eq(page[:words])
    end

    it 'takes no line past one gap below a swim that has its time', :aggregate_failures do
      final = words.select { |word| PdfResults::Tokens.timing?(word.text) }.max_by(&:top)
      words << final.with(left: 60.0, top: final.top + 30, width: 40.0, text: 'Riepilogo')
      document = described_class.call(pages)
      expect(tsv_results(document).last.flags).to be_empty
      expect(document.flags.map { |flag| [flag.code, flag.message] }).to include([:unknown_line, 'Riepilogo'])
    end
  end

  describe 'Verona 2026 with a status on a lap line ("SQU" under FINALE, Verona 3° p29)' do
    # Prints "SQU" in place of the first swim's final time, without its points.
    def squ_document(name)
      pages = tsv_pages(name)
      first = tsv_results(tsv_document(name)).first
      words = pages.first
      words.delete(words.find { |word| word.text == first.score })
      final = words.find { |word| word.text == first.timing }
      words[words.index(final)] = final.with(text: 'SQU', width: 18.0)
      described_class.call(pages)
    end

    { 'verona26_p26' => 29, 'verona26_p22' => 15 }.each do |name, count|
      it "reads the status and every lap of the line (#{name})", :aggregate_failures do
        first = tsv_results(squ_document(name)).first
        expect([first.status, first.status_text, first.timing, first.score]).to eq(['DSQ', 'SQU', nil, nil])
        expect(tsv_laps(first).map(&:first)).to eq((1..count).map { |index| index * 50 })
        expect(first.flags).to be_empty
      end
    end
  end

  describe 'Verona 2026 p22 (800 m: the 400m label printed under the year)' do
    subject(:document) { tsv_document('verona26_p22') }

    it 'gives every swim its 400 m lap' do
      first = tsv_results(document).first
      expect(tsv_laps(first).map(&:first)).to eq((1..15).map { |index| index * 50 })
      expect(tsv_laps(first).values_at(6, 7, 8)).to eq([[350, '04:01.46', '35.24', true], [400, '04:36.77', '35.31', true],
                                                        [450, '05:11.03', '34.26', true]])
      expect(tsv_results(document).flat_map(&:flags).map(&:code)).not_to include(:lap_missing, :lap_unplaced)
    end
  end
end

# frozen_string_literal: true

require 'rails_helper'

# DBMEETING result PDFs (31° Trofeo Città di Firenze, season 262): the dbmeeting profile, packed lap tokens, 'nc' and
# 'fc' rows, the DSQ reason printed over the points, the team ranking table. Values as printed in the PDF.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  # Lines starting with a rank, 'nc' or 'fc' in the 'Cl.' column.
  def rank_lines(name)
    markers = %w[nc fc]
    tsv_lines(name).count do |line|
      first = line.words.first
      first.left < 35 && (PdfResults::Tokens.rank(first.text) || markers.include?(first.text))
    end
  end

  # (0.20.45, profile version 3) The "Punti" column (rank points, "10,00" for the winner) printed between the time and
  # the score is never a lap, also on a page with 50 m swims only: no 50 m split evidence there for FiftySplits, which
  # used to drop it. A page of the Master Christmas 2025 cut above its 200 m events, names from FFaker.
  describe 'a 50 m page printing the Punti column' do
    subject(:document) { tsv_document('dbmeeting_punti_50m') }

    it 'reads no lap and no warning from the points, every word assigned, the score from P.Tab', :aggregate_failures do
      results = tsv_results(document)
      expect(document.profile_id).to eq('dbmeeting')
      expect(results.map(&:timing)).to eq(%w[00.50.01 00.54.89 00.58.03 01.03.20])
      expect(results.map(&:laps)).to all(be_empty)
      expect(results.map(&:score)).to eq(%w[671,27 611,59 626,23 575])
      expect((document.flags + results.flat_map(&:flags)).map(&:code)).to be_empty
      expect(document.pages.first.to_h).to include(records: 4)
      expect(document.pages.first.to_h[:assigned_words]).to eq(document.pages.first.to_h[:words])
    end
  end

  # (0.20.49 sweep) the other DBMEETING order, "Tempo P.Tab Punti" (Il Piastrà 2026 p. 12, 50 m backstroke, the names
  # from FFaker, the codes random): the points read as no lap, the score from P.Tab
  describe 'a 50 m page printing "Punti" after "P.Tab" (Il Piastrà 2026 p. 12)' do
    subject(:document) { tsv_document('dbmeeting_piastra26_p12') }

    it 'reads no lap and no warning from the points, every word assigned, the score from P.Tab', :aggregate_failures do
      results = tsv_results(document)
      expect(document.profile_id).to eq('dbmeeting')
      expect(results.size).to eq(24)
      expect(results.first(2).map(&:timing)).to eq(%w[00.35.94 00.39.41])
      expect(results.first(2).map(&:score)).to eq(%w[784,92 715,81])
      expect(results.map(&:laps)).to all(be_empty)
      expect((document.flags + results.flat_map(&:flags)).map(&:code)).to be_empty
      expect(document.pages.first.to_h[:assigned_words]).to eq(document.pages.first.to_h[:words])
    end
  end

  # (0.20.50) a DBMEETING line ending on an unclosed "(" (a points cell "(657,31", a DSQ note) no longer makes the next
  # row a wrapped leg time: a wrap's first bracket closes ("26 10)"); the fixture above with one word added
  it 'reads the row after a line ending on an unclosed bracket as a row of its own' do
    rows = Rails.root.join('spec/fixtures/pdf_results/tsv/dbmeeting_piastra26_p12.tsv').read.lines(chomp: true).map { |line| line.split("\t", -1) }
    last_word = rows.select { |row| row[0] == '5' && row[11] == '784,92' }.max_by { |row| row[6].to_f } # (the Punti cell)
    rows.insert(rows.index(last_word) + 1, last_word.dup.tap { |row| row[6] = format('%.2f', row[6].to_f + 40) }.tap { |row| row[11] = '(657,31' })
    pages = PdfResults::Geometry::WordSource.parse_tsv(rows.map { |row| row.join("\t") }.join("\n"))
    results = tsv_results(described_class.call(pages, profile: 'dbmeeting'))
    expect(results.first(3).map(&:timing)).to eq(%w[00.35.94 00.39.41 00.44.10])
  end

  describe 'Firenze p1 (800 m, laps packed one word each)' do
    subject(:document) { tsv_document('firenze_p1') }

    let(:mencherini) { tsv_result(document, 'MENCHERINI BEATRICE') }

    it 'detects the dbmeeting profile and turns every rank anchor into a record, every word assigned' do
      expect(document.profile_id).to eq('dbmeeting')
      expect(rank_lines('firenze_p1')).to eq(8)
      expect(document.pages.first.to_h).to eq(page: 1, profile_id: 'dbmeeting', words: 310, assigned_words: 310, anchors: 8, records: 8)
      expect(document.flags).to be_empty
    end

    it 'reads the meeting header, the event and the category sections' do
      expect(document.meeting.to_h).to eq(name: 'XXXI° Trofeo Città di Firenze', date: '2026-11-08', place: 'FIRENZE', pool_length: nil)
      event = document.events.first
      expect([event.length, event.stroke, event.gender, event.relay]).to eq(['800', 'SL', 'F', false])
      expect(event.results.map(&:category).tally).to eq('M 20' => 3, 'M 25' => 2, 'M 30' => 3)
    end

    it 'reads the first swimmer: FIN code, team, final time, 15 laps (the 800 m token is the final itself)' do
      expect(mencherini.to_h.except(:words, :laps, :flags, :swimmers)).to eq(
        page: 1, rank: '1', status: nil, dsq_reason: nil, name: 'MENCHERINI BEATRICE', relay_name: nil, year: '2007', gender: 'F',
        nation: nil, category: 'M 20', team: 'H. SPORT SSD - FIRENZE', timing: '10.22.01', score: '839,57', lane: nil, heat: nil,
        heat_rank: nil, badge_code: '749003', status_text: nil
      )
      laps = tsv_laps(mencherini)
      expect(laps.size).to eq(15)
      expect(laps.first(2)).to eq([[50, '00.35.21', '35,21', true], [100, '01.12.70', '37,49', true]])
      expect(laps.last).to eq([750, '09.44.38', '39,52', true])
      expect(laps.map(&:last)).to all(be(true))
      expect(mencherini.words.map(&:text)).to include('-800m10.22.01(37,63)', 'TOS')
      expect(mencherini.flags).to be_empty
    end

    it 'keeps junk deltas as printed, unsolved and flagged, and never changes a cumulative time' do
      pancanti = tsv_result(document, 'PANCANTI VITTORIA')
      laps = tsv_laps(pancanti)
      expect(laps[0..2]).to eq([[50, '00.33.56', '33,56', true], [100, '01.14.40', '74,40', false], [150, '01.56.30', '116,30', false]])
      expect(laps[9]).to eq([500, '06.55.26', '42,80', true])
      expect(pancanti.flags.map(&:code)).to eq([:lap_mismatch] * 8)
      expect(pancanti.flags.first.message).to eq("delta 74,40 does not add up for 100 m (expected 0'40.84)")
    end

    it 'flags the laps the PDF does not print' do
      martinello = tsv_result(document, 'MARTINELLO MATILDE')
      expect(tsv_laps(martinello).map(&:first)).to eq([50, 100, 200, 250, 300, 350, 400, 500, 550, 600, 650, 700])
      expect(martinello.flags.map(&:message)).to eq(['no lap time printed for 150, 450, 750 m'])
    end

    it 'writes the FIN code as source_badge and the laps with their cumulative times' do
      row = tsv_lt4(document)['events'].first['results'].first
      expect(row.slice('swimmer', 'category', 'timing', 'standard_points', 'source_badge')).to eq(
        'swimmer' => 'F|MENCHERINI|BEATRICE|2007|H. SPORT SSD - FIRENZE', 'category' => 'M20', 'timing' => "10'22.01",
        'standard_points' => 839.57, 'source_badge' => '749003'
      )
      expect(row['laps'].first).to eq('distance' => '50m', 'timing' => '35.21', 'delta' => '35.21')
      expect(row['laps'].size).to eq(15)
    end
  end

  describe 'Firenze p1 + p2 (title, category heading and header printed again over a record broken by the page break)' do
    subject(:document) { tsv_document('firenze_p1', 'firenze_p2') }

    it 'goes on with the open record: one listing, its laps read from the next page' do
      expect(document.events.size).to eq(1)
      expect(tsv_results(document).size).to eq(rank_lines('firenze_p1') + rank_lines('firenze_p2'))
      expect(document.pages.map { |stat| [stat.words, stat.assigned_words, stat.anchors, stat.records] }).to eq([[310, 310, 8, 8], [328, 328, 9, 9]])
      cinelli = tsv_result(document, 'CINELLI DEBORA')
      expect([cinelli.page, cinelli.timing, cinelli.category]).to eq([1, '13.02.42', 'M 30'])
      expect(tsv_laps(cinelli).values_at(0, -1)).to eq([[50, '00.40.30', '40,30', true], [750, '12.14.45', '49,97', true]])
      expect(cinelli.words.map(&:page).uniq).to eq([1, 2])
      expect(document.flags).to be_empty
    end
  end

  describe 'Firenze p13 (a page read on its own; an nc row with the DSQ reason printed over the points)' do
    subject(:document) { tsv_document('firenze_p13') }

    it 'reads the event title (no meeting name on a middle page) and every record' do
      expect(document.meeting.name).to be_nil
      expect(document.events.map { |event| [event.length, event.stroke, event.gender] }).to eq([%w[50 FA M]])
      expect(document.pages.first.to_h).to include(words: 479, assigned_words: 479, anchors: 32, records: 32)
      expect(rank_lines('firenze_p13')).to eq(32)
    end

    it "turns 'nc' with a reason into a DSQ, the reason read from the text over the points and region" do
      saura = tsv_result(document, 'SAURA MARCO')
      expect(saura.to_h.slice(:rank, :status, :dsq_reason, :timing, :score, :category, :badge_code)).to eq(
        rank: nil, status: 'DSQ', dsq_reason: 'Nuotata Irregolare', timing: '00.47.32', score: nil, category: 'M 40', badge_code: '634911'
      )
      expect(saura.flags).to be_empty
      row = tsv_lt4(document)['events'].first['results'].find { |result| result['swimmer'].include?('SAURA') }
      expect(row.slice('disqualified', 'disqualification_notes', 'timing')).to eq(
        'disqualified' => true, 'disqualification_notes' => 'Nuotata Irregolare', 'timing' => '47.32'
      )
    end

    it 'keeps a score in brackets as printed' do
      expect(tsv_result(document, 'GONFIOTTI SIMONE').to_h.slice(:rank, :score, :timing)).to eq(rank: '7', score: '(600,78)', timing: '00.41.08')
    end
  end

  describe "Firenze p37 (an 'fc' row: out of race)" do
    subject(:document) { tsv_document('firenze_p37') }

    it 'reads the record with no rank and an out_of_race flag' do
      innocenti = tsv_result(document, 'INNOCENTI LEONARDO')
      expect(innocenti.to_h.slice(:rank, :status, :timing, :score, :category)).to eq(
        rank: nil, status: nil, timing: '00.32.61', score: '(795,15)', category: 'M 25'
      )
      expect(innocenti.flags.map { |flag| [flag.code, flag.message] }).to eq([[:out_of_race, 'out of race: fc']])
      expect(document.pages.first.to_h).to include(assigned_words: 486, anchors: 27, records: 27)
      expect(tsv_lt4(document)['events'].first['results'].find { |row| row['swimmer'].include?('INNOCENTI') }).to include('out_of_race' => true)
    end
  end

  describe 'Firenze p52 (team ranking table)' do
    subject(:document) { tsv_document('firenze_p52') }

    it 'reads the rows into the team rankings, not into an event' do
      expect(document.events).to be_empty
      expect(document.team_rankings.size).to eq(27)
      expect(document.team_rankings.first.to_h).to eq(rank: '1)', team: 'FIRENZE NUOTA MASTER', score: '75.057,25')
      expect(document.team_rankings.last.to_h).to eq(rank: '27)', team: 'MY SPORT SSD A R.L.', score: '3.544,50')
      expect(document.pages.first.to_h).to include(words: 349, assigned_words: 349, anchors: 27, records: 27)
      expect(document.flags).to be_empty
    end

    it 'writes teamRankings in the shape Import::TeamScoreExtractor reads' do
      rankings = tsv_lt4(document)['teamRankings']
      expect(rankings.first).to eq('pos' => 1, 'team' => 'FIRENZE NUOTA MASTER', 'overall_score' => '75.057,25')
      expect(PdfResults::Tokens.score(rankings.first['overall_score'])).to eq(75_057.25)
    end
  end
end

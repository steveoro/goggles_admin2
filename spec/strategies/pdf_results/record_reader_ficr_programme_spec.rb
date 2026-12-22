# frozen_string_literal: true

require 'rails_helper'

# FICR results of the 12° Trofeo Nuoto Master Canottieri Baldesio 2026 (Cremona, profile 'ficr' v7; swimmer names from
# FFaker, FIN codes random): the PDF prints, among the result pages, the programme of a session ("Programma
# Manifestazione": the start lists of the 100 m events, lane, code, name, nation, year, team and entry time). Before
# 0.20.45 its rows were read as results (the lane as the rank, the entry time as the time; its heat headings carry a
# running number, "15 Serie 02 Maschi", so no heat nor gender): 198 rows, a second result with the entry time for
# every swimmer of those events. 'skip_pages' reads the whole page as nothing.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  it 'reads a programme page as nothing and notes it' do
    document = tsv_document('ficr_programme_p90', profile: 'ficr')

    expect(document.profile_version).to eq(8)
    expect(tsv_results(document)).to be_empty
    page = document.pages.first.to_h
    expect(page).to include(page: 90, anchors: 0, records: 0)
    expect(page[:assigned_words]).to eq(page[:words])
    expect(document.flags.map { |flag| [flag.code, flag.page, flag.message] }).to eq([[:skipped, 90, 'page skipped: Programma Manifestazione']])
  end

  # (0.20.50, the outcome pinned in 0.20.52) the record left open by the page before a programme page is closed there:
  # page 6 cut after its last ranked row (rank 6) with that row's times taken off (its splits and its final time: a
  # record waiting for its time), the programme page, then a page printing that time alone at its top: the time is not
  # the row's (before 0.20.50, the record left open took it)
  it 'never gives the record left open before the programme page a line of the page after it', :aggregate_failures do
    rows_of = ->(name) { Rails.root.join("spec/fixtures/pdf_results/tsv/#{name}.tsv").read.lines(chomp: true).map { |line| line.split("\t", -1) } }
    header, *race = rows_of.call('ficr_baldesio26_p6')
    race = race.reject { |row| row[0] == '5' && row[7].to_f > 646 } # (the "Non Classificati" rows and the footer)
    times = race.select { |row| row[0] == '5' && row[7].to_f > 640 && PdfResults::Tokens.timing?(row[11]) } # (the splits, the time printed twice)
    final = times.max_by { |row| row[6].to_f }
    next_page = [race.find { |row| row[0] == '1' }, final].map { |row| row.dup.tap { |copy| copy[1] = '91' }.tap { |copy| copy[7] = '120.00' if copy[0] == '5' } }
    rows = [header] + (race - times) + rows_of.call('ficr_programme_p90').drop(1) + next_page
    document = described_class.call(PdfResults::Geometry::WordSource.parse_tsv(rows.map { |row| row.join("\t") }.join("\n")), profile: 'ficr')
    expect(tsv_results(document).last).to have_attributes(page: 6, rank: '6', timing: nil)
    expect(document.flags.map { |flag| [flag.code, flag.page] }).to include([:unknown_line, 91])
  end

  it 'reads the race page after it as usual' do
    document = tsv_document('ficr_programme_p90', 'indoor_p24', profile: 'ficr')

    expect(tsv_results(document).map(&:page)).to eq([24] * 4)
  end
end

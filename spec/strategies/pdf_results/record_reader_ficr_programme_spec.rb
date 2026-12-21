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

    expect(document.profile_version).to eq(7)
    expect(tsv_results(document)).to be_empty
    page = document.pages.first.to_h
    expect(page).to include(page: 90, anchors: 0, records: 0)
    expect(page[:assigned_words]).to eq(page[:words])
    expect(document.flags.map { |flag| [flag.code, flag.page, flag.message] }).to eq([[:skipped, 90, 'page skipped: Programma Manifestazione']])
  end

  # (0.20.50) the record left open by the race page before it is closed there: a line at the top of the page after the
  # programme never continues it
  it 'closes the record the page before left open' do
    open_after_skip = []
    allow(PdfResults::RecordReader::PageWalker).to receive(:close).and_wrap_original do |original, state|
      open_after_skip << state.record.present? if state.flags.any? { |flag| flag.code == :skipped }
      original.call(state)
    end
    document = tsv_document('ficr_baldesio26_p6', 'ficr_programme_p90', profile: 'ficr')
    expect(tsv_results(document).map(&:page).uniq).to eq([6])
    expect(open_after_skip).not_to include(true)
  end

  it 'reads the race page after it as usual' do
    document = tsv_document('ficr_programme_p90', 'indoor_p24', profile: 'ficr')

    expect(tsv_results(document).map(&:page)).to eq([24] * 4)
  end
end

# frozen_string_literal: true

require 'rails_helper'

# FICR results of the SWIMMICUP Merry X-Master 2026 (season 262, profile 'ficr' v9; a few lines of four pages, swimmer
# names from FFaker): a two-day meeting printing first the team ranking with every athlete's swims, then the race pages.
# Before 0.20.57:
# - the reason of a disqualification printed over two lines ("Arrivo Irregolare" / "Frazione Rana") lost its second line
#   to the team ("RARI NANTES CREMA Frazione Rana": a team of its own in Data-Fix);
# - the place and date line of a meeting of several days ("..., dal 19/12/2026 al 20/12/2026") was unknown on every
#   page, and went into the team of a relay with no swimmers printed last on the page before;
# - the relay rows of the ranking (their points glued to the time) and a team named "SA-FA 2000" at rank 25 were read
#   as event titles, which ended the skipping.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  describe 'a disqualification reason over two lines' do
    subject(:document) { tsv_document('ficr_merry26_p90') }

    it 'keeps both lines in the reason and the team as printed', :aggregate_failures do
      disqualified = tsv_results(document).select { |result| result.status == 'DSQ' }
      expect(disqualified.map { |result| [result.name, result.team, result.dsq_reason] })
        .to eq([['SEGONI GABRIELE', 'RARI NANTES CREMA', 'Arrivo Irregolare Frazione Rana'],
                ['ARRIGO FILIPPO', 'CANOTTIERI MILANO ASD', 'Virata Irregolare - Frazione Farfalla']])
      expect(document.flags.map(&:code)).not_to include(:spill)
    end

    it 'reads the rows around them as before' do
      others = tsv_results(document).reject { |result| result.status == 'DSQ' }
      expect(others.map { |result| [result.name, result.team, result.timing, result.dsq_reason] })
        .to eq([['RICCARDI STEFANO', 'NUOTATORI DEL CARROCCIO', '3:21.32', nil], ['LICASTRO CARLO', 'RARI NANTES CREMA', nil, nil],
                ['FUMANTI STEFANO', 'OASI BOSCHETTO ETS', '2:29.70', nil]])
    end
  end

  describe 'the place and date line of a meeting of several days' do
    subject(:document) { tsv_document('ficr_merry26_p93', 'ficr_merry26_p94') }

    it 'gives the place and the first day' do
      expect(document.meeting).to have_attributes(name: 'Swim Mi Cup X-Master 2026', place: 'Milano - Bocconi', date: '2026-12-19')
    end

    it 'is no part of the relay printed last on the page before', :aggregate_failures do
      expect(tsv_results(document).map { |result| [result.page, result.relay_name, result.team] })
        .to eq([[93, 'CANOTTIERI BALDESIO', 'CANOTTIERI BALDESIO'], [94, 'AQA SPORT CUSAGO SSD', 'AQA SPORT CUSAGO SSD']])
      expect(document.flags.map(&:code)).not_to include(:unknown_line)
    end
  end

  describe 'the team ranking with the swims of the athletes' do
    subject(:document) { tsv_document('ficr_merry26_p18', 'ficr_merry26_p90') }

    it 'is skipped to its end, relay rows and teams named like an event included', :aggregate_failures do
      page = document.pages.first
      expect(page).to have_attributes(page: 18, anchors: 0, records: 0, assigned_words: page.words)
      expect(document.flags.select { |flag| flag.page == 18 }.map { |flag| [flag.code, flag.message] }).to eq([[:skipped, 'Classifica per Società']])
    end

    it 'does not hide the results after it' do
      expect(tsv_results(document).map(&:page)).to eq([90] * 5)
    end
  end
end

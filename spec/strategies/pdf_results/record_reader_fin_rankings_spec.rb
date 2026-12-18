# frozen_string_literal: true

require 'rails_helper'

# FIN results of the 1° Trofeo Master Fin Plus Ostia (2026, profile 'fin' since v3; swimmer names from FFaker): after the last
# relay pages, the team ranking ("Classifica società": rank, FIN team code, team, individual and relay points, two pages)
# and the athletes' FINA points ranking ("Classifica punti FINA": rank, athlete, nation, year, team, event, time,
# points). Each table prints its own header, with POS, SOCIETA' and PUNTI the profile knows: before 0.20.19 every row
# of both tables was read as one more relay of the last event (the team code before the team name, the points or the
# event code after it). 'sections.skip' reads them as nothing, and the header of a skipped table (no timing column)
# no longer ends the skipping.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  subject(:document) { tsv_document('ostia_p61', 'ostia_p63', 'ostia_p64', 'ostia_p65') }

  let(:results) { tsv_results(document) }

  it 'reads the relays of the race page only' do
    expect(document.profile_id).to eq('fin')
    expect(document.profile_version).to eq(6)
    expect(document.events.map(&:title)).to eq(['4x50 m Stile Libero - ASSOLUTI MISTA'])
    expect(results.size).to eq(12)
    expect(results.map(&:page).uniq).to eq([61])
    expect(document.pages.map { |page| page.to_h.slice(:page, :anchors, :records) })
      .to eq([{ page: 61, anchors: 12, records: 12 }, { page: 63, anchors: 0, records: 0 },
              { page: 64, anchors: 0, records: 0 }, { page: 65, anchors: 0, records: 0 }])
  end

  it 'keeps the teams as printed (no team code before them, no points nor event after them)' do
    expect(results.map(&:team)).to all(satisfy { |team| team.present? && !team.match?(/\A\d+ |\(\d+\)| \d+(?:SL|DO|RA|FA|MI)\z/) })
  end

  it 'takes the lines of both tables as read, over their own headers and across the page break' do
    expect(document.pages.drop(1).map { |page| page.to_h.slice(:words, :assigned_words) })
      .to eq([{ words: 686, assigned_words: 686 }, { words: 44, assigned_words: 44 }, { words: 417, assigned_words: 417 }])
    skipped = document.flags.select { |flag| flag.code == :skipped }
    expect(skipped.map { |flag| [flag.page, flag.message] }).to eq([[63, 'Classifica società'], [65, 'Classifica punti FINA']])
    expect(document.flags.map(&:code)).not_to include(:unknown_line)
  end

  it 'stops skipping at the header of a results table (one with a timing column)' do
    document = tsv_document('ostia_p63', 'ostia_p62')

    expect(tsv_results(document).size).to eq(6)
    expect(tsv_results(document).map(&:page).uniq).to eq([62])
  end

  it 'skips the team ranking of the FIN regional layouts too' do
    pattern = PdfResults::ProfileRegistry.find('fin').sections.find { |rule| rule.kind == :skip }.pattern
    titles = ['Classifica società', 'Classifica punti FINA', "CLASSIFICA DI SOCIETA'", 'Risultati', 'MASTER 80X',
              'Classifica società completa', '4x50 m Stile Libero - ASSOLUTI MISTA']

    expect(titles.grep(pattern)).to eq(['Classifica società', 'Classifica punti FINA', "CLASSIFICA DI SOCIETA'"])
  end
end

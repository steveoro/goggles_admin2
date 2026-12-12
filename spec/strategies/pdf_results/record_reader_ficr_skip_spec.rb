# frozen_string_literal: true

require 'rails_helper'

# FICR results of the Campionato Indoor open (Noci, 2026, profile 'ficr' v2; swimmer names from FFaker): after the
# race pages, the athletes' points table ("Punteggio Master": athlete, category, year, nation, event, team, time,
# points) and the team ranking ("Classifica per Società"). The profile knows neither header, so before 0.20.13 the
# bands of the race page stayed in force and every row of both tables was read as one more result (year, nation and
# event glued to the team, team names read as swimmers). 'sections.skip' reads them as nothing.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  subject(:document) { tsv_document('indoor_p24', 'indoor_p25', 'indoor_p27') }

  let(:results) { tsv_results(document) }

  it 'reads the results of the race page only' do
    expect(document.profile_id).to eq('ficr')
    expect(document.profile_version).to eq(2)
    expect(results.size).to eq(4)
    expect(results.map(&:page).uniq).to eq([24])
    expect(document.pages.map { |page| page.to_h.slice(:page, :anchors, :records) })
      .to eq([{ page: 24, anchors: 4, records: 4 }, { page: 25, anchors: 0, records: 0 }, { page: 27, anchors: 0, records: 0 }])
  end

  it 'keeps the teams as printed (no year, nation or event glued to them; no team read as a swimmer)' do
    expect(results.map(&:team)).to all(satisfy { |team| team.present? && !team.match?(/\A\d{4} |1500m|\(\d{6}\)/) })
    expect(results.map(&:name)).to all(satisfy { |name| !name.match?(/\(\d{6}\)|SSD/) })
    expect(results.map(&:year)).to all(match(/\A\d{4}\z/))
  end

  it 'takes the lines of the skipped tables as read and notes each skipped heading' do
    expect(document.pages.last.to_h).to include(words: 126, assigned_words: 126)
    skipped = document.flags.select { |flag| flag.code == :skipped }
    expect(skipped.map { |flag| [flag.page, flag.message] }).to eq([[25, 'Punteggio Master'], [27, 'Classifica per Società']])
    expect(document.flags.select { |flag| flag.code == :unknown_line }.map(&:message)).not_to include(match(/\A\d+ /))
  end

  describe PdfResults::RecordReader::SkipRule do
    def line(text)
      words = text.split.each_with_index.map { |word, i| PdfResults::Geometry::Word.new(page: 1, left: i * 40.0, top: 100.0, width: 30.0, height: 8.0, text: word) }
      PdfResults::Geometry::Line.new(page: 1, words:)
    end

    def kind(type, section = nil)
      PdfResults::RecordReader::PagePlan::Kind.new(type:, rule: section && PdfResults::Profile::SectionRule.new(kind: section, pattern: nil), match: nil)
    end

    it 'skips a row naming its event when it prints a time, not an event title without one' do
      title = { length: 1500 }
      expect(described_class.skipped?(line('100 ROSSI Mario 1990 ITA 1500m Stile Libero 21:26.84'), nil) { title }).to be(true)
      expect(described_class.skipped?(line('1500m Stile Libero Master Misti'), nil) { title }).to be(false)
      expect(described_class.skipped?(line('SPORT PROJECT SSD 684896'), nil) { nil }).to be(true)
    end

    it 'keeps the header, ignored, meeting and place lines and the skip and ranking headings' do
      expect(%i[header ignore meeting place].map { |type| described_class.skipped?(line('x'), kind(type)) { nil } }).to all(be(false))
      expect(%i[skip ranking].map { |section| described_class.skipped?(line('x'), kind(:section, section)) { nil } }).to all(be(false))
      expect(%i[category heat unranked event].map { |section| described_class.skipped?(line('x'), kind(:section, section)) { nil } }).to all(be(true))
    end
  end

  it 'stops skipping at the next header block' do
    document = tsv_document('indoor_p25', 'indoor_p24')

    expect(tsv_results(document).size).to eq(4)
    expect(tsv_results(document).map(&:page).uniq).to eq([24])
  end
end

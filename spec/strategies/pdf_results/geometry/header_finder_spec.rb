# frozen_string_literal: true

require 'rails_helper'

# The header block rule of 0.20.11: a line made only of labels the block lacks joins it up to LABEL_LINE_GAP below;
# since 0.20.24 a line of lap labels too, under a header holding lap labels.
RSpec.describe PdfResults::Geometry::HeaderFinder, type: :strategy do
  # One line of words at +top+ (8 pt high): +cells+ = [[left, text], ...].
  def line(top, cells)
    words = cells.map { |left, text| PdfResults::Geometry::Word.new(page: 1, left: left.to_f, top: top.to_f, width: text.size * 5.0, height: 8.0, text:) }
    PdfResults::Geometry::Line.new(page: 1, words:)
  end

  it "joins a label printed alone farther under the header (FIN SOCIETA', 2.9 line heights)" do
    labels = { 'POS' => :rank, 'COGNOME E NOME' => :name, 'ANNO' => :year, "SOCIETA'" => :team, 'ARRIVO' => :timing }
    lines = [line(100, [[20, 'POS'], [60, 'COGNOME'], [100, 'E'], [110, 'NOME'], [200, 'ANNO'], [400, 'ARRIVO']]),
             line(123, [[60, "SOCIETA'"]])]

    header = described_class.new(labels:).call(lines).first

    expect(header.lines.size).to eq(2)
    expect(header.matches.map(&:field)).to include(:team)
  end

  # Niagara 1500 m: the lap labels run on under the header in two lines of their own, the second one 2.6 line heights
  # below the first (ColumnBands keeps them out of the columns: see its lap rows).
  it 'takes the lines of lap labels printed under the header of a Niagara 1500 m page, the farther one too' do
    labels = { 'Pos' => :rank, 'Cognome e nome' => :name, 'Anno' => :year, 'Naz' => :nation, 'Società' => :team, 'FINALE' => :timing,
               'Punti' => :score }
    lines = [line(100, [[50, 'Pos'], [90, 'Cognome'], [130, 'e'], [140, 'nome'], [250, 'Anno'], [300, '50m'], [350, '100m']]),
             line(112, [[90, 'Società'], [250, 'Naz']]),
             line(121, [[90, '400m'], [130, '450m'], [250, '500m'], [300, '550m'], [350, '600m']]),
             line(142, [[90, '950m'], [130, '1000m'], [250, '1050m'], [300, '1100m'], [350, '1150m'], [400, 'FINALE'], [450, 'Punti']])]

    header = described_class.new(labels:, lap_label: '^(?<len>\d{2,4})m$').call(lines).first

    expect(header.lines).to eq(lines)
    expect(header.matches.map(&:field)).to include(:timing, :score)
  end

  it 'leaves out a line of lap labels the header holds already (the next header printed close below)' do
    labels = { 'Pos' => :rank, 'Cognome e nome' => :name, 'FINALE' => :timing }
    lines = [line(100, [[50, 'Pos'], [90, 'Cognome'], [130, 'e'], [140, 'nome'], [300, '50m'], [350, '100m'], [400, 'FINALE']]),
             line(124, [[300, '50m'], [350, '100m']])]

    header = described_class.new(labels:, lap_label: '^(?<len>\d{2,4})m$').call(lines).first

    expect(header.lines).to eq(lines.first(1))
  end
end

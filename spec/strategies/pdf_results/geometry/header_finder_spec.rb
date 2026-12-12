# frozen_string_literal: true

require 'rails_helper'

# The header block rule of 0.20.11: a line made only of labels the block lacks joins it up to LABEL_LINE_GAP below.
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

  it 'leaves out the lap label rows printed under the header of a Niagara 1500 m page' do
    labels = { 'Pos' => :rank, 'Cognome e nome' => :name, 'Anno' => :year, 'Naz' => :nation, 'Società' => :team, 'FINALE' => :timing,
               'Punti' => :score }
    lines = [line(100, [[50, 'Pos'], [90, 'Cognome'], [130, 'e'], [140, 'nome'], [250, 'Anno'], [300, '50m'], [350, '100m']]),
             line(112, [[90, 'Società'], [250, 'Naz']]),
             line(136, [[300, '400m'], [350, '450m']]),
             line(160, [[300, '950m'], [350, '1000m'], [400, 'FINALE'], [450, 'Punti']])]

    header = described_class.new(labels:, lap_label: '^(?<len>\d{2,4})m$').call(lines).first

    expect(header.lines).to eq(lines.first(2))
    expect(header.matches.map(&:field)).not_to include(:timing)
  end
end

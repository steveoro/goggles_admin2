# frozen_string_literal: true

require 'rails_helper'

# PdfResults::RecordReader::LineCells and FieldSheet on the lines of a FIN riepilogo with BATT / CRS columns
# (fin_sicilia25_p75, record holders' names replaced with FFaker NameIT names): the words of a line sorted into the
# cells of its columns, then into the fields of a record (F2 review minor of 0.20.25: no unit spec of either).
RSpec.describe PdfResults::RecordReader::LineCells, type: :strategy do
  let(:profile) { PdfResults::ProfileRegistry.find('fin') }
  let(:lines) do
    tsv = Rails.root.join('spec/fixtures/pdf_results/tsv/fin_sicilia25_p75.tsv').read
    PdfResults::Geometry::LineBuilder.call(PdfResults::Geometry::WordSource.parse_tsv(tsv).flatten)
  end
  let(:bands) do
    header = PdfResults::Geometry::ColumnBands.detect_all(lines, labels: profile.labels, lap_label: profile.lap_label).first
    header.refine(lines[(lines.index(header.header_lines.last) + 1)..])
  end
  let(:fields) { described_class.fields_of(bands) }

  def line_starting(text) = lines.find { |line| line.text.start_with?(text) }

  def cells_of(text) = described_class.new(line_starting(text), bands:)

  def cell_texts(cells) = cells.cells.to_h { |cell| [fields[cell.column].first, cell.text] }

  it 'sorts a ranked row into the cells of its columns, the time in the timing band', :aggregate_failures do
    cells = cells_of('1 Sicilia Nuoto ssd')
    expect(cell_texts(cells)).to eq(rank: '1', relay_name: 'Sicilia Nuoto ssd', nation_or_category: '80X', team: 'Sicilia Nuoto',
                                    heat: '1', lane: '3', heat_rank: '3..', score: '861.61')
    expect(cells.timing.map(&:text)).to eq(["2'05.59"])
    expect(cells.unused + cells.leading).to be_empty
  end

  it 'keeps the number left of every text column of an unranked row as a leading word, the status in the timing band', :aggregate_failures do
    cells = cells_of('1 Idra Nuoto e Fitness ssd 120')
    expect(cell_texts(cells)).not_to have_key(:rank)
    expect(cells.leading.map(&:text)).to eq(['1'])
    expect(cells.timing.map(&:text)).to eq(['SQ'])
    expect(cells.unused.map(&:text)).to eq(['.'])
  end

  describe 'the FieldSheet of the cells' do
    subject(:sheet) { PdfResults::RecordReader::FieldSheet.new(append: true) }

    it 'gives the text of each field of the cells added', :aggregate_failures do
      sheet.add_line(cells_of('2 Idra Nuoto e Fitness ssd 80X'))
      expect(%i[rank relay_name team heat lane heat_rank score].map { |field| sheet[field] })
        .to eq(['2', 'Idra Nuoto e Fitness ssd', 'Idra Nuoto e Fitness', '2', '2', '3..', '761.77'])
      expect(sheet.key?(:rank)).to be(true)
      expect(sheet[:timing]).to be_nil
    end

    it 'sets a field from words and moves a value to another field', :aggregate_failures do
      leading = cells_of('1 Idra Nuoto e Fitness ssd 120').leading
      sheet.set(:rank, leading)
      sheet.move(:rank, :heat_rank)
      expect([sheet[:rank], sheet[:heat_rank]]).to eq([nil, '1'])
    end
  end
end

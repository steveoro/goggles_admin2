# frozen_string_literal: true

require 'rails_helper'

# P11b: Extraction#detected_profile_id, the read-only profile detection asked by SeasonBoard::PdfExtractPlanner before
# an automatic extraction. The words come from the TSV fixtures (Geometry::WordSource stubbed: no pdftotext); nothing
# is written anywhere.
RSpec.describe PdfResults::Extraction, type: :strategy do
  let(:data_root) { Dir.mktmpdir('pdf-detect-spec-') }
  let(:fixtures_dir) { Rails.root.join('spec/fixtures/pdf_results/tsv') }
  let(:pdf_path) { File.join(data_root, 'pdfs', '242', '2025-03-15-ZZ_Trofeo_di_Prova-res.pdf') }

  before(:each) do
    FileUtils.mkdir_p(File.dirname(pdf_path))
    File.binwrite(pdf_path, '%PDF-1.4 fake')
  end

  after(:each) { FileUtils.rm_rf(data_root) }

  def stub_words(*fixtures)
    allow(PdfResults::Geometry::WordSource).to receive(:call) do |_path, **_range|
      fixtures.flat_map { |name| PdfResults::Geometry::WordSource.parse_tsv(File.read(fixtures_dir.join("#{name}.tsv"))) }
    end
  end

  def written_files = Dir.glob(File.join(data_root, '**', '*')).select { |path| File.file?(path) }

  it 'answers the id of the profile the extraction would detect, reading every page, and writes nothing' do
    stub_words('calvino_p1')
    expect(described_class.new(pdf_path:).detected_profile_id).to eq('fin')
    expect(PdfResults::Geometry::WordSource).to have_received(:call).with(pdf_path)
    expect(written_files).to eq([pdf_path])
  end

  it 'answers nil when no profile reads the PDF' do
    stub_words('deakker_p1')
    expect(described_class.new(pdf_path:).detected_profile_id).to be_nil
  end

  it 'raises the WordSource error when the PDF cannot be read' do
    allow(PdfResults::Geometry::WordSource).to receive(:call).and_raise(PdfResults::Geometry::WordSource::Error, 'pdftotext failed')
    expect { described_class.new(pdf_path:).detected_profile_id }.to raise_error(PdfResults::Geometry::WordSource::Error)
  end
end

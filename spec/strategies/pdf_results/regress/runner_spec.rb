# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# The words come from a TSV fixture (Geometry::WordSource stubbed: no pdftotext); the PDFs are fakes in a temporary
# data root, never in crawler/data.
RSpec.describe PdfResults::Regress::Runner, type: :strategy do
  let(:data_root) { Dir.mktmpdir('pdf-regress-runner-') }
  let(:runner) { described_class.new(seasons: [242], data_root:) }
  let(:fixtures_dir) { Rails.root.join('spec/fixtures/pdf_results/tsv') }

  before(:each) do
    allow(PdfResults::Geometry::WordSource).to receive(:call) do |_path, **_range|
      PdfResults::Geometry::WordSource.parse_tsv(File.read(fixtures_dir.join('calvino_p1.tsv')))
    end
  end

  after(:each) { FileUtils.rm_rf(data_root) }

  def write_pdf(relative)
    path = File.join(data_root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, "%PDF-1.4 fake #{relative}")
    path
  end

  it 'reads the PDFs of pdfs/ and pdfs.done/ by name, writing nothing under the data root', :aggregate_failures do
    write_pdf('pdfs/242/2025-03-16-B-res.pdf')
    write_pdf('pdfs.done/242/2025-03-15-A-res.pdf')
    write_pdf('pdfs/242/downloads.json')
    before = Dir.glob("#{data_root}/**/*")
    seen = []
    summaries = runner.summaries(242) { |name, summary| seen << [name, summary['status']] }
    expect(summaries.keys).to eq(%w[2025-03-15-A-res.pdf 2025-03-16-B-res.pdf])
    expect(summaries.values).to all(include('status' => 'ok', 'profile' => 'fin', 'rows' => be_present))
    expect(seen).to eq([%w[2025-03-15-A-res.pdf ok], %w[2025-03-16-B-res.pdf ok]])
    expect(Dir.glob("#{data_root}/**/*")).to eq(before)
  end

  it 'reads a name present in both folders once, from pdfs/, and notes it' do
    write_pdf('pdfs/242/2025-03-15-A-res.pdf')
    write_pdf('pdfs.done/242/2025-03-15-A-res.pdf')
    expect(runner.pdfs(242).map { |path| path.to_s.delete_prefix("#{data_root}/") }).to eq(['pdfs/242/2025-03-15-A-res.pdf'])
    expect(runner.summaries(242).keys).to eq(['2025-03-15-A-res.pdf'])
    expect(runner.notes).to eq(['242: 2025-03-15-A-res.pdf is in pdfs/ and pdfs.done/: read from pdfs/'])
  end

  it 'reads only the PDFs whose name contains only=' do
    write_pdf('pdfs/242/2025-03-15-A-res.pdf')
    write_pdf('pdfs.done/242/2025-03-16-B-res.pdf')
    only = described_class.new(seasons: [242], data_root:, only: 'B-res')
    expect(only.summaries(242).keys).to eq(['2025-03-16-B-res.pdf'])
  end

  it 'gives an empty season when it has no PDF folder' do
    expect(runner.summaries(242)).to eq({})
  end
end

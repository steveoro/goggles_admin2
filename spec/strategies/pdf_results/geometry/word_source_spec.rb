# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe PdfResults::Geometry::WordSource, type: :strategy do
  let(:fixtures_dir) { Rails.root.join('spec/fixtures/pdf_results/tsv') }

  def fixture(name) = File.read(fixtures_dir.join("#{name}.tsv"))

  # A two-page PDF written by hand (Helvetica 10pt): "POS 1 ROSSI" on page 1, "Page two" on page 2.
  def write_pdf(path)
    contents = ['BT /F1 10 Tf 50 800 Td (POS 1 ROSSI) Tj ET', 'BT /F1 10 Tf 50 800 Td (Page two) Tj ET']
    objects = [
      '<< /Type /Catalog /Pages 2 0 R >>',
      '<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 7 0 R >> >> >>',
      "<< /Length #{contents[0].bytesize} >>\nstream\n#{contents[0]}\nendstream",
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 6 0 R /Resources << /Font << /F1 7 0 R >> >> >>',
      "<< /Length #{contents[1].bytesize} >>\nstream\n#{contents[1]}\nendstream",
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'
    ]
    pdf = +"%PDF-1.4\n"
    offsets = objects.each_with_index.map do |body, index|
      offset = pdf.bytesize
      pdf << "#{index + 1} 0 obj\n#{body}\nendobj\n"
      offset
    end
    xref = pdf.bytesize
    pdf << "xref\n0 #{objects.size + 1}\n0000000000 65535 f \n#{offsets.map { |offset| format("%010d 00000 n \n", offset) }.join}"
    pdf << "trailer\n<< /Size #{objects.size + 1} /Root 1 0 R >>\nstartxref\n#{xref}\n%%EOF\n"
    File.binwrite(path, pdf)
  end

  describe '.parse_tsv' do
    it 'returns one array of Words per page, with the page number and Float coordinates' do
      pages = described_class.parse_tsv(fixture('calvino_p7'))
      expect(pages.size).to eq(1)
      expect(pages.first.size).to eq(200)
      expect(pages.first).to all(be_a(PdfResults::Geometry::Word))
      expect(pages.first.map(&:page).uniq).to eq([7])
      expect(pages.first.first).to have_attributes(text: 'XVII', left: 222.0, top: 38.2, width: 25.26, height: 15.34)
    end

    it 'keeps only the level-5 rows, skipping the ###PAGE###, ###FLOW### and ###LINE### markers' do
      words = described_class.parse_tsv(fixture('calvino_p1')).flatten
      level5 = fixture('calvino_p1').lines.count { |row| row.start_with?("5\t") }
      expect(words.size).to eq(level5)
      expect(words.map(&:text)).not_to include(a_string_starting_with('###'))
    end

    it 'keeps literal quotes in the text (no CSV parsing)' do
      texts = described_class.parse_tsv(fixture('firenze_p1')).flatten.map(&:text)
      expect(texts.first(4)).to eq(['Software', '--', '"DBMEETING"', '--'])
    end

    it 'gives an empty array for a page with no words' do
      tsv = [
        "level\tpage_num\tpar_num\tblock_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext",
        "1\t1\t0\t0\t0\t0\t0.0\t0.0\t595.0\t842.0\t-1\t###PAGE###",
        "5\t1\t0\t0\t0\t0\t10.00\t20.00\t30.00\t8.00\t100\tWORD",
        "1\t2\t0\t0\t0\t0\t0.0\t0.0\t595.0\t842.0\t-1\t###PAGE###"
      ].join("\n")
      pages = described_class.parse_tsv(tsv)
      expect(pages.map(&:size)).to eq([1, 0])
    end

    context 'with Niagara rotated margin text (Belluno p1)' do
      let(:kept) { described_class.parse_tsv(fixture('belluno_p1')).flatten }
      let(:all_words) { described_class.parse_tsv(fixture('belluno_p1'), keep_rotated: true).flatten }

      it 'drops the whole vertical line "Generato da NIAGARA by Siteland (www.siteland.it)", short words included' do
        dropped = all_words - kept
        expect(dropped.map(&:text)).to contain_exactly('Generato', 'da', 'NIAGARA', 'by', 'Siteland', '(www.siteland.it)')
        expect(dropped.map(&:left).uniq).to eq([21.2])
        expect(kept.size).to eq(713)
      end

      it 'keeps the single-digit ranks of the left column and the dashes' do
        ranks = kept.select { |word| (word.left - 31.19).abs < 0.01 && word.text.match?(/\A\d\z/) }
        expect(ranks.map(&:text)).to eq(%w[1 2 3 4 5 6 7 8 9])
        expect(kept.map(&:text)).to include('-')
      end
    end
  end

  describe '.call' do
    let(:status) { instance_double(Process::Status, success?: true, exitstatus: 0) }

    let(:dir) { Dir.mktmpdir }

    after(:each) { FileUtils.remove_entry(dir) }

    it 'pipes pdftotext -tsv on the page range, with array arguments and an absolute path' do
      pdf = File.join(dir, '-dash 17°_Memorial.pdf')
      File.write(pdf, 'stub')
      allow(Open3).to receive(:capture3).and_return([fixture('calvino_p7'), '', status])

      pages = Dir.chdir(dir) { described_class.call('-dash 17°_Memorial.pdf', first_page: 7, last_page: 7) }

      expect(Open3).to have_received(:capture3).with('pdftotext', '-tsv', '-f', '7', '-l', '7', File.realpath(pdf), '-')
      expect(pages.first.size).to eq(200)
    end

    it 'raises WordSource::Error when the PDF does not exist' do
      expect { described_class.call(File.join(dir, 'missing.pdf')) }.to raise_error(described_class::Error, /PDF not found/)
    end

    it 'raises WordSource::Error when pdftotext is not installed' do
      pdf = File.join(dir, 'a.pdf')
      File.write(pdf, 'stub')
      allow(Open3).to receive(:capture3).and_raise(Errno::ENOENT, 'pdftotext')
      expect { described_class.call(pdf) }.to raise_error(described_class::Error, /not available/)
    end

    it 'raises WordSource::Error when pdftotext fails' do
      pdf = File.join(dir, 'a.pdf')
      File.write(pdf, 'stub')
      failed = instance_double(Process::Status, success?: false, exitstatus: 1)
      allow(Open3).to receive(:capture3).and_return(['', "Syntax Error: Couldn't read xref table\n", failed])
      expect { described_class.call(pdf) }.to raise_error(described_class::Error, /failed \(exit 1\).*xref table/)
    end

    it 'reads a real PDF page by page (when pdftotext is installed)' do
      skip('pdftotext not installed') unless system('pdftotext -v', out: File::NULL, err: File::NULL)
      pdf = File.join(dir, 'two pages.pdf')
      write_pdf(pdf)

      pages = described_class.call(pdf)
      expect(pages.map { |words| words.map(&:text) }).to eq([%w[POS 1 ROSSI], %w[Page two]])
      expect(pages.first.first).to have_attributes(page: 1, left: be_within(0.5).of(50.0))
      expect(described_class.call(pdf, first_page: 2, last_page: 2).map { |words| words.map(&:page).uniq }).to eq([[2]])
    end
  end
end

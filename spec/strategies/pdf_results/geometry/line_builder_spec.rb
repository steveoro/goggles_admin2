# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Geometry::LineBuilder, type: :strategy do
  let(:fixtures_dir) { Rails.root.join('spec/fixtures/pdf_results/tsv') }

  def words_of(name) = PdfResults::Geometry::WordSource.parse_tsv(File.read(fixtures_dir.join("#{name}.tsv"))).flatten

  def lines_of(name) = described_class.call(words_of(name))

  describe '.call' do
    {
      'calvino_p1' => 60, 'calvino_p7' => 37, 'firenze_p1' => 46, 'belluno_p1' => 64, 'belluno_p15' => 55,
      'belluno_p32' => 62, 'lazio_p1' => 56, 'lazio_p6' => 57, 'verolanuova_p3' => 60
    }.each do |name, count|
      context "with #{name}" do
        let(:lines) { lines_of(name) }

        it "gives #{count} visual lines, top to bottom, each with its words sorted by left" do
          expect(lines.size).to eq(count)
          expect(lines.map(&:center_y)).to eq(lines.map(&:center_y).sort)
          expect(lines).to all(satisfy { |line| line.words.map(&:left) == line.words.map(&:left).sort })
          expect(lines.sum { |line| line.words.size }).to eq(words_of(name).size)
        end

        it 'keeps the centres of a row within 1.6pt, the rows at least 7.8pt apart' do
          expect(lines.map { |line| line.words.map(&:center_y).minmax.then { |low, high| high - low } }.max).to be <= 1.65
          expect(lines.each_cons(2).map { |above, below| below.center_y - above.center_y }.min).to be >= 7.8
        end
      end
    end

    it 'restores the reading order of the FICR column-flow TSV (Verolanuova p3)' do
      tsv_order = words_of('verolanuova_p3').map(&:text)
      expect(tsv_order.index('2')).to be < tsv_order.index('BERNARDI') # the ranks come first in the TSV

      texts = lines_of('verolanuova_p3').map(&:text)
      expect(texts[4..7]).to eq(['Pos Nominativo Crs Naz 50 m Arrivo Pt', '. Cat', 'Società Anno FINA Pt', 'S.C.'])
      expect(texts[9..10]).to eq(['1 BERNARDI ELEONORA 1 ITA 37.80 37.80', 'CANOTTIERI BALDESIO 1980 709,78'])
      expect(texts[18..21]).to eq(['3 GIRELLI MARCO 4 ITA 28.97 28.97', 'G.A.M. TEAM SSD - 1979 811,87', 'BRESCIA',
                                   '4 FEDERICI ANDREA 2 ITA 33.64 33.64'])
    end

    it 'restores the rows of the FIN heat sheet, whose TSV puts the laps before the event title (Calvino p1)' do
      tsv_order = words_of('calvino_p1').map(&:text)
      expect(tsv_order.index("1'08.08")).to be < tsv_order.index('Stile')

      texts = lines_of('calvino_p1').map(&:text)
      expect(texts[3]).to eq("POS CR COGNOME E NOME ANNO NAZ SOCIETA' 100 m 200 m 300 m ARRIVO Record")
      expect(texts[4]).to eq('400 m Stile Libero - Master Mixed')
      expect(texts[6]).to eq("1 3 GUARDASCIONE Vincenzo 2005 20M C.S.Portici asd 1'08.08 2'20.38 3'32.95 4'43.38")
      expect(texts[7]).to eq("1'12.30 1'12.57 1'10.43")
    end

    it 'keeps two words with overlapping boxes as two words of the same line (Belluno p1)' do
      line = lines_of('belluno_p1')[29]
      expect(line.text).to start_with('11 GAGNO LAURENCE PATRICK 1966 35.39')
      patrick, year = line.words.values_at(3, 4)
      expect(patrick.right).to be > year.left
    end

    it 'no longer merges the rotated margin words into the data rows (Belluno p1)' do
      texts = lines_of('belluno_p1').map(&:text)
      expect(texts[60]).to eq('SPORTIVAMENTE BELLUNO SSD ITA 50.43 52.98 51.25 53.39 54.44 44.43 42.41')
      expect(texts[62]).to eq('ONDABLU SSD ITA 50.80 56.48 55.20 53.69 54.54 43.10 39.75')
      expect(texts.join(' ')).not_to include('NIAGARA')
    end

    it 'groups the words of several pages page by page' do
      words = words_of('calvino_p7') + words_of('lazio_p6')
      lines = described_class.call(words.shuffle(random: Random.new(42)))
      expect(lines.map(&:page).chunk_while { |a, b| a == b }.map(&:first)).to eq([6, 7])
      expect(lines.size).to eq(57 + 37)
    end

    it 'returns no line for no word' do
      expect(described_class.call([])).to eq([])
    end
  end
end

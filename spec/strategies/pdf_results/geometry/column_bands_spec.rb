# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Geometry::ColumnBands, type: :strategy do
  # Label sets shaped like the profiles (string keys and values, as YAML gives them).
  let(:fin_labels) do
    {
      'POS' => { 'field' => 'rank' }, 'POS#2' => { 'field' => 'heat_rank' }, 'CR' => { 'field' => 'lane' }, 'CRS' => { 'field' => 'lane' },
      'BATT' => { 'field' => 'heat' }, 'COGNOME E NOME' => { 'field' => 'name' }, 'STAFFETTA' => { 'field' => 'relay_name' },
      'ANNO' => { 'field' => 'year' }, 'NAZ' => { 'field' => 'nation_or_category' }, "SOCIETA'" => { 'field' => 'team' },
      'ARRIVO' => { 'field' => 'timing', 'align' => 'right' }, 'PUNTI' => { 'field' => 'score' }, 'Record' => { 'field' => 'ignore' }
    }
  end
  let(:fin_lap) { /^(?<len>\d{2,4}) ?m$/ }
  let(:dbmeeting_labels) do
    { 'Cl.' => :rank, 'Codice' => :badge_code, 'Atleta' => :name, 'Anno' => :year, 'Società' => :team, 'Tempo' => :timing, 'P.Tab' => :score, 'Reg.' => :ignore }
  end
  let(:niagara_labels) do
    { 'Pos' => { field: :rank }, 'Cognome e nome' => { field: :name }, 'Anno' => { field: :year }, 'Naz' => { field: :nation },
      'Società' => { field: :team }, 'FINALE' => { field: :timing }, 'Punti' => { field: :score } }
  end
  let(:niagara_lap) { '^(?<len>\d{2,4})m$' }
  let(:ficr_labels) do
    { 'Pos.' => :rank, 'Nominativo' => :name, 'Crs' => :lane, 'Naz' => :nation, 'Società' => :team, 'Anno' => :year, 'Arrivo' => :timing,
      'FINA' => :score, 'Pt Cat' => :ignore, 'Pt S.C.' => :ignore }
  end

  def lines_of(name)
    tsv = Rails.root.join('spec/fixtures/pdf_results/tsv', "#{name}.tsv").read
    PdfResults::Geometry::LineBuilder.call(PdfResults::Geometry::WordSource.parse_tsv(tsv).flatten)
  end

  # The first header of the page refined from the lines below it, up to the next header.
  def refined(lines, labels, lap = nil)
    headers = described_class.detect_all(lines, labels:, lap_label: lap)
    first = lines.index(headers.first.header_lines.last) + 1
    last = headers[1] ? lines.index(headers[1].header_lines.first) : lines.size
    headers.first.refine(lines[first...last])
  end

  # Checks the bands: [key, field, left, right, align] each, edges within 0.15pt.
  def expect_bands(column_bands, expected)
    bands = column_bands.bands
    expect(bands.map { |band| [band.key, band.field, band.align] }).to eq(expected.map { |key, field, _left, _right, align| [key, field, align] })
    bands.zip(expected).each do |band, (_key, _field, left, right)|
      expect([band.left, band.right]).to match([be_within(0.15).of(left), be_within(0.15).of(right)])
    end
  end

  def texts(cells) = cells.reject { |_band, words| words.empty? }.to_h { |band, words| [band.key, words.map(&:text).join(' ')] }

  describe 'FIN heat sheet, 400m (Calvino p1)' do
    let(:lines) { lines_of('calvino_p1') }
    let(:seeded) { described_class.detect(lines, labels: fin_labels, lap_label: fin_lap) }
    let(:bands) { refined(lines, fin_labels, fin_lap) }

    it 'finds the header row and seeds each band from its label' do
      expect(seeded.header_lines.map(&:text)).to eq(["POS CR COGNOME E NOME ANNO NAZ SOCIETA' 100 m 200 m 300 m ARRIVO Record"])
      expect_bands(seeded, [
                     ['POS', :rank, 18.0, 33.3, nil], ['CR', :lane, 37.4, 47.9, nil], ['COGNOME E NOME', :name, 52.0, 124.8, nil],
                     ['ANNO', :year, 187.0, 207.8, nil], ['NAZ', :nation_or_category, 211.9, 226.3, nil], ["SOCIETA'", :team, 234.6, 267.7, nil],
                     ['100 m', :lap, 408.0, 431.4, nil], ['200 m', :lap, 446.9, 470.4, nil], ['300 m', :lap, 485.9, 509.4, nil],
                     ['ARRIVO', :timing, 520.5, 548.2, :right], ['Record', :ignore, 552.5, 575.7, nil]
                   ])
    end

    it 'refines the bands from the data rows: alignment from the steadier edge, text bands up to the next band' do
      expect_bands(bands, [
                     ['POS', :rank, 26.5, 31.1, nil], ['CR', :lane, 39.5, 44.0, nil], ['COGNOME E NOME', :name, 48.4, 188.0, :left],
                     ['ANNO', :year, 188.0, 204.3, nil], ['NAZ', :nation_or_category, 213.0, 227.2, nil], ["SOCIETA'", :team, 234.6, 403.0, :left],
                     ['100 m', :lap, 403.0, 429.6, nil], ['200 m', :lap, 442.0, 468.6, nil], ['300 m', :lap, 481.0, 507.5, nil],
                     ['ARRIVO', :timing, 525.4, 551.1, :right], ['Record', :ignore, 552.5, 575.7, nil]
                   ])
    end

    it 'gives one lap band per lap label, with its length' do
      laps = bands.bands.select(&:lap?)
      expect(laps.map { |band| [band.key, band.field, band.lap_length] }).to eq([['100 m', :lap, 100], ['200 m', :lap, 200], ['300 m', :lap, 300]])
      expect(bands.bands.reject(&:lap?).map(&:lap_length).uniq).to eq([nil])
    end

    it 'assigns the words of a result row and of its delta row' do
      expect(texts(bands.assign(lines[6]))).to eq(
        'POS' => '1', 'CR' => '3', 'COGNOME E NOME' => 'GUARDASCIONE Vincenzo', 'ANNO' => '2005', 'NAZ' => '20M',
        "SOCIETA'" => 'C.S.Portici asd', '100 m' => "1'08.08", '200 m' => "2'20.38", '300 m' => "3'32.95", 'ARRIVO' => "4'43.38"
      )
      expect(texts(bands.assign(lines[7]))).to eq('200 m' => "1'12.30", '300 m' => "1'12.57", 'ARRIVO' => "1'10.43")
    end

    it 'keeps the alignment the profile gives (ARRIVO values have a fixed width: the data alone cannot tell)' do
      unforced = fin_labels.merge('ARRIVO' => { 'field' => 'timing' })
      expect(refined(lines, unforced, fin_lap).bands.find { |band| band.key == 'ARRIVO' }.align).to be_nil
    end

    it 'returns every band from #assign, empty ones included, left to right' do
      cells = bands.assign(lines[7])
      expect(cells.keys).to eq(bands.bands)
      expect(cells.values.count(&:empty?)).to eq(8)
    end

    it 'returns itself when there is no data row to refine from' do
      expect(seeded.refine([])).to equal(seeded)
      expect(seeded.refine(seeded.header_lines)).to equal(seeded)
    end
  end

  describe 'FIN relay page, two header lines (Calvino p7)' do
    let(:lines) { lines_of('calvino_p7') }
    let(:bands) { refined(lines, fin_labels, fin_lap) }

    it 'stacks the labels of the second header line under the ones they overlap' do
      expect(bands.header_lines.map(&:text)).to eq(["POS CR STAFFETTA NAZ SOCIETA' ARRIVO", 'COGNOME E NOME ANNO NAZ 100 m Totale'])
      expect_bands(bands, [
                     ['POS', :rank, 26.5, 31.1, nil], ['CR', :lane, 43.8, 48.4, nil], ['STAFFETTA', :relay_name, 52.7, 182.7, :left],
                     ['ANNO', :year, 182.7, 203.5, nil], ['NAZ', :nation_or_category, 208.7, 222.3, nil], ["SOCIETA'", :team, 256.3, 459.9, :left],
                     ['100 m', :lap, 459.9, 483.3, nil], ['ARRIVO', :timing, 529.7, 555.4, :right]
                   ])
      staffetta, naz = bands.bands.values_at(2, 4)
      expect(bands.stack(staffetta).map { |band| [band.key, band.field] }).to eq([['STAFFETTA', :relay_name], ['COGNOME E NOME', :name]])
      expect(bands.stack(naz).map(&:key)).to eq(%w[NAZ NAZ#2])
      expect(bands.stack(naz).map { |band| [band.left, band.right] }.uniq.size).to eq(1)
      expect(bands.label_bands.size).to eq(10)
    end

    it 'puts the relay row and the swimmer rows in the same columns' do
      expect(texts(bands.assign(lines[7]))).to eq('POS' => '1', 'CR' => '3', 'STAFFETTA' => 'Poseidon 2.0 ssd', 'NAZ' => '100',
                                                  "SOCIETA'" => 'Poseidon 2.0 ssd', 'ARRIVO' => "2'07.87")
      expect(texts(bands.assign(lines[8]))).to eq('STAFFETTA' => 'MOLINARO Carlo', 'ANNO' => '1994', 'NAZ' => '30M')
      expect(texts(bands.assign(lines[28]))).to eq('STAFFETTA' => "1° Cambio anticipato (2'02.76)")
    end
  end

  describe 'FIN riepilogo (Lazio)' do
    it 'keys a repeated label by occurrence and applies the per-occurrence override (p1)' do
      lines = lines_of('lazio_p1')
      bands = refined(lines, fin_labels, fin_lap)
      expect_bands(bands, [
                     ['POS', :rank, 26.4, 30.9, nil], ['COGNOME E NOME', :name, 52.7, 195.6, :left], ['NAZ', :nation_or_category, 195.6, 207.0, nil],
                     ['ANNO', :year, 218.2, 234.4, nil], ["SOCIETA'", :team, 251.9, 412.3, :left], ['BATT', :heat, 412.3, 416.4, :right],
                     ['CRS', :lane, 433.9, 438.0, nil], ['POS#2', :heat_rank, 453.5, 461.6, nil], ['ARRIVO', :timing, 503.4, 534.8, :right],
                     ['PUNTI', :score, 542.9, 567.8, nil]
                   ])
      expect(texts(bands.assign(lines[6]))).to include("SOCIETA'" => 'Villa Aurelia SC', 'POS' => '1', 'POS#2' => '3..')
    end

    context 'with a two-row header over three-line records (p6)' do
      let(:lines) { lines_of('lazio_p6') }
      let(:bands) { refined(lines, fin_labels, fin_lap) }

      it 'stacks SOCIETA\' under COGNOME E NOME and ANNO under NAZ; bands with no value on the rank rows keep their seed' do
        expect(bands.header_lines.map(&:text)).to eq(['POS COGNOME E NOME NAZ ARRIVO PUNTI', "SOCIETA' ANNO"])
        expect_bands(bands, [
                       ['POS', :rank, 26.5, 31.1, nil], ['COGNOME E NOME', :name, 52.7, 187.0, :left], ['NAZ', :nation_or_category, 187.0, 198.3, nil],
                       ['ARRIVO', :timing, 520.5, 548.2, :right], ['PUNTI', :score, 552.5, 574.1, nil]
                     ])
        expect(bands.bands.map { |band| bands.stack(band).map(&:key) }).to eq([['POS'], ['COGNOME E NOME', "SOCIETA'"], %w[NAZ ANNO], ['ARRIVO'], ['PUNTI']])
      end

      it 'assigns the team row and the time row of a record' do
        expect(texts(bands.assign(lines[3]))).to eq('POS' => '1', 'COGNOME E NOME' => "CALO' Manuel", 'NAZ' => 'ITA')
        expect(texts(bands.assign(lines[4]))).to eq('COGNOME E NOME' => 'Nautilus ssd', 'NAZ' => '1994')
        expect(texts(bands.assign(lines[5]))).to eq('ARRIVO' => "24'09.60", 'PUNTI' => '681.92')
      end
    end
  end

  describe 'DBMEETING (Firenze p1)' do
    let(:lines) { lines_of('firenze_p1') }

    it 'finds the header repeated for each category, always at the same x' do
      headers = described_class.detect_all(lines, labels: dbmeeting_labels)
      expect(headers.size).to eq(3)
      expect(headers.map { |header| header.header_lines.map(&:text) }.uniq).to eq([['Cl. Codice Atleta Anno Società Tempo P.Tab Reg.']])
      expect(headers.map { |header| header.bands.map { |band| [band.key, band.left, band.right] } }.uniq.size).to eq(1)
      expect(described_class.detect(lines, labels: dbmeeting_labels).header_lines).to eq(headers.first.header_lines)
    end

    it 'refines the bands of the first category' do
      expect_bands(refined(lines, dbmeeting_labels), [
                     ['Cl.', :rank, 29.0, 33.5, nil], ['Codice', :badge_code, 55.5, 79.9, nil], ['Atleta', :name, 91.1, 236.5, :left],
                     ['Anno', :year, 236.5, 254.6, nil], ['Società', :team, 259.9, 408.4, :left], ['Tempo', :timing, 408.4, 443.5, nil],
                     ['P.Tab', :score, 453.1, 480.7, nil], ['Reg.', :ignore, 493.9, 513.8, nil]
                   ])
    end
  end

  describe 'Niagara (Belluno)' do
    let(:page1) { lines_of('belluno_p1') }
    let(:page32) { lines_of('belluno_p32') }
    let(:bands1) { refined(page1, niagara_labels, niagara_lap) }
    let(:bands32) { refined(page32, niagara_labels, niagara_lap) }

    it 'reads the 400m header (p1): seven lap bands, team stacked under the name, nation under the year' do
      expect(bands1.header_lines.map(&:text)).to eq(['Pos Cognome e nome Anno 50m 100m 150m 200m 250m 300m 350m FINALE Punti', 'Società Naz'])
      expect_bands(bands1, [
                     ['Pos', :rank, 31.2, 59.5, :left], ['Cognome e nome', :name, 59.5, 187.1, :left], ['Anno', :year, 187.1, 204.9, nil],
                     ['50m', :lap, 220.6, 238.1, nil], ['100m', :lap, 253.4, 280.6, nil], ['150m', :lap, 292.0, 323.2, nil],
                     ['200m', :lap, 334.5, 365.7, nil], ['250m', :lap, 377.1, 408.2, nil], ['300m', :lap, 419.6, 450.7, nil],
                     ['350m', :lap, 462.1, 493.2, nil], ['FINALE', :timing, 500.2, 535.7, nil], ['Punti', :score, 542.7, 564.1, nil]
                   ])
      expect(bands1.stack(bands1.bands[1]).map(&:field)).to eq(%i[name team])
      expect(bands1.stack(bands1.bands[2]).map(&:field)).to eq(%i[year nation])
    end

    it 'reads the 100m header (p32) at other x positions: the bands differ from page to page' do
      expect_bands(bands32, [
                     ['Pos', :rank, 31.2, 41.2, nil], ['Cognome e nome', :name, 59.5, 215.4, :left], ['Anno', :year, 215.4, 233.2, nil],
                     ['Naz', :nation, 248.9, 261.3, nil], ['Società', :team, 272.1, 447.4, :left], ['50m', :lap, 447.4, 464.9, nil],
                     ['FINALE', :timing, 500.2, 535.7, nil], ['Punti', :score, 542.7, 564.1, nil]
                   ])
      year1, year32 = [bands1, bands32].map { |bands| bands.bands.find { |band| band.field == :year } }
      expect(year32.left - year1.left).to be > 25
      expect(bands1.bands.count(&:lap?)).to eq(7)
      expect(bands32.bands.count(&:lap?)).to eq(1)
    end

    it 'separates the overlapping boxes of PATRICK and 1966 into the name and the year bands (p1)' do
      line = page1[29]
      patrick, year = line.words.values_at(3, 4)
      expect([patrick.text, year.text]).to eq(%w[PATRICK 1966])
      cells = bands1.assign(line)
      expect(cells.find { |_band, words| words.include?(patrick) }.first.field).to eq(:name)
      expect(cells.find { |_band, words| words.include?(year) }.first.field).to eq(:year)
    end

    it 'puts the team row of a record into the column stacked under the name (p1)' do
      expect(texts(bands1.assign(page1[30]))).to eq(
        'Cognome e nome' => 'UOEI CANDIDO CABBIA - TRE', 'Anno' => 'ITA', '100m' => '40.97', '150m' => '48.21', '200m' => '47.25',
        '250m' => '48.56', '300m' => '49.05', '350m' => '38.04', 'FINALE' => '36.33'
      )
    end

    it 'leaves the unlabelled delta column of a 100m page unassigned (p32)' do
      line = page32[9]
      expect(line.text).to start_with('2 CECCHIN MIRKO 1986 ITA NOTTOLI NUOTO 74 SSD SRL 31.00 34.72')
      expect(bands32.unassigned(line).map(&:text)).to eq(['34.72'])
      expect(texts(bands32.assign(line))).to include('50m' => '31.00', 'FINALE' => '01:05.72', 'Società' => 'NOTTOLI NUOTO 74 SSD SRL')
    end

    it 'assigns by largest overlap only: the end of a team name spilling over a lap column lands there (p32)' do
      cells = texts(bands32.assign(page32[24]))
      expect(cells).to include('Società' => 'CSS COORDINAMENTO SERVIZI PER LO SPORT', '50m' => '33.25 SSD')
      expect(bands32.unassigned(page32[24]).map(&:text)).to eq(['38.69'])
    end

    it 'finds no header on a continuation page (p15)' do
      expect(described_class.detect(lines_of('belluno_p15'), labels: niagara_labels, lap_label: niagara_lap)).to be_nil
      expect(described_class.detect_all(lines_of('belluno_p15'), labels: niagara_labels, lap_label: niagara_lap)).to eq([])
    end
  end

  # Niagara 1500 m (3° Trofeo Città di Verona, p26): two lines of lap labels under the header, starting under the name;
  # the 800 m (p22) prints one, its 400m label under the year.
  describe 'Niagara lap rows (Verona 2026)' do
    let(:bands) { refined(lines_of('verona26_p26'), niagara_labels, niagara_lap) }
    let(:bands800) { refined(lines_of('verona26_p22'), niagara_labels, niagara_lap) }

    def lap_keys(column_bands) = column_bands.bands.select(&:lap?).map(&:key)

    it 'reads the four header lines, the columns from the first two: no lap label cuts the name or the year column' do
      expect(bands.header_lines.size).to eq(4)
      expect(bands.bands.map(&:key)).to eq(['Pos', 'Cognome e nome', 'Anno', '50m', '100m', '150m', '200m', '250m', '300m', '350m', 'FINALE', 'Punti'])
      name, year = bands.bands.values_at(1, 2)
      expect([name.left, name.right, year.left, year.right]).to match([be_within(0.15).of(59.5), be_within(0.15).of(187.1),
                                                                       be_within(0.15).of(187.1), be_within(0.15).of(204.9)])
      expect(bands.stack(name).map(&:field)).to eq(%i[name team])
      expect(bands.stack(year).map(&:field)).to eq(%i[year nation])
      expect(bands.stack(bands.bands[3]).map(&:key)).to eq(['50m'])
    end

    it 'gives one lap row per line of lap labels, with the final time and the points' do
      expect(bands.lap_rows).to eq(2)
      expect(lap_keys(bands.lap_row(1))).to eq(%w[400m 450m 500m 550m 600m 650m 700m 750m 800m 850m 900m])
      expect(lap_keys(bands.lap_row(2))).to eq(%w[950m 1000m 1050m 1100m 1150m 1200m 1250m 1300m 1350m 1400m 1450m])
      expect(bands.lap_row(2).bands.map(&:field)).to include(:timing, :score)
      expect([bands.lap_row(0), bands.lap_row(3)]).to eq([nil, nil])
    end

    it 'gives the lap length of a band at a level: its own on a lap row, the stacked label otherwise' do
      row = bands.lap_row(2)
      expect(row.bands.select(&:lap?).map { |band| row.lap_length(band, 2) }.values_at(0, -1)).to eq([950, 1450])
      expect(bands.lap_length(bands.bands[3], 0)).to eq(50)
      expect(bands.lap_length(bands.bands[3], 1)).to be_nil
    end

    it 'reads the timings of a lap row under its lap labels, the first one under 400m (not under Pos)' do
      line = lines_of('verona26_p26').find { |candidate| candidate.text.start_with?('04:11.63') }
      expect(texts(bands.lap_row(1).assign(line)).values_at('400m', '900m')).to eq(['04:11.63', '09:35.36'])
    end

    it 'gives the 800 m one lap row, its 400m label out of the year column' do
      expect(bands800.lap_rows).to eq(1)
      expect(lap_keys(bands800.lap_row(1))).to eq(%w[400m 450m 500m 550m 600m 650m 700m 750m])
      year = bands800.bands.find { |band| band.field == :year }
      expect(bands800.stack(year).map(&:field)).to eq(%i[year nation])
    end

    it 'finds no lap row where the lower lap labels sit under the lap columns (FIN Campania, FICR indoor 1500 m)' do
      expect(refined(lines_of('campania_p8'), fin_labels, fin_lap).lap_rows).to eq(0)
      expect(refined(lines_of('indoor_p6'), ficr_labels, fin_lap).lap_rows).to eq(0)
    end
  end

  describe 'FICR (Verolanuova p3)' do
    let(:lines) { lines_of('verolanuova_p3') }
    let(:bands) { refined(lines, ficr_labels, fin_lap) }

    it 'reads a header wrapped into four lines, matching labels split over stacked lines' do
      expect(bands.header_lines.map(&:text)).to eq(['Pos Nominativo Crs Naz 50 m Arrivo Pt', '. Cat', 'Società Anno FINA Pt', 'S.C.'])
      expect_bands(bands, [
                     ['Pos.', :rank, 15.8, 20.4, nil], ['Nominativo', :name, 33.0, 141.0, :left], ['Crs', :lane, 141.0, 145.6, nil],
                     ['Naz', :nation, 159.7, 172.5, nil], ['50 m', :lap, 209.1, 224.1, nil], ['Arrivo', :timing, 536.4, 554.6, nil],
                     ['Pt Cat', :ignore, 556.3, 572.3, nil]
                   ])
      expect(bands.bands.map { |band| bands.stack(band).map(&:key) }.select { |keys| keys.size > 1 })
        .to eq([%w[Nominativo Società], %w[Naz Anno], %w[Arrivo FINA], ['Pt Cat', 'Pt S.C.']])
    end

    it 'puts every line of a record with a wrapped team name into the right columns' do
      expect(texts(bands.assign(lines[18]))).to eq('Pos.' => '3', 'Nominativo' => 'GIRELLI MARCO', 'Crs' => '4', 'Naz' => 'ITA', '50 m' => '28.97',
                                                   'Arrivo' => '28.97')
      expect(texts(bands.assign(lines[19]))).to eq('Nominativo' => 'G.A.M. TEAM SSD -', 'Naz' => '1979', 'Arrivo' => '811,87')
      expect(texts(bands.assign(lines[20]))).to eq('Nominativo' => 'BRESCIA')
      expect(bands.stack(bands.bands[1]).map(&:field)).to eq(%i[name team])
    end
  end

  describe 'band layout on every fixture' do
    {
      'calvino_p1' => :fin, 'calvino_p7' => :fin, 'lazio_p1' => :fin, 'lazio_p6' => :fin, 'firenze_p1' => :dbmeeting,
      'belluno_p1' => :niagara, 'belluno_p32' => :niagara, 'verona26_p26' => :niagara, 'verona26_p22' => :niagara,
      'veneto25_p7' => :niagara, 'verolanuova_p3' => :ficr
    }.each do |name, family|
      it "never overlaps, before and after refinement (#{name})" do
        labels = send(:"#{family}_labels")
        lap = { fin: fin_lap, niagara: niagara_lap, ficr: fin_lap }[family]
        lines = lines_of(name)
        [described_class.detect(lines, labels:, lap_label: lap), refined(lines, labels, lap)].each do |column_bands|
          column_bands.bands.each_cons(2) { |band, following| expect(band.right).to be <= following.left + 0.001 }
          expect(column_bands.bands).to all(satisfy { |band| band.right >= band.left })
          (1..column_bands.lap_rows).map { |level| column_bands.lap_row(level).bands }.each do |row|
            row.each_cons(2) { |band, following| expect(band.right).to be <= following.left + 0.001 }
          end
        end
      end
    end
  end

  it 'returns nil when no line holds the labels' do
    expect(described_class.detect([], labels: fin_labels)).to be_nil
    expect(described_class.detect(lines_of('firenze_p1'), labels: { 'STAFFETTA' => :relay_name, 'ARRIVO' => :timing })).to be_nil
  end
end

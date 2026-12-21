# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Tokens do
  describe '.timing_hundredths / .timing? / .timing_lt4' do
    {
      "4'43.38" => [28_338, "4'43.38"],
      '1:09.97' => [6997, "1'09.97"],
      '01:34.51' => [9451, "1'34.51"],
      '00:26.73' => [2673, '26.73'],
      '10.22.01' => [62_201, "10'22.01"],
      "00'57\"63" => [5763, '57.63'],
      "02'15\"76" => [13_576, "2'15.76"],
      '30.51' => [3051, '30.51'],
      '42"18' => [4218, '42.18'],
      "1'08.08" => [6808, "1'08.08"],
      '34,18' => [3418, '34.18'],
      '9.05' => [905, '09.05'],
      " 4'43.38 " => [28_338, "4'43.38"]
    }.each do |input, (hundredths, lt4)|
      it "reads #{input.inspect}" do
        expect(described_class.timing?(input)).to be(true)
        expect(described_class.timing_hundredths(input)).to eq(hundredths)
        expect(described_class.timing_lt4(input)).to eq(lt4)
      end
    end

    ['1980', '814,15', '909.09', '661', '3', '3..', 'DSQ', 'Rossi', '', nil, '1.2.3', '1:75.00', '12.5', '(777,52)'].each do |input|
      it "rejects #{input.inspect}" do
        expect(described_class.timing?(input)).to be(false)
        expect(described_class.timing_hundredths(input)).to be_nil
        expect(described_class.timing_lt4(input)).to be_nil
      end
    end
  end

  describe '.year' do
    it 'reads 4-digit years in range' do
      expect(described_class.year('1966')).to eq(1966)
      expect(described_class.year('2026', reference_year: 2026)).to eq(2026)
    end

    it 'rejects out of range 4-digit values' do
      expect(described_class.year('1899')).to be_nil
      expect(described_class.year('2999')).to be_nil
      expect(described_class.year('2027', reference_year: 2026)).to be_nil
    end

    it 'resolves 2-digit years with the L2Converter rule (age < 110 => 1900s)' do
      expect(described_class.year("'66", reference_year: 2026)).to eq(1966)
      expect(described_class.year('17', reference_year: 2026)).to eq(1917)
      expect(described_class.year('16', reference_year: 2026)).to eq(2016)
      expect(described_class.year('07', reference_year: 2026)).to eq(2007)
    end

    it 'rejects non-years' do
      expect([described_class.year('abc'), described_class.year('123'), described_class.year(nil)]).to all(be_nil)
    end
  end

  describe '.bracketed_timing' do
    { '(33.43)' => '33.43', '(1:00.99)' => '1:00.99', "( 1'02.10 )" => "1'02.10" }.each do |input, expected|
      it("reads #{input.inspect}") { expect(described_class.bracketed_timing(input)).to eq(expected) }
    end

    ['33.43', '()', '(906,69)', '(ITA)', '(33.43', nil].each do |input|
      it("rejects #{input.inspect}") { expect(described_class.bracketed_timing(input)).to be_nil }
    end
  end

  describe '.rank' do
    { '1' => 1, '12' => 12, '3..' => 3, '1°' => 1, '10.' => 10, '1)' => 1, '27)' => 27 }.each do |input, expected|
      it("reads #{input.inspect}") { expect(described_class.rank(input)).to eq(expected) }
    end

    ['0', 'x', '', '1:02.33', nil].each do |input|
      it("rejects #{input.inspect}") { expect(described_class.rank(input)).to be_nil }
    end
  end

  describe '.same_or_cut_name?' do
    let(:last) { FFaker::NameIT.last_name.upcase }
    let(:whole) { "#{last} #{FFaker::NameIT.first_name.upcase}ANNA" }

    it 'is true for equal names, case and spacing aside' do
      expect(described_class.same_or_cut_name?(whole, "  #{whole.downcase}  ")).to be(true)
    end

    it 'is true for a name cut short, kept to at least CUT_NAME_MIN characters, either way round', :aggregate_failures do
      cut = whole[0, [described_class::CUT_NAME_MIN, whole.size - 2].max]
      expect(described_class.same_or_cut_name?(cut, whole)).to be(true)
      expect(described_class.same_or_cut_name?(whole, cut)).to be(true)
    end

    it 'is false for a cut shorter than CUT_NAME_MIN, a different name, or a blank one', :aggregate_failures do
      expect(described_class.same_or_cut_name?(whole[0, described_class::CUT_NAME_MIN - 1], whole)).to be(false)
      expect(described_class.same_or_cut_name?("#{whole}X", "#{whole}Y")).to be(false)
      expect(described_class.same_or_cut_name?('', whole)).to be(false)
    end
  end

  describe '.status' do
    {
      'SQ' => 'DSQ', 'SQU' => 'DSQ', 'DSQ' => 'DSQ', 'DSQ-' => 'DSQ', 'Squalificato' => 'DSQ', 'Squalificata' => 'DSQ',
      'Squalif' => 'DSQ', 'Squalif.' => 'DSQ',
      'NP' => 'DNS', 'N.P.' => 'DNS', 'Non Partito' => 'DNS', 'Non part' => 'DNS', 'Non part.' => 'DNS', 'ASS' => 'DNS', 'Assente' => 'DNS',
      'DNS' => 'DNS',
      'RT' => 'DNF', 'RIT' => 'DNF', 'Ritirato' => 'DNF', 'Retired' => 'DNF',
      'nc' => 'NC', 'NC' => 'NC', 'FG' => 'NC', 'Fuori Gara' => 'NC', 'Non Classificati' => 'NC', 'NT' => 'NC'
    }.each do |input, expected|
      it("maps #{input.inspect} to #{expected}") { expect(described_class.status(input)).to eq(expected) }
    end

    ['', 'Rossi', "1'02.33", '12', nil].each do |input|
      it("rejects #{input.inspect}") { expect(described_class.status(input)).to be_nil }
    end
  end

  describe '.out_of_race?' do
    ['FC', 'F.C.', 'fc', 'Fuori Concorso', 'fuori classifica', 'FG', 'Fuori Gara'].each do |input|
      it("recognises #{input.inspect}") { expect(described_class.out_of_race?(input)).to be(true) }
    end

    ['', nil, 'NC', 'FCN', 'FGA', 'Sintesi ssd FC', '120'].each do |input|
      it("rejects #{input.inspect}") { expect(described_class.out_of_race?(input)).to be(false) }
    end
  end

  # (0.20.51) the "0)" rank of a guest row (Toscana regionals 2020), never a bare "0" (FICR prints lane 0)
  describe '.zero_rank?' do
    ['0)', ' 0) '].each do |input|
      it("recognises #{input.inspect}") { expect(described_class.zero_rank?(input)).to be(true) }
    end

    ['', nil, '0', '00)', '10)', '0°', '0.', '0 )', '(0)'].each do |input|
      it("rejects #{input.inspect}") { expect(described_class.zero_rank?(input)).to be(false) }
    end
  end

  describe '.record_mark?' do
    %w[RI RR RE RM].each do |input|
      it("recognises #{input.inspect}") { expect(described_class.record_mark?(input)).to be(true) }
    end

    # (RT / RIT are the retired status; a record mark is printed in capitals)
    ['', nil, 'RT', 'RIT', 'ri', 'RIC', 'RI 27.27', 'ROU'].each do |input|
      it("rejects #{input.inspect}") { expect(described_class.record_mark?(input)).to be(false) }
    end
  end

  # (0.20.47 final review) the leg time a DBMEETING relay member prints in brackets, "(00 29 24)", read as printed.
  describe '.lap_hundredths' do
    { '00 29 24' => 2924, '01 02 50' => 6250, "1'04.93" => 6493, '33.43' => 3343 }.each do |input, expected|
      it("reads #{input.inspect}") { expect(described_class.lap_hundredths(input)).to eq(expected) }
    end

    ['00 36 100', '00 61 10', '0 29 24', '12 34', 'SQUAL.', nil].each do |input|
      it("rejects #{input.inspect}") { expect(described_class.lap_hundredths(input)).to be_nil }
    end

    it 'leaves the timing of a result untouched: three spaced numbers are no final time' do
      expect(described_class.timing_hundredths('00 29 24')).to be_nil
    end
  end

  describe '.seconds_hundredths' do
    { '74,40' => 7440, '35,21' => 3521, '128.86' => 12_886, '5,07' => 507 }.each do |input, expected|
      it("reads #{input.inspect}") { expect(described_class.seconds_hundredths(input)).to eq(expected) }
    end

    [',00', '1:02.33', '00.35.21', '1234,00', '74,4', nil].each do |input|
      it("rejects #{input.inspect}") { expect(described_class.seconds_hundredths(input)).to be_nil }
    end
  end

  describe '.score' do
    { '814,15' => 814.15, '(777,52)' => 777.52, '909.09' => 909.09, '661' => 661.0, '1004.5' => 1004.5, '75.057,25' => 75_057.25,
      '1.430,31' => 1430.31, '(1.234.567,5)' => 1_234_567.5 }.each do |input, expected|
      it("reads #{input.inspect}") { expect(described_class.score(input)).to eq(expected) }
    end

    ['30.51', "1'02.33", '12', '1980,', 'abc', nil].each do |input|
      it("rejects #{input.inspect}") { expect(described_class.score(input)).to be_nil }
    end
  end

  describe '.lap_label' do
    { '50 m' => 50, '100m' => 100, '50' => 50, '1500 m' => 1500, '150 m' => 150, '25 m' => 25 }.each do |input, expected|
      it("reads #{input.inspect}") { expect(described_class.lap_label(input)).to eq(expected) }
    end

    ['ARRIVO', '60', '5', '1:02.33', nil].each do |input|
      it("rejects #{input.inspect}") { expect(described_class.lap_label(input)).to be_nil }
    end
  end

  describe '.category / .category_and_gender (individual)' do
    {
      'M45' => ['M45', nil],
      'M 20' => ['M20', nil],
      'Categoria M 65' => ['M65', nil],
      '20M' => %w[M20 M],
      '45F' => %w[M45 F],
      'MASTER 20F' => %w[M20 F],
      'MASTER 20 F' => %w[M20 F],
      'MASTER 75M' => %w[M75 M],
      'MASTER 70 FEMMINILE' => %w[M70 F],
      'MASTER 20' => ['M20', nil],
      'M25 Master Femmine 25 - 29' => %w[M25 F],
      'M60 Master Maschi 60 - 64' => %w[M60 M],
      'M80 Master Misti 80 - 99' => %w[M80 X],
      'Master Femmine 35 - 39' => %w[M35 F],
      'A20 Under Maschi' => %w[M20 M],
      'A20 Under Femmine' => %w[M20 F],
      'A20' => ['M20', nil],
      'A20 Under Misti' => %w[M20 X],
      'U25' => ['U25', nil],
      'Under 25' => ['U25', nil],
      'U20' => ['U20', nil],
      'M95' => ['M95', nil]
    }.each do |input, expected|
      it "reads #{input.inspect}" do
        expect(described_class.category_and_gender(input)).to eq(expected)
        expect(described_class.category(input)).to eq(expected.first)
      end
    end

    ['50 m', 'Pos 50 m Arrivo', 'Master Maschi', 'M47', '240-279', 'Rossi', '', nil].each do |input|
      it "rejects #{input.inspect}" do
        expect(described_class.category(input)).to be_nil
        expect(described_class.category_and_gender(input)).to be_nil
      end
    end
  end

  describe '.category (relay: true)' do
    {
      '240-279' => '240-279', '120-159' => '120-159', '100 - 119' => '100-119', '80-99' => '80-99',
      'Master Misti 200 - 239' => '200-239', 'MASTER 240-279 MISTI' => '240-279', '60-79' => '60-79',
      '80' => '80-99', '100' => '100-119', '120' => '120-159', '160' => '160-199', '80X' => '80-99'
    }.each do |input, expected|
      it "reads #{input.inspect}" do
        expect(described_class.category(input, relay: true)).to eq(expected)
      end
    end

    it 'exposes the gender of the title' do
      expect(described_class.category_and_gender('Master Misti 200 - 239', relay: true)).to eq(%w[200-239 X])
      expect(described_class.category_and_gender('240-279', relay: true)).to eq(['240-279', nil])
    end

    it 'rejects what is not a relay range' do
      expect(described_class.category('M45', relay: true)).to be_nil
      expect(described_class.category('240-300', relay: true)).to be_nil
    end
  end

  describe '.type_of' do
    {
      "4'43.38" => :timing, '30.51' => :timing, '1980' => :year, '2005' => :year, '12' => :rank, '3..' => :rank,
      '1°' => :rank, 'SQ' => :status, 'nc' => :status, '814,15' => :score, '(777,52)' => :score, '661' => :score,
      'ROSSI Mario' => :text, '' => :text, '2999' => :score
    }.each do |input, expected|
      it("classifies #{input.inspect} as #{expected}") { expect(described_class.type_of(input)).to eq(expected) }
    end
  end
end

# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Titles do
  describe '.event' do
    # Real strings of the season-262 PDFs plus the contract examples: title => [length, stroke, gender, relay, code]
    {
      '400 m Stile Libero - Master Mixed' => ['400', 'SL', 'X', false, '400SL'],
      '50m Stile Libero Master Misti' => ['50', 'SL', 'X', false, '50SL'],
      '50m Stile Libero Master Maschi' => ['50', 'SL', 'M', false, '50SL'],
      '50m Stile Libero Master Femminili' => ['50', 'SL', 'F', false, '50SL'],
      '50 m Stile Libero - MASTER FEMMINE' => ['50', 'SL', 'F', false, '50SL'],
      '50 m Stile Libero - MASTER' => ['50', 'SL', nil, false, '50SL'],
      '800 m Stile Libero - ASSOLUTI' => ['800', 'SL', nil, false, '800SL'],
      '1500 m Stile Libero - Master Mixed' => ['1500', 'SL', 'X', false, '1500SL'],
      '400 m Stile Libero - MASTER MISTA' => ['400', 'SL', 'X', false, '400SL'],
      '800 STILE LIBERO FEMMINE' => ['800', 'SL', 'F', false, '800SL'],
      '800 STILE LIBERO MASCHI GARA 1 / TURNO 1' => ['800', 'SL', 'M', false, '800SL'],
      '800 STILE LIBERO MASTER 70 FEMMINILE - Serie' => ['800', 'SL', 'F', false, '800SL'],
      # (Go&Swim prints a lone '.' before its event titles, 0.20.29)
      '. 50 STILE LIBERO MASTER 80 FEMMINILE - Serie LIVELLO D' => ['50', 'SL', 'F', false, '50SL'],
      '. 4X50 MISTI STAFFETTA MASTER 100-119 MISTI - Serie LIVELLO D' => ['4x50', 'MI', 'X', true, '4X50MI'],
      '4X50 MISTI STAFFETTA MASTER 240-279 MISTI - Serie' => ['4x50', 'MI', 'X', true, '4X50MI'],
      '4X50m Misti Master Misti' => ['4x50', 'MI', 'X', true, '4X50MI'],
      '4x50 m Stile Libero - Master Maschi' => ['4x50', 'SL', 'M', true, '4X50SL'],
      '4x50 m Stile Libero - Master Femmine' => ['4x50', 'SL', 'F', true, '4X50SL'],
      'Mistaffetta 4x50 MX' => ['4x50', 'MI', 'X', true, '4X50MI'],
      'Mistaffetta 4x50 MX - Maschi e Femmine Serie' => ['4x50', 'MI', 'X', true, '4X50MI'],
      'Mistaffetta 4x50 SL - Maschi e Femmine Serie' => ['4x50', 'SL', 'X', true, '4X50SL'],
      '4x50 SL' => ['4x50', 'SL', nil, true, '4X50SL'],
      'Staffetta 4x50 Stile Libero - Master Femmine' => ['4x50', 'SL', 'F', true, '4X50SL'],
      'Staff. 4x50 Stile L. - Assoluti Maschi Serie' => ['4x50', 'SL', 'M', true, '4X50SL'],
      '4 x 100 Stile Libero' => ['4x100', 'SL', nil, true, '4X100SL'],
      '200 Misti Maschi' => ['200', 'MI', 'M', false, '200MI'],
      '100 Dorso' => ['100', 'DO', nil, false, '100DO'],
      '50 Farfalla' => ['50', 'FA', nil, false, '50FA'],
      '100 Rana' => ['100', 'RA', nil, false, '100RA'],
      '200 Delfino' => ['200', 'FA', nil, false, '200FA'],
      '1500 Stile Libero' => ['1500', 'SL', nil, false, '1500SL'],
      '100 Dorso - M25' => ['100', 'DO', nil, false, '100DO']
    }.each do |title, (length, stroke, gender, relay, code)|
      it "resolves #{title.inspect}" do
        expect(described_class.event(title)).to eq(length:, stroke:, gender:, relay:, code:)
      end
    end

    ['', nil, 'POS CR COGNOME E NOME ANNO NAZ SOCIETA 50 m ARRIVO', '1976 ITA SSD', 'Verolanuova, 25/10/2026', '75 Stile', '3x50 SL'].each do |text|
      it "returns nil for #{text.inspect}" do
        expect(described_class.event(text)).to be_nil
      end
    end

    it 'resolves every title of the parser fixtures (code matches the stroke/length tables)' do
      titles = Rails.root.glob('spec/fixtures/parser/event_titles-*.yml').flat_map { |f| YAML.load_file(f) }
      expect(titles).not_to be_empty
      titles.each do |title|
        event = described_class.event(title)
        expect(event).not_to be_nil, "unresolved: #{title}"
        expect(event[:code]).to match(/\A(?:4X)?\d{2,4}(?:SL|DO|RA|FA|MI)\z/)
      end
    end
  end

  describe '.meeting_date' do
    {
      'Verolanuova, 25/10/2026' => '2026-10-25',
      'FIRENZE --- 8 Novembre 2026' => '2026-11-08',
      '01/11/2026' => '2026-11-01',
      '24 ott 2026' => '2026-10-24',
      '24-25 Ott 2026' => '2026-10-25',
      '5/3/2026' => '2026-03-05',
      # A range across two months gives its last day: FIN Lazio prints "days-days/months-months/year"
      # (the calendar says 2026-10-31; 2026-11-08), not day 31 of month 08 of 2010.
      'Anzio, 31-08/10-11/2026' => '2026-11-08',
      '31-08/10-11/26' => '2026-11-08',
      '31/10-08/11/2026' => '2026-11-08',
      '31.10 - 08.11.2026' => '2026-11-08',
      '31 ottobre - 8 novembre 2026' => '2026-11-08',
      'TRIESTE, 08.11.2026' => '2026-11-08'
    }.each do |text, expected|
      it("reads #{text.inspect}") { expect(described_class.meeting_date(text)).to eq(expected) }
    end

    ['', nil, 'Verolanuova', '31/02/2026', '12 Foo 2026', '31-08/10-13/2026', '1 Novembre', 'Centro Federale Napoli | 1 Novembre'].each do |text|
      it("returns nil for #{text.inspect}") { expect(described_class.meeting_date(text)).to be_nil }
    end
  end

  describe '.pool_length' do
    {
      'V. 50m' => '50', '2° Edizione Circuito Supermaster - V. 50m' => '50', 'V. 25m' => '25', 'Vasca 25 m' => '25',
      'vasca da 25' => '25', 'Elaborazione dati - www.ficr.it 8 corsie 25m Pagina 2 di 2' => '25'
    }.each do |text, expected|
      it("reads #{text.inspect}") { expect(described_class.pool_length(text)).to eq(expected) }
    end

    ['', nil, 'Pos 50 m Arrivo', 'Vasca 33 m'].each do |text|
      it("returns nil for #{text.inspect}") { expect(described_class.pool_length(text)).to be_nil }
    end
  end
end

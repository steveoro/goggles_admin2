# frozen_string_literal: true

require 'rails_helper'

# (0.20.47, backlog F10) DBMEETING relays: the relay row prints its team in the "Atleta" column ("11)" as its rank, a
# wrapped team word under it), then its four members on one line, each with its leg time in brackets, "SURNAME Name
# (00 33 41) - SURNAME Name (00 40 66) - ...", wrapping onto a second line where the line ends (in a name or in a
# time); the disqualified member of an NC relay prints a word in its brackets ("(SQUAL.)"). Two relay pages of the
# Campionato Regionale Master Toscana 2024 (pages 68 and 78), the names from FFaker, the codes random. Before, the member
# line ran into the relay name and the team, and one "member" held the rest; the "Categoria 120 - 159 (B)" headings of
# the relays gave no category.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  def relays(name) = tsv_results(tsv_document(name, profile: 'dbmeeting'))

  def relay(name, team) = relays(name).find { |result| result.relay_name == team }

  describe 'a page of 4x50 relays (Toscana 2024 p. 78)' do
    subject(:document) { tsv_document('dbmeeting_toscana24_p78', profile: 'dbmeeting') }

    let(:results) { tsv_results(document) }

    it 'reads the team whole, the category of the heading and the four members without their leg times', :aggregate_failures do
      lucca = relay('dbmeeting_toscana24_p78', 'CIRCOLO NUOTO LUCCA')
      expect(lucca).to have_attributes(rank: '11)', category: '120 - 159', timing: '02.10.38', team: nil)
      expect(lucca.swimmers.map(&:name)).to eq(['RIZZO CANTALAMESSA', 'CANELLA VERDI', 'BIANCHI BIANCHI', 'ARRIGO ARRIGO'])
      expect(lucca.swimmers.map(&:year)).to all(be_nil)
      expect(relay('dbmeeting_toscana24_p78', 'H. SPORT SSD - FIRENZE')).to have_attributes(category: '160 - 199')
    end

    it 'joins a member line wrapped in a name or in a time, and keeps a wrapped team word in the team', :aggregate_failures do
      rosignano = relay('dbmeeting_toscana24_p78', 'MASTERLAB ROSIGNANO ASD')
      expect(rosignano.swimmers.map(&:name)).to eq(['MARTINEZ ARRIGO SEGONI', 'MICCHICHÈ OLIVETTI', 'SANTANDREA PIERVINCENTI', 'LONZI ALEMANGA'])
      pisa = relay('dbmeeting_toscana24_p78', 'PISA ROAD RUNNERS CLUB ASD')
      expect(pisa.swimmers.map(&:name)).to eq(['SABATINO RICCARDI', 'CARELLI PICCOLO', 'PECORA FERRERO MESSINA FUMANTI', 'MESSINEO MESSINA'])
    end

    it 'reads the NC relay as disqualified with its reason, the word in brackets of its member left out', :aggregate_failures do
      esseci = relay('dbmeeting_toscana24_p78', 'ESSECI NUOTO SSD')
      expect(esseci).to have_attributes(status: 'DSQ', dsq_reason: 'Cambio anticipato', timing: '02.31.48')
      expect(esseci.swimmers.map(&:name)).to eq(['CUPELLARO MESSINA', 'BIANCHI PECORA', 'CARELLI ALEMANGA', 'SANTANDREA FUMANTI'])
    end

    it 'gives every relay four members whose names hold no time, every word of the page assigned', :aggregate_failures do
      expect(results.size).to eq(14)
      expect(results.map { |result| result.swimmers.size }).to all(eq(4))
      names = results.flat_map { |result| result.swimmers.map(&:name) } + results.map(&:relay_name)
      expect(names).to all(match(/\A[[:alpha:] .'’-]+\z/))
      expect(results.flat_map(&:flags).map(&:code)).not_to include(:unused_words, :spill)
      expect(results.map { |result| result.laps.size }).to all(eq(3))
      expect(document.pages.first.to_h[:assigned_words]).to eq(document.pages.first.to_h[:words])
    end
  end

  # Il Piastrà 2026 p. 23: a member line wrapped inside the last leg time leaves "26 10)" on the next line, whose "26"
  # under the rank column started a record of its own (no team, no members) before.
  describe 'a page whose last member line wraps inside a time (Il Piastrà 2026 p. 23)' do
    subject(:results) { relays('dbmeeting_piastra26_p23') }

    it 'reads no record from the rest of a wrapped time, the members of that relay whole', :aggregate_failures do
      expect(results.size).to eq(14)
      expect(results.map(&:relay_name)).to all(be_present)
      expect(results.map { |result| result.swimmers.size }).to all(eq(4))
      expect(results.last).to have_attributes(relay_name: 'NUOTO VALDINIEVOLE', timing: '02.14.02', category: '160 - 199')
      expect(results.last.swimmers.map(&:name)).to eq(['CONCHIGLIA DIOTAIUTI', 'DIOTAIUTI POCCI', 'FERRERO MARTORANO', 'POCCI LIONETTI'])
    end

    it 'reads the "80 - 99" heading and a team printing a number', :aggregate_failures do
      expect(results.first).to have_attributes(relay_name: 'NUOTO VALDINIEVOLE', category: '80 - 99')
      expect(results.map(&:relay_name)).to include('NUOTO UISP 2003 - CASCINA', '055 IL POLICENTRO SSD')
    end
  end

  # (0.20.50) the same page cut before its last line, "26 10)" printed first on the next page under the event title and
  # the column header printed again: the rest of the leg time joins the open relay (the line above it is the header),
  # neither a record of its own nor an unknown line
  it 'reads no record from the rest of a time wrapped across a page break', :aggregate_failures do
    rows = Rails.root.join('spec/fixtures/pdf_results/tsv/dbmeeting_piastra26_p23.tsv').read.lines(chomp: true).map { |line| line.split("\t", -1) }
    header, *body = rows
    wrap = body.select { |row| row[2] == '101' && row[4] == '1' }
    repeated = body.select { |row| row[0] == '1' || row[7].to_f < 30 || row[7].to_f.between?(60, 70) } # (title and column header)
    next_page = repeated.map { |row| row.dup.tap { |copy| copy[1] = '24' } }
    next_page += wrap.map { |row| row.dup.tap { |copy| copy[1] = '24' }.tap { |copy| copy[7] = '81.62' } }
    tsv = ([header] + (body - wrap) + next_page).map { |row| row.join("\t") }.join("\n")
    document = described_class.call(PdfResults::Geometry::WordSource.parse_tsv(tsv), profile: 'dbmeeting')
    results = tsv_results(document)
    expect(results.size).to eq(14)
    expect(document.pages.map { |page| page.to_h.values_at(:words, :assigned_words) }).to all(satisfy { |words, assigned| words == assigned })
    expect((document.flags + results.flat_map(&:flags)).map(&:code)).not_to include(:unused_words, :spill, :unknown_line)
    expect(results.map(&:relay_name)).to all(be_present)
    expect(results.last.swimmers.map(&:name)).to eq(['CONCHIGLIA DIOTAIUTI', 'DIOTAIUTI POCCI', 'FERRERO MARTORANO', 'POCCI LIONETTI'])
  end

  # Toscana 2020 p. 66: a guest relay ranked "0)" opened no record before 0.20.51 (its lines stayed unknown), and the
  # rest of its last leg time, "27 34)", then started a record of its own under the rank column.
  it 'reads no record from a wrapped time whose relay row was not read (Toscana 2020 p. 66)', :aggregate_failures do
    results = relays('dbmeeting_toscana20_p66')
    expect(results.map(&:relay_name)).to all(be_present)
    expect(results.map { |result| result.swimmers.size }).to all(eq(4))
  end

  # (0.20.51) "0)" ranks a guest relay (another region, "UMB" in the region column): out of the ranking and without
  # points, its time recorded (the operator's ruling): an out-of-race row, as the "fc" rows of the same PDF.
  it 'reads a guest relay ranked "0)" as an out-of-race row with its time, members and legs (Toscana 2020 p. 66)', :aggregate_failures do
    document = tsv_document('dbmeeting_toscana20_p66', profile: 'dbmeeting')
    results = tsv_results(document)
    guests = results.select { |result| result.flags.map(&:code).include?(:out_of_race) }
    expect(guests.map(&:timing)).to eq(%w[01.57.91 02.19.27])
    expect(guests).to all(have_attributes(rank: nil, status: nil))
    expect(guests.map { |guest| [guest.swimmers.size, guest.laps.size] }).to eq([[4, 3], [4, 3]])
    expect(guests.flat_map(&:flags).find { |flag| flag.code == :out_of_race }.message).to eq('out of race: 0)')
    expect(document.flags.map(&:code)).not_to include(:unknown_line)
    expect(document.pages.map { |page| page.to_h.values_at(:words, :assigned_words) }).to all(satisfy { |words, assigned| words == assigned })
  end

  it 'never reads a bare "0" in the rank column as a guest row' do
    expect(PdfResults::RecordReader::FieldTypes.accepts?(:rank, '0')).to be(false)
  end

  # (0.20.47 final review) Toscana 2020 prints no laps line under its relays: the leg time in brackets after each member
  # is the only split of the relay. Before, those times were read and left out, the relay written with no lap.
  it 'reads the leg times printed with the members as the laps of a relay with no laps line (Toscana 2020 p. 66)', :aggregate_failures do
    document = tsv_document('dbmeeting_toscana20_p66', profile: 'dbmeeting')
    PdfResults::Validation.call(document, meeting_date: '2020-02-15')
    results = tsv_results(document)
    pisa = results.find { |result| result.relay_name == 'PISA ROAD RUNNERS CLUB ASD' }
    expect(pisa.laps.map { |lap| [lap.length, lap.timing, lap.delta, lap.solved] })
      .to eq([[50, nil, '00 29 24', true], [100, nil, '00 32 88', true], [150, nil, '00 32 81', true]])
    expect(results.map { |result| result.laps.size }).to all(eq(3))
    expect(results.flat_map(&:flags).map { |flag| flag.code.to_s }.grep(/ungrounded|lap/)).to be_empty
  end

  it 'keeps the packed laps of a relay printing a laps line, its leg times in brackets not read twice', :aggregate_failures do
    lucca = relay('dbmeeting_toscana24_p78', 'CIRCOLO NUOTO LUCCA')
    expect(lucca.laps.map(&:timing)).to all(be_present)
    expect(lucca.laps.size).to eq(3)
    expect(lucca.flags.map(&:code).grep(/lap/)).to be_empty
  end

  describe 'a page with an FG relay (Toscana 2024 p. 68)' do
    it 'reads the members of the out-of-race relay', :aggregate_failures do
      prato = relay('dbmeeting_toscana24_p68', 'POL. AMATORI PRATO ASD')
      expect(prato).to have_attributes(rank: nil, status: 'NC', status_text: 'FG', category: '100 - 119', timing: '02.05.29')
      expect(prato.flags.map(&:code)).to eq([:out_of_race])
      expect(prato.swimmers.map(&:name)).to eq(['PACITTO PERPIGLIA', 'MONACHELLO CASÀ', 'MASTROGIACOMO TIRINNANZI BARBAGALLO', 'MARINELLI PERSICHETTI'])
      expect(relays('dbmeeting_toscana24_p68').map { |result| result.swimmers.size }).to all(eq(4))
    end
  end
end

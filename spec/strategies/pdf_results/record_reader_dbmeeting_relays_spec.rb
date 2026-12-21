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

  # Page 23 of Il Piastrà 2026 cut before its last line ("26 10)", the rest of the last leg time of the page), and a
  # page 24 opening as DBMEETING prints a page inside a category: the event title, the heading of the current category
  # ("160 - 199", moved under the title) and the column header; then the rows the block gives (from the page 23 body
  # and its cut line), on page 24. Gives the parsed pages.
  def page_break
    header, *body = tsv_rows('dbmeeting_piastra26_p23')
    cut = body.select { |row| row[2] == '101' && row[4] == '1' }
    next_page = (page_head(body) + yield(body, cut)).map { |row| row.dup.tap { |copy| copy[1] = '24' } }
    parsed([header] + (body - cut) + next_page)
  end

  def tsv_rows(name) = Rails.root.join("spec/fixtures/pdf_results/tsv/#{name}.tsv").read.lines(chomp: true).map { |line| line.split("\t", -1) }

  def parsed(rows) = PdfResults::Geometry::WordSource.parse_tsv(rows.map { |row| row.join("\t") }.join("\n"))

  # The page row, the event title and the column header of page 23, with the "160 - 199" heading moved under the title.
  def page_head(body)
    head = body.select { |row| row[0] == '1' || row[7].to_f < 30 || row[7].to_f.between?(60, 70) }
    heading = body.select { |row| row[0] == '5' && row[7].to_f.between?(612, 624) }
    head + heading.map { |row| row.dup.tap { |copy| copy[7] = format('%.2f', copy[7].to_f - 571.79) } }
  end

  # The words of the first relay of page 23 that make it another relay (rank, code, time).
  def other_relay_word(text) = { '3)' => '5)', '961595' => '961596', '02.05.72' => '02.25.72' }.fetch(text, text)

  # (0.20.50) "26 10)" printed first on the next page: the rest of the leg time joins the open relay (the line above it
  # is the header; the title and the category heading printed again keep the relay open), neither a record of its own
  # nor an unknown line
  it 'reads no record from the rest of a time wrapped across a page break', :aggregate_failures do
    document = described_class.call(page_break { |_body, cut| cut.map { |row| row.dup.tap { |copy| copy[7] = '81.62' } } }, profile: 'dbmeeting')
    results = tsv_results(document)
    expect(results.size).to eq(14)
    expect(document.pages.map { |page| page.to_h.values_at(:words, :assigned_words) }).to all(satisfy { |words, assigned| words == assigned })
    expect((document.flags + results.flat_map(&:flags)).map(&:code)).not_to include(:unused_words, :spill, :unknown_line)
    expect(results.map(&:relay_name)).to all(be_present)
    expect(results.last.swimmers.map(&:name)).to eq(['CONCHIGLIA DIOTAIUTI', 'DIOTAIUTI POCCI', 'FERRERO MARTORANO', 'POCCI LIONETTI'])
  end

  # (0.20.52) the cut line dropped (the last member line ends page 23 on "(00", no rest printed), and page 24 opening on
  # another relay row ("5)" closes a bracket): that row prints a timing, so it opens a record of its own, never the
  # rest of a leg time
  it 'reads a relay row printed first on the next page after a member line left open', :aggregate_failures do
    other_relay = lambda do |body, _cut|
      body.select { |row| row[0] == '5' && row[7].to_f.between?(80, 100) } # (the first relay row and its member line)
          .map { |row| row.dup.tap { |copy| copy[11] = other_relay_word(copy[11]) } }
    end
    results = tsv_results(described_class.call(page_break(&other_relay), profile: 'dbmeeting'))
    expect(results.size).to eq(15)
    expect(results.last).to have_attributes(page: 24, rank: '5)', timing: '02.25.72')
    expect(results.last(2).map { |result| result.swimmers.size }).to eq([4, 4])

    # the same relay row printed on page 23 itself, right under the member line left open
    header, *body = tsv_rows('dbmeeting_piastra26_p23')
    cut = body.select { |row| row[2] == '101' && row[4] == '1' }
    shift = body.select { |row| row[0] == '5' && row[2] == '101' && row[4] == '0' }.map { |row| row[7].to_f }.max + 16 - 80.69
    below = other_relay.call(body, cut).map { |row| row.dup.tap { |copy| copy[7] = format('%.2f', copy[7].to_f + shift) }.tap { |copy| copy[2] = "700#{copy[2]}" } }
    same_page = parsed([header] + (body - cut) + below)
    same_page_results = tsv_results(described_class.call(same_page, profile: 'dbmeeting'))
    expect(same_page_results.last).to have_attributes(page: 23, rank: '5)', timing: '02.25.72')
    expect(same_page_results.last(2).map { |result| result.swimmers.size }).to eq([4, 4])
  end

  # Toscana 2020 p. 66: every relay whole, the guest ones (0.20.51) included, the rest of a wrapped time with its relay.
  it 'reads every relay of the page with its four members (Toscana 2020 p. 66)', :aggregate_failures do
    results = relays('dbmeeting_toscana20_p66')
    expect(results.size).to eq(18)
    expect(results.map(&:relay_name)).to all(be_present)
    expect(results.map { |result| result.swimmers.size }).to all(eq(4))
  end

  # (0.20.47, kept in 0.20.52) a relay row that opens no record (its rank made unreadable, as "0)" was before 0.20.51):
  # its lines stay unknown, and the rest of its last leg time, "27 34)", never starts a record under the rank column
  it 'reads no record from a wrapped time whose relay row was not read', :aggregate_failures do
    tsv = Rails.root.join('spec/fixtures/pdf_results/tsv/dbmeeting_toscana20_p66.tsv').read.gsub(/\t0\)$/, "\t§")
    document = described_class.call(PdfResults::Geometry::WordSource.parse_tsv(tsv), profile: 'dbmeeting')
    results = tsv_results(document)
    expect(results.size).to eq(16)
    expect(results.map(&:relay_name)).to all(be_present)
    expect(results.map { |result| result.swimmers.size }).to all(eq(4))
    expect(document.flags.map(&:message)).to include(a_string_starting_with('§'), '27 34)')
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

  # (0.20.52) a stray word printed in the rank cell after "0)": the row opens on the first word of the cell, so does its
  # out-of-race marker; a ranked row with one ("1) a") is never flagged
  it 'flags a guest relay with a stray word in its rank cell out of race, never a ranked one', :aggregate_failures do
    rows = tsv_rows('dbmeeting_toscana20_p66')
    ranks = rows.select { |row| row[0] == '5' && row[11].match?(/\A[01]\)\z/) && row[7].to_f.between?(230, 281) }
    ranks.each do |rank|
      rows.insert(rows.index(rank) + 1, rank.dup.tap { |copy| copy[6] = '37.80' }.tap { |copy| copy[8] = '2.50' }.tap { |copy| copy[11] = 'a' })
    end
    results = tsv_results(described_class.call(parsed(rows), profile: 'dbmeeting'))
    guest = results.find { |result| result.timing == '01.57.91' }
    expect(guest.flags.map { |flag| [flag.code, flag.message] }).to include([:out_of_race, 'out of race: 0)'], [:unused_words, 'unused: a'])
    expect(results[results.index(guest) + 1].flags.map(&:code)).not_to include(:out_of_race)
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

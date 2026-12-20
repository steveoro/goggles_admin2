# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::RecordReader, type: :strategy do
  let(:fixtures_dir) { Rails.root.join('spec/fixtures/pdf_results/tsv') }

  def pages_of(*names) = names.flat_map { |name| PdfResults::Geometry::WordSource.parse_tsv(File.read(fixtures_dir.join("#{name}.tsv"))) }

  def read(*names, **options) = described_class.call(pages_of(*names), **options)

  def results_of(document) = document.events.flat_map(&:results)

  def find_result(document, name) = results_of(document).find { |result| result.name == name || result.relay_name == name }

  def laps_of(result) = result.laps.map { |lap| [lap.length, lap.timing, lap.delta, lap.solved] }

  describe 'Calvino p1 (400 m heat sheet, laps on a delta row)' do
    subject(:document) { read('calvino_p1') }

    let(:guardascione) { results_of(document).first }

    it 'turns every rank anchor into a record' do
      lines = PdfResults::Geometry::LineBuilder.call(pages_of('calvino_p1').flatten)
      rank_lines = lines.count { |line| line.words.first.left < 35 && PdfResults::Tokens.rank(line.words.first.text) }
      expect(rank_lines).to eq(24)
      expect(document.pages.first.to_h).to eq(page: 1, profile_id: 'fin', words: 465, assigned_words: 465, anchors: 24, records: 24)
      expect(results_of(document).size).to eq(24)
      expect(document.profile_id).to eq('fin')
      expect(document.profile_version).to eq(8)
    end

    it 'reads the first swimmer: stacked name and team, category from NAZ, heat from the section' do
      expect(guardascione.to_h.except(:words, :laps, :flags, :swimmers)).to eq(
        page: 1, rank: '1', status: nil, status_text: nil, dsq_reason: nil, name: 'GUARDASCIONE Vincenzo', relay_name: nil, year: '2005',
        gender: 'M', nation: nil, category: '20M', team: 'C.S.Portici asd', timing: "4'43.38", score: nil, lane: '3',
        heat: '1', heat_rank: nil, badge_code: nil
      )
      expect(laps_of(guardascione)).to eq(
        [[100, "1'08.08", "1'08.08", true], [200, "2'20.38", "1'12.30", true], [300, "3'32.95", "1'12.57", true]]
      )
      expect(guardascione.words.map(&:text)).to include('GUARDASCIONE', "1'10.43", 'C.S.Portici')
      expect(guardascione.flags).to be_empty
    end

    it 'reads the event, the heats and the meeting header' do
      event = document.events.first
      expect([event.title, event.length, event.stroke, event.relay]).to eq(['400 m Stile Libero - Master Mixed', '400', 'SL', false])
      expect(event.results.map(&:heat).tally).to eq('1' => 8, '2' => 8, '3' => 8)
      expect(document.meeting.to_h).to eq(
        name: 'XVII Memorial F.Calvino 2° Edizione Circuito Supermaster', date: nil, place: 'Centro Federale Napoli', pool_length: '50'
      )
      expect(document.flags.map(&:code)).to eq([:heat_ranks])
    end

    it 'keeps the bands of the last header on a page with no header' do
      words = pages_of('calvino_p1').first
      split = PdfResults::Geometry::LineBuilder.call(words).find { |line| line.text.start_with?('Serie 2') }.words.first.top - 1
      pages = words.partition { |word| word.top < split }.then { |above, below| [above, below.map { |word| word.with(page: 2) }] }
      document_split = described_class.call(pages)

      expect(document_split.pages.map { |stat| [stat.page, stat.anchors, stat.records, stat.words == stat.assigned_words] })
        .to eq([[1, 8, 8, true], [2, 16, 16, true]])
      comparable = ->(doc) { results_of(doc).map { |result| result.to_h.except(:page, :words) } }
      expect(comparable.call(document_split)).to eq(comparable.call(document))
    end
  end

  describe 'Calvino p7 (relays with swimmer rows, NON CLASSIFICATI)' do
    subject(:document) { read('calvino_p7') }

    it 'gives five relay results of four swimmers each' do
      results = results_of(document)
      expect(results.size).to eq(5)
      expect(results.map { |result| result.swimmers.size }).to eq([4, 4, 4, 4, 4])
      expect(results.map(&:relay_name)).to start_with('Poseidon 2.0 ssd', 'Nantes Club Vomero')
      expect(results.first.to_h.slice(:rank, :category, :gender, :team, :timing, :lane, :heat, :name)).to eq(
        rank: '1', category: '100', gender: 'X', team: 'Poseidon 2.0 ssd', timing: "2'07.87", lane: '3', heat: 'unica', name: nil
      )
      expect(results.first.swimmers.first.to_h).to eq(name: 'MOLINARO Carlo', year: '1994', gender: 'M', category: '30M', nation: nil)
      expect(document.pages.first.to_h.values_at(:words, :assigned_words, :anchors, :records)).to eq([200, 200, 5, 5])
    end

    it 'reads the unranked relays: the DSQ with its note, the no-show' do
      dsq, no_show = results_of(document).last(2)
      expect(dsq.to_h.slice(:rank, :status, :dsq_reason, :timing, :lane)).to eq(
        rank: nil, status: 'DSQ', dsq_reason: "1° Cambio anticipato (2'02.76)", timing: nil, lane: '5'
      )
      expect(no_show.status).to eq('DNS')
      expect(dsq.flags + no_show.flags).to be_empty
    end
  end

  describe 'Lazio riepilogo (category sections, three-line records)' do
    it 'reads p1: category sections MASTER 20F..., heat, lane and heat position columns' do
      document = read('lazio_p1')
      first = results_of(document).first
      expect(first.to_h.slice(:rank, :name, :nation, :year, :team, :category, :gender, :heat, :lane, :heat_rank, :timing, :score)).to eq(
        rank: '1', name: 'MELCHIONDA Luna Costanza', nation: 'ITA', year: '2003', team: 'Villa Aurelia SC', category: '20F',
        gender: 'F', heat: '3', lane: '7', heat_rank: '3..', timing: "10'40.00", score: '815.97'
      )
      expect(find_result(document, 'AMICIZIA Sara').to_h.slice(:team, :heat)).to eq(team: 'Forum Sport Center', heat: '13')
      expect(results_of(document).map(&:category).uniq.first(3)).to eq(%w[20F 20M 25F])
      expect(document.pages.first.to_h.values_at(:words, :assigned_words, :anchors, :records)).to eq([570, 570, 39, 39])
    end

    it 'reads p6: rank and name, then team and year, then time and points' do
      document = read('lazio_p6')
      expect(results_of(document).first.to_h.slice(:rank, :name, :nation, :team, :year, :timing, :score, :category, :gender)).to eq(
        rank: '1', name: "CALO' Manuel", nation: 'ITA', team: 'Nautilus ssd', year: '1994', timing: "24'09.60", score: '681.92',
        category: '30M', gender: 'M'
      )
      expect(results_of(document).size).to eq(16)
      expect(results_of(document).flat_map(&:flags)).to be_empty
      expect(document.pages.first.to_h.values_at(:words, :assigned_words, :anchors, :records)).to eq([193, 193, 16, 16])
      expect(document.flags.map(&:code)).to eq([:no_event]) # its title is on p5
      expect(document.meeting.place).to eq('Anzio')
      expect(document.meeting.date).to eq('2026-11-08') # "31-08/10-11/2026": 31 Oct to 8 Nov, the last day
    end
  end

  describe 'Campania p1 + p2 (800 m heats going on over the page break)' do
    subject(:document) { read('campania_p1', 'campania_p2') }

    it 'carries the event and the heat over to the next page, where the laps have no labels' do
      expect(document.events.size).to eq(1)
      cristiano = find_result(document, 'CRISTIANO Giuseppina')
      expect(cristiano.to_h.slice(:page, :rank, :heat, :timing)).to eq(page: 2, rank: '5', heat: '5 SX', timing: "14'47.20")
      expect(cristiano.laps.map(&:length)).to eq([100, 200, 300, 400, 500, 600, 700])
      expect(cristiano.laps).to all(have_attributes(solved: true))
      expect(document.pages.map { |stat| stat.to_h.values_at(:anchors, :records) }).to eq([[21, 21], [24, 24]])
      expect(document.pages).to all(satisfy { |stat| stat.words == stat.assigned_words })
    end

    it 'reads an unranked row whose team is printed on the rank line (spilled, flagged)' do
      giuga = find_result(document, 'GIUGA Floriana')
      expect(giuga.to_h.slice(:rank, :status, :lane, :nation, :team, :heat)).to eq(
        rank: nil, status: 'DNS', lane: '7', nation: 'ITA', team: 'Ecumano Space Pool & Fitness ss', heat: '5 DX'
      )
      expect(giuga.flags.map(&:code)).to eq([:spill])
    end

    it 'flags a row with missing cells instead of guessing' do
      chiarolanza = find_result(document, 'CHIAROLANZA Sara')
      expect(chiarolanza.timing).to eq("14'56.90")
      expect(chiarolanza.flags.map(&:code)).to include(:lap_unplaced)
      expect(chiarolanza.flags.map(&:page).uniq).to eq([2])
    end
  end

  describe 'Campania p8 (1500 m, four-line records, stacked lap labels)' do
    subject(:document) { read('campania_p8') }

    it 'reads 14 laps per swimmer from two pairs of lap rows' do
      pezzoli = results_of(document).first
      expect(pezzoli.to_h.slice(:rank, :name, :year, :nation, :team, :timing, :heat)).to eq(
        rank: '1', name: 'PEZZOLI Rinaldo', year: '1952', nation: 'ITA', team: "Club L 'Aquila Nuoto", timing: "29'43.90", heat: '5 SX'
      )
      expect(pezzoli.laps.map(&:length)).to eq((1..14).map { |index| index * 100 })
      expect(pezzoli.laps).to all(have_attributes(solved: true))
      expect(pezzoli.laps.last.to_h).to eq(length: 1400, timing: "27'46.80", delta: "2'01.00", solved: true)
      expect(pezzoli.nation).to eq('ITA')
      expect(pezzoli.flags).to be_empty # the nation printed under the 100 m label goes to NAZ, stacked under ANNO
    end

    it 'splits the nation from the team on an unranked row' do
      pettolino = find_result(document, 'PETTOLINO Savino')
      expect(pettolino.to_h.slice(:status, :lane, :year, :nation, :team)).to eq(
        status: 'DNS', lane: '4', year: '1966', nation: 'ITA', team: 'Acsd Pentotary - Foggia'
      )
      expect(pettolino.flags.map(&:message)).to eq(['moved: Acsd Pentotary - Foggia -> COGNOME E NOME']) # the team: a real move
      expect(document.pages.first.to_h.values_at(:words, :assigned_words, :anchors, :records)).to eq([549, 549, 14, 14])
    end
  end

  describe 'Sardinia p28 (riepilogo with DSQ notes and NON CLASSIFICATI rows)' do
    subject(:document) { read('sardinia_p28') }

    it 'gives the DSQ reasons and the unranked rows' do
      unranked = results_of(document).last(4)
      expect(unranked.map { |result| result.to_h.values_at(:name, :status, :dsq_reason, :lane) }).to eq(
        [
          ['DETTORI Stefano', 'DSQ', 'Arrivo irregolare frazione rana', '2'],
          ['LOBINA Angelo', 'DSQ', 'Arrivo irregolare frazione dorso', '7'],
          ['PILLONI Stefano', 'NC', nil, '0'],
          ['VACCA Pier Luigi', 'NC', nil, '0']
        ]
      )
      expect(unranked.flat_map(&:flags)).to be_empty
      expect(document.pages.first.to_h.values_at(:words, :assigned_words, :anchors, :records)).to eq([456, 456, 32, 32])
    end
  end

  describe 'Sardinia p5 (50 m heat sheet: the header says ANNO NAZ, the rows print the nation first)' do
    subject(:document) { read('sardinia_p5') }

    # "LOPIS Gaia   ITA   2006": the nation sits under the end of the name column, the year under ANNO / NAZ
    it 'takes the nation code standing apart at the end of the name as the nation, without a flag', :aggregate_failures do
      results = results_of(document)
      expect(results.size).to eq(20)
      expect(results.map(&:nation).uniq).to eq(['ITA'])
      expect(results.map(&:name)).to all(satisfy { |name| !name.end_with?(' ITA') })
      expect(results.map(&:year)).to all(match(/\A(?:19|20)\d{2}\z/))
      expect(results.first.to_h.slice(:rank, :lane, :heat, :name, :year, :nation, :gender, :team, :timing)).to eq(
        rank: '1', lane: '4', heat: '1', name: 'LOPIS Gaia', year: '2006', nation: 'ITA', gender: 'F', team: 'Acqua Sport ssd - Cagliari',
        timing: '33.21'
      )
      expect(results.flat_map(&:flags)).to be_empty
      expect(document.pages.first.to_h.values_at(:words, :assigned_words, :anchors, :records)).to eq([284, 284, 20, 20])
    end

    it 'also when a long given name runs into the nation box (overlapping boxes are two columns)' do
      ampatzopoulou = find_result(document, 'AMPATZOPOULOU AMPATZOGL.')
      expect(ampatzopoulou.to_h.slice(:rank, :year, :nation, :timing)).to eq(rank: '2', year: '1985', nation: 'ITA', timing: '58.94')
    end

    it 'reads the unranked rows of the heats the same way' do
      expect(find_result(document, 'ONANO Daniela').to_h.slice(:status, :lane, :heat, :year, :nation)).to eq(
        status: 'DNS', lane: '5', heat: '3', year: '1962', nation: 'ITA'
      )
    end

    it 'keeps a nation-like last word printed at word distance in the name (a last name such as "DAL ZOT")' do
      words = pages_of('sardinia_p5').first
      gaia = words.find { |word| word.text == 'Gaia' }
      nation = words.find { |word| word.text == 'ITA' && (word.top - gaia.top).abs < 2 }
      moved = words.map { |word| word.equal?(nation) ? word.with(left: gaia.right + 2.1) : word }
      lopis = results_of(described_class.call([moved])).first
      expect(lopis.to_h.slice(:name, :nation)).to eq(name: 'LOPIS Gaia ITA', nation: nil)
    end
  end

  describe 'Flegreo p5 + p6 (a relay broken by the page break)' do
    it 'goes on with the swimmer rows printed on the next page' do
      document = read('flegreo_p5', 'flegreo_p6')
      broken = results_of(document)[-2]
      expect(broken.swimmers.map(&:name)).to eq(['FORNO Andrea', 'ROMANO Domenico', 'IZZO Alex', 'DEL GIUDICE Giuseppe'])
      expect(broken.words.map(&:page).uniq).to eq([5, 6])
      expect(document.pages.map { |stat| stat.to_h.values_at(:words, :assigned_words, :anchors, :records) }).to eq([[353, 353, 12, 12], [75, 75, 1, 1]])
      expect(document.flags.map(&:code)).to eq([:heat_ranks])
      marked = results_of(document).select { |result| result.flags.map(&:code).include?(:out_of_race) }
      expect(marked.map { |result| [result.page, result.relay_name] }).to eq([[5, 'Sintesi ssd'], [6, 'Sintesi ssd']])
    end

    it 'flags the orphan swimmer rows as unknown lines when the page is read alone, without raising' do
      document = read('flegreo_p6')
      expect(document.flags.map(&:code)).to eq(%i[unknown_line unknown_line unknown_line no_event])
      expect(document.flags.first.message).to eq('ROMANO Domenico 1973 50M')
      expect(document.pages.first.to_h.values_at(:words, :assigned_words)).to eq([75, 62])
      relay = results_of(document).first
      expect(relay.to_h.slice(:status, :dsq_reason, :relay_name, :category)).to eq(
        status: 'DSQ', dsq_reason: "1° Cambio anticipato (3'15.05)", relay_name: 'Sintesi ssd', category: '120'
      )
      # "FC" (fuori concorso), printed under ANNO: a marker, counted as assigned, neither a spill nor unused (the lap
      # lengths are unknown with no event title on the page)
      expect(relay.flags.map { |flag| [flag.code, flag.message, flag.severity] }).to eq(
        [[:lap_lengths, 'lap lengths unknown for 2 laps of ? m', :warn], [:out_of_race, 'out of race: FC', :warn]]
      )
      expect(relay.words.map(&:text)).to include('FC')
    end
  end

  describe PdfResults::RecordReader::MeetingReader do
    let(:profile) { PdfResults::ProfileRegistry.find('fin') }

    def date_from(text)
      reader = described_class.new([], profile:, first_header: nil)
      reader.place!(PdfResults::Profile.match(profile.meeting_place_date, text))
      reader.meeting.date
    end

    it 'keeps a date whose 4-digit year is printed, a range giving its last day' do
      expect(date_from('Anzio, 31-08/10-11/2026')).to eq('2026-11-08')
      expect(date_from('Cagliari - Terramaini / 22 novembre 2026')).to eq('2026-11-22')
    end

    it 'drops a date read from a day/month pair with no year (Parser::SessionDate takes a number for a 2-digit year)' do
      expect(PdfResults::Titles.meeting_date('31-08/10-11')).to eq('2010-08-31')
      expect(date_from('Anzio, 31-08/10-11')).to be_nil
      expect(date_from('Centro Federale Napoli | 1 Novembre')).to be_nil
    end
  end

  describe 'robustness' do
    it 'flags a page no profile matches and never raises on empty pages' do
      stray = [PdfResults::Geometry::Word.new(page: 1, left: 10, top: 10, width: 20, height: 8, text: 'Hello')]
      document = described_class.call([stray, []])
      expect(document.flags.map(&:code)).to eq(%i[no_profile no_profile])
      expect(document.pages.map(&:to_h)).to eq(
        [
          { page: 1, profile_id: nil, words: 1, assigned_words: 0, anchors: 0, records: 0 },
          { page: 2, profile_id: nil, words: 0, assigned_words: 0, anchors: 0, records: 0 }
        ]
      )
      expect(document.events).to be_empty
      expect(document.profile_id).to be_nil
    end

    it 'reads a page with a forced profile (by id) and keeps the profile of the previous page' do
      document = described_class.call(pages_of('calvino_p1'), profile: 'fin')
      expect(document.profile_id).to eq('fin')
      expect(results_of(document).size).to eq(24)
    end
  end

  describe PdfResults::RecordReader::EventBook do
    subject(:book) { described_class.new }

    let(:info) { { length: '100', stroke: 'SL', gender: 'M', relay: false } }

    def result(**fields) = PdfResults::Records::Result.new(page: 1, laps: [], swimmers: [], words: [], flags: [], **fields)

    describe 'a swimmer name the heat sheets cut short (FICR prints about 20 characters there, its riepilogo the whole name)' do
      let(:whole) { [FFaker::NameIT.last_name, *Array.new(3) { FFaker::NameIT.first_name }].join(' ').upcase }
      let(:cut) { whole[0, whole.size - 4].rstrip }

      it 'merges the riepilogo copy into the heat-sheet copy, keeping the whole name', :aggregate_failures do
        event = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(event, result(rank: '1', name: cut, year: '1980', timing: '1:05.30', heat: '3', lane: '4'), summary: false)
        again = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(again, result(rank: '2', name: whole, year: '1980', timing: '1:05.30', heat: '3', lane: '4', category: 'M45'), summary: true)
        expect(event.results.map { |swim| swim.to_h.slice(:name, :rank, :heat_rank, :category) }).to eq(
          [{ name: whole, rank: '2', heat_rank: '1', category: 'M45' }]
        )
      end

      it 'merges the heat-sheet copy into the riepilogo copy printed first, keeping the whole name', :aggregate_failures do
        event = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(event, result(rank: '2', name: whole, year: '1980', timing: '1:05.30', heat: '3', lane: '4', category: 'M45'), summary: true)
        again = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(again, result(rank: '1', name: cut, year: '1980', timing: '1:05.30', heat: '3', lane: '4'), summary: false)
        expect(event.results.map { |swim| swim.to_h.slice(:name, :rank, :heat_rank) }).to eq([{ name: whole, rank: '2', heat_rank: '1' }])
      end

      it 'merges the heat-sheet copy of a relay whose team name is cut short, keeping the whole name and the swimmers', :aggregate_failures do
        relay_info = { length: '200', stroke: 'SL', gender: 'X', relay: true }
        team = "#{FFaker::NameIT.last_name} NUOTO MASTER SPORT".upcase
        swimmers = Array.new(4) { |i| PdfResults::Records::RelaySwimmer.new(name: "#{FFaker::NameIT.last_name} #{i}".upcase, year: '1980') }
        event = book.open('4x50 m Stile Libero - Master Misti', relay_info)
        book.add(event, result(rank: '3', relay_name: team, team:, timing: '2:00.57', heat: '2', lane: '5', category: '160-199'), summary: true)
        again = book.open('4x50 m Stile Libero - Master Misti', relay_info)
        book.add(again, result(rank: '1', relay_name: team[0, 20], team: team[0, 20], timing: '2:00.57', lane: '5', swimmers:), summary: false)
        expect(event.results.map { |relay| [relay.relay_name, relay.team, relay.rank, relay.heat_rank, relay.swimmers.size] }).to eq([[team, team, '3', '1', 4]])
      end

      it 'merges a relay printed in three listings into one (Lombardia 2026: the riepilogo twice, then the heat sheet)', :aggregate_failures do
        relay_info = { length: '200', stroke: 'MI', gender: 'X', relay: true }
        team = "#{FFaker::NameIT.last_name} NUOTO ASD".upcase
        swimmers = Array.new(4) { |i| PdfResults::Records::RelaySwimmer.new(name: "#{FFaker::NameIT.last_name} #{i}".upcase, year: '1980') }
        2.times do
          listing = book.open('4X50m Misti Master Misti', relay_info)
          book.add(listing, result(rank: '2', relay_name: team, team:, timing: '2:07.20', heat: '3', lane: '7', heat_rank: '8', category: '160-199'), summary: true)
        end
        heats = book.open('4X50m Misti Master Misti', relay_info)
        book.add(heats, result(rank: '8', relay_name: team, team:, timing: '2:07.20', heat: '03', lane: '7', swimmers:), summary: false)
        expect(heats.results.map { |relay| [relay.rank, relay.heat_rank, relay.swimmers.size] }).to eq([['2', '8', 4]])
      end

      it 'keeps apart two no-show relays of one club, which no time tells apart (Lazio 2026)' do
        relay_info = { length: '200', stroke: 'SL', gender: 'X', relay: true }
        team = "#{FFaker::NameIT.last_name} SSD".upcase
        summary = book.open('4X50m Stile Libero Master Misti', relay_info)
        book.add(summary, result(relay_name: team, team:, status: 'NC', category: '120-159'), summary: true)
        heat_two = book.open('4X50m Stile Libero Master Misti', relay_info)
        book.add(heat_two, result(relay_name: team, team:, status: 'NC', heat: '2', lane: '3'), summary: false)
        heat_five = book.open('4X50m Stile Libero Master Misti', relay_info)
        book.add(heat_five, result(relay_name: team, team:, status: 'NC', heat: '5', lane: '6'), summary: false)
        expect(summary.results.map(&:heat)).to eq(%w[2 5])
      end

      it 'keeps a relay apart from a no-show relay of its club printed in another lane with its splits (Christmas Swim 2026)' do
        relay_info = { length: '200', stroke: 'SL', gender: 'F', relay: true }
        team = "#{FFaker::NameIT.last_name} SSD".upcase
        heats = book.open('4X50m Stile Libero Master Femminili', relay_info)
        book.add(heats, result(rank: '1', relay_name: team, team:, timing: '3:18.60', heat: '02', lane: '5'), summary: false)
        book.add(heats, result(relay_name: team, team:, status: 'DNS', timing: '3:18.60', heat: '02', lane: '4'), summary: false)
        summary = book.open('4X50m Stile Libero Master Femminili', relay_info)
        book.add(summary, result(relay_name: team, team:, status: 'DNS', timing: '3:18.60', heat: '2', lane: '4', category: '120-159'), summary: true)
        book.add(summary, result(rank: '2', relay_name: team, team:, timing: '3:18.60', heat: '2', lane: '5', category: '160-199'), summary: true)
        expect(heats.results.map { |relay| relay.to_h.slice(:rank, :status, :lane, :category) }).to eq(
          [{ rank: '2', status: nil, lane: '5', category: '160-199' }, { rank: nil, status: 'DNS', lane: '4', category: '120-159' }]
        )
      end

      it 'keeps two no-show relays of one club printed in one listing in two lanes (Lombardia 2026)' do
        relay_info = { length: '200', stroke: 'MI', gender: 'X', relay: true }
        team = "#{FFaker::NameIT.last_name} NUOTO".upcase
        heats = book.open('4X50m Misti Master Misti', relay_info)
        book.add(heats, result(relay_name: team, team:, status: 'DNS', heat: '1', lane: '5'), summary: false)
        book.add(heats, result(relay_name: team, team:, status: 'DNS', heat: '14', lane: '6'), summary: false)
        expect(heats.results.map { |relay| [relay.heat, relay.lane] }).to eq([%w[1 5], %w[14 6]])
      end

      it 'keeps apart two no-show relays of one club in the same lane of two categories (Lazio 2026, riepilogo printed twice)' do
        relay_info = { length: '200', stroke: 'SL', gender: 'M', relay: true }
        team = "#{FFaker::NameIT.last_name} SSD".upcase
        first = book.open('4x50 m Stile Libero - ASSOLUTI MASCHI', relay_info)
        book.add(first, result(relay_name: team, team:, status: 'NC', lane: '6', category: '100'), summary: true)
        book.add(first, result(relay_name: team, team:, status: 'NC', lane: '6', category: '160'), summary: true)
        again = book.open('4x50 m Stile Libero - ASSOLUTI MASCHI', relay_info)
        book.add(again, result(relay_name: team, team:, status: 'NC', lane: '6', category: '100'), summary: true)
        book.add(again, result(relay_name: team, team:, status: 'NC', lane: '6', category: '160'), summary: true)
        expect(first.results.map(&:category)).to eq(%w[100 160])
      end

      it 'keeps a timed relay printed again under another category once (Piemonte 2026 "ASSOLUTA" ranking)' do
        relay_info = { length: '200', stroke: 'SL', gender: 'F', relay: true }
        team = "#{FFaker::NameIT.last_name} NUOTO".upcase
        listing = book.open('4x50 m Stile Libero - Master Femmine', relay_info)
        book.add(listing, result(rank: '1', relay_name: team, team:, timing: '2:02.00', category: '100F'), summary: true)
        book.add(listing, result(relay_name: team, team:, timing: '2:02.00', status: 'NC', lane: '2', category: '80F'), summary: true)
        expect(listing.results.map { |relay| [relay.rank, relay.category] }).to eq([%w[1 100F]])
      end

      it 'merges a disqualified swim printed with its time in the heat sheet and without it in the riepilogo' do
        event = book.open('100 m Rana - Master Misti', info)
        book.add(event, result(name: whole, year: '1985', timing: '1:53.34', status: 'DSQ', heat: '3', lane: '4'), summary: false)
        again = book.open('100 m Rana - Master Misti', info)
        book.add(again, result(name: whole, year: '1985', status: 'DSQ', heat: '3', lane: '4', category: 'M40'), summary: true)
        expect(event.results.map { |swim| swim.to_h.slice(:timing, :status, :category) }).to eq([{ timing: '1:53.34', status: 'DSQ', category: 'M40' }])
      end

      it 'merges a disqualified relay printed without its time in the riepilogo and with it in the heat sheet (Lombardia 2026)' do
        relay_info = { length: '200', stroke: 'MI', gender: 'X', relay: true }
        team = "#{FFaker::NameIT.last_name} NUOTO".upcase
        summary = book.open('4X50m Misti Master Misti', relay_info)
        book.add(summary, result(relay_name: team, team:, status: 'DSQ', heat: '2', lane: '0', category: '80-99'), summary: true)
        heats = book.open('4X50m Misti Master Misti', relay_info)
        book.add(heats, result(relay_name: team, team:, timing: '2:01.66', status: 'DSQ', heat: '02', lane: '0'), summary: false)
        expect(summary.results.map { |relay| [relay.timing, relay.status, relay.category] }).to eq([['2:01.66', 'DSQ', '80-99']])
      end

      it 'keeps apart a disqualified swim printed with and without a time when no lane confirms it' do
        event = book.open('100 m Rana - Master Misti', info)
        book.add(event, result(name: whole, year: '1985', timing: '1:53.34', status: 'DSQ', heat: '3'), summary: false)
        again = book.open('100 m Rana - Master Misti', info)
        book.add(again, result(name: whole, year: '1985', status: 'DSQ', category: 'M40'), summary: true)
        expect(event.results.size).to eq(2)
      end

      it 'takes a cut name for a no-show printed in the same lane of both listings' do
        event = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(event, result(name: cut, year: '1980', status: 'DNS', heat: '3', lane: '4'), summary: false)
        again = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(again, result(name: whole, year: '1980', status: 'DNS', heat: '3', lane: '4', category: 'M45'), summary: true)
        expect(event.results.map(&:name)).to eq([whole])
      end

      it 'keeps an upper-case team without a lower-case label glued to one copy (Pavia 2026: "... SSD frazionista")' do
        relay_info = { length: '200', stroke: 'MI', gender: 'X', relay: true }
        team = "#{FFaker::NameIT.last_name} SPORT CLUB SSD".upcase
        summary = book.open('4X50m Misti Master Misti', relay_info)
        book.add(summary, result(relay_name: team, team:, status: 'DSQ', lane: '3', category: '240-279'), summary: true)
        heats = book.open('4X50m Misti Master Misti', relay_info)
        book.add(heats, result(relay_name: team, team: "#{team} frazionista", timing: '2:31.20', status: 'DSQ', lane: '3'), summary: false)
        expect(summary.results.map(&:team)).to eq([team])
      end

      it 'completes a team cut inside a word without the label glued to the longer copy (SNEF 2026: "... MGM S frazionista")' do
        relay_info = { length: '200', stroke: 'MI', gender: 'M', relay: true }
        team = "#{FFaker::NameIT.last_name} NUOTO MGM".upcase
        summary = book.open('4X50m Misti Master Maschi', relay_info)
        book.add(summary, result(relay_name: "#{team} SPORT", team: "#{team} S frazionista", status: 'DSQ', lane: '8', category: '200-239'), summary: true)
        heats = book.open('4X50m Misti Master Maschi', relay_info)
        book.add(heats, result(relay_name: team[0..-2], team: team[0..-2], timing: '2:36.56', status: 'DSQ', lane: '8'), summary: false)
        expect(summary.results.map { |relay| [relay.relay_name, relay.team] }).to eq([["#{team} SPORT", "#{team} S"]])
      end

      it 'keeps the whole team when the heat sheets cut it inside a number' do
        team = 'RHODIUGIUM NUOTO 2006 S.S.D.'
        event = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(event, result(rank: '2', name: whole, year: '1980', timing: '1:05.30', team:, category: 'M45'), summary: true)
        again = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(again, result(rank: '1', name: whole, year: '1980', timing: '1:05.30', team: team[0, 20], heat: '3'), summary: false)
        expect(event.results.map(&:team)).to eq([team])
      end

      it 'keeps the whole team when what the heat sheets cut off reads as a status ("SPO" + "RT")' do
        team = 'NUOTATORI MASTER SPORT'
        event = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(event, result(rank: '2', name: whole, year: '1980', timing: '1:05.30', team:, category: 'M45'), summary: true)
        again = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(again, result(rank: '1', name: whole, year: '1980', timing: '1:05.30', team: team[0, 20], heat: '3'), summary: false)
        expect(event.results.map(&:team)).to eq([team])
      end

      it 'does not take a cut name for a no-show (no time to confirm it)' do
        event = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(event, result(name: cut, year: '1980', status: 'DNS', heat: '3'), summary: false)
        again = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(again, result(name: whole, year: '1980', status: 'DNS', category: 'M45'), summary: true)
        expect(event.results.map(&:name)).to eq([cut, whole])
      end

      it 'keeps the name without a category code glued to one copy (Sicilia 2026: "... 81M")' do
        event = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(event, result(rank: '3', name: "#{whole} 81M", year: '1943', timing: '1:25.30', heat: '1'), summary: false)
        again = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(again, result(rank: '1', name: whole, year: '1943', timing: '1:25.30', category: 'M80'), summary: true)
        expect(event.results.map(&:name)).to eq([whole])
      end

      it 'keeps the name without an out-of-race marker glued to one copy (Friuli 2025: "... FC")' do
        event = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(event, result(rank: '2', name: whole, year: '1968', timing: '1:05.30', heat: '2'), summary: false)
        again = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(again, result(name: "#{whole} FC", year: '1968', timing: '1:05.30', category: 'M55'), summary: true)
        expect(event.results.map(&:name)).to eq([whole])
      end

      it 'does not take a name shorter than 8 characters for a cut one' do
        event = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(event, result(rank: '1', name: whole[0, 7], year: '1980', timing: '1:05.30', heat: '3'), summary: false)
        again = book.open('100 m Stile Libero - Master Maschi', info)
        book.add(again, result(rank: '2', name: whole, year: '1980', timing: '1:05.30', category: 'M45'), summary: true)
        expect(event.results.map(&:name)).to eq([whole[0, 7], whole])
      end
    end

    it 'merges the summary listing of an event into its heat listing' do
      event = book.open('100 m Stile Libero - Master Maschi', info)
      book.add(event, result(rank: '2', name: 'ROSSI Marco', year: '1998', timing: '59.10', heat: '1', lane: '4',
                             laps: [PdfResults::Records::Lap.new(length: 50, timing: '28.00', delta: '28.00', solved: true)]), summary: false)
      book.add(event, result(rank: '1', name: 'BIANCHI Luca', year: '1990', timing: '58.00', heat: '2', lane: '4'), summary: false)
      again = book.open('100 m Stile Libero - Master Maschi', info)
      book.add(again, result(rank: '3', name: 'ROSSI Marco', year: '1998', timing: '59.10', category: '25M', score: '800.0'), summary: true)

      expect(again).to be(event)
      expect(event.results.size).to eq(2)
      rossi = event.results.first
      expect(rossi.to_h.slice(:rank, :heat_rank, :heat, :lane, :category, :score)).to eq(
        rank: '3', heat_rank: '2', heat: '1', lane: '4', category: '25M', score: '800.0'
      )
      expect(rossi.laps.size).to eq(1)
      expect(book.finish.flags).to be_empty
    end

    def lap(length, timing) = PdfResults::Records::Lap.new(length:, timing:, delta: nil, solved: false)

    it 'never merges two results of the same name and time whose laps differ (two relays of one club)' do
      relay_info = info.merge(length: '4x50', relay: true, gender: 'X')
      event = book.open('4x50 m Misti', relay_info)
      first = result(relay_name: 'NUOTO CLUB', timing: '2:53.55', category: 'Master Misti 120 - 159', laps: [lap(50, '49.67')])
      book.add(event, first, summary: false)
      book.add(book.open('4x50 m Misti', relay_info),
               result(relay_name: 'NUOTO CLUB', timing: '2:53.55', category: 'Master Misti 160 - 199', laps: [lap(50, '40.67')]), summary: false)
      book.add(event, result(relay_name: 'NUOTO CLUB', timing: '2:53.55', laps: [lap(100, '1:41.66')]), summary: false)
      expect(event.results.map(&:category)).to eq(['Master Misti 120 - 159', 'Master Misti 160 - 199'])
      expect(book.finish.flags.map(&:code)).to eq([:repeated])
    end

    # FIN Ostia 2026 prints its 100 m Misti pages twice; a disqualified swimmer has two splits and no final time, so the
    # length of neither lap is known.
    it 'merges a swim printed again whose laps have no known length, comparing those laps in order' do
      event = book.open('100 m Misti - ASSOLUTI MASCHI', info)
      laps = -> { [lap(nil, '41.80'), lap(nil, '46.00')] }
      book.add(event, result(name: 'ROSSI Marco', year: '1966', status: 'DSQ', category: '60M', laps: laps.call), summary: true)
      book.add(book.open('100 m Misti - ASSOLUTI MASCHI', info),
               result(name: 'ROSSI Marco', year: '1966', status: 'DSQ', category: '60M', laps: laps.call), summary: true)
      expect(event.results.size).to eq(1)
    end

    it 'never merges two swims whose laps of unknown length differ in order' do
      event = book.open('100 m Misti - ASSOLUTI MASCHI', info)
      book.add(event, result(name: 'ROSSI Marco', year: '1966', status: 'DSQ', laps: [lap(nil, '41.80'), lap(nil, '46.00')]), summary: true)
      book.add(book.open('100 m Misti - ASSOLUTI MASCHI', info),
               result(name: 'ROSSI Marco', year: '1966', status: 'DSQ', laps: [lap(nil, '46.00'), lap(nil, '41.80')]), summary: true)
      expect(event.results.size).to eq(2)
    end

    it 'keeps one copy of a swim printed twice in a listing, preferring the heading that tells the gender' do
      event = book.open('200 m Dorso Master Misti', info.merge(gender: 'X'))
      book.add(event, result(rank: '2', name: 'MERCATI GHERARDO', year: '1939', timing: '6:57.52', category: 'M80 Master Misti 80 - 99'), summary: false)
      book.add(event, result(rank: '1', name: 'MERCATI GHERARDO', year: '1939', timing: '6:57.52', gender: 'M', category: 'M85 Master Maschi 85 - 89'),
               summary: false)
      book.add(event, result(rank: '1', name: 'MERCATI GHERARDO', year: '1939', timing: '6:57.52', gender: 'M', category: 'M85'), summary: false)
      expect(event.results.map { |kept| kept.to_h.values_at(:rank, :category) }).to eq([['1', 'M85 Master Maschi 85 - 89']])
      expect(book.finish.flags.map(&:message)).to eq(
        ['200 m Dorso Master Misti: MERCATI GHERARDO printed again (M80 Master Misti 80 - 99), left out',
         '200 m Dorso Master Misti: MERCATI GHERARDO printed again (M85), left out']
      )
    end

    it 'gives the category and gender of a gendered heading to a match of an earlier listing printed under a mixed one' do
      event = book.open('400 m Stile Libero Master Misti', info.merge(gender: 'X'))
      book.add(event, result(rank: '1', name: 'BITTO ALESSANDRO', year: '1941', timing: '10:14.69', category: 'M80 Master Misti 80 - 99'), summary: false)
      book.add(book.open('400 m Stile Libero Master Misti', info.merge(gender: 'X')),
               result(rank: '1', name: 'BITTO ALESSANDRO', year: '1941', timing: '10:14.69', gender: 'M', category: 'M85 Master Maschi 85 - 89'),
               summary: false)
      expect(event.results.map { |kept| kept.to_h.values_at(:category, :gender) }).to eq([['M85 Master Maschi 85 - 89', 'M']])
      expect(book.finish.flags).to be_empty
    end

    it 'flags the results of several heats with no summary listing, and results before any title' do
      event = book.open('100 m Stile Libero - Master Maschi', info)
      book.add(event, result(rank: '1', name: 'A', timing: '58.00', heat: '1'), summary: false)
      book.add(event, result(rank: '1', name: 'B', timing: '59.00', heat: '2'), summary: false)
      book.add(nil, result(rank: '1', name: 'C', timing: '59.00'), summary: false)
      expect(book.finish.flags.map(&:code)).to eq(%i[no_event heat_ranks])
      expect(book.events.first.title).to be_nil
    end

    it 'takes a later listing printing without heats the swims of its heat sheets for their summary (FICR riepilogo)', :aggregate_failures do
      event = book.open('100 m Stile Libero - Master Maschi', info)
      book.add(event, result(rank: '1', name: 'A', year: '1990', timing: '58.00', heat: '1', lane: '4'), summary: false)
      book.add(event, result(rank: '1', name: 'B', year: '1991', timing: '59.00', heat: '2', lane: '5'), summary: false)
      again = book.open('100 m Stile Libero - Master Maschi', info)
      book.add(again, result(rank: '1', name: 'A', year: '1990', timing: '58.00', lane: '4', category: 'M30'), summary: false)
      book.add(again, result(rank: '2', name: 'B', year: '1991', timing: '59.00', lane: '5', category: 'M30'), summary: false)
      expect(event.results.map { |swim| swim.to_h.slice(:name, :rank, :heat, :heat_rank) }).to eq(
        [{ name: 'A', rank: '1', heat: '1', heat_rank: '1' }, { name: 'B', rank: '2', heat: '2', heat_rank: '1' }]
      )
      expect(book.finish.flags).to be_empty
    end

    it 'keeps flagging a heat sheet printed twice (both copies with their heat)' do
      event = book.open('100 m Stile Libero - Master Maschi', info)
      book.add(event, result(rank: '1', name: 'A', year: '1990', timing: '58.00', heat: '1'), summary: false)
      book.add(event, result(rank: '1', name: 'B', year: '1991', timing: '59.00', heat: '2'), summary: false)
      again = book.open('100 m Stile Libero - Master Maschi', info)
      book.add(again, result(rank: '1', name: 'A', year: '1990', timing: '58.00', heat: '1'), summary: false)
      expect(book.finish.flags.map(&:code)).to eq(%i[heat_ranks])
    end
  end
end

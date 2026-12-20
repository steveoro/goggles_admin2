# frozen_string_literal: true

require 'rails_helper'

# The GoAndSwim result PDFs (profile `goandswim`, 0.20.29; plan docs/plans/crawl-fallback-plan.md, D3): one page per
# event, category and gender, the title after a lone "." with the category in it, name over team, "Non part" and
# "Squalif" in the ARRIVO column, laps printed evenly over the distance whatever the 50 m grid of lap labels says.
# Fixtures: pages of the season-262 Coopernuoto (25 m pool) and De Akker (50 m pool) PDFs, swimmer names replaced with
# FFaker NameIT names (team names kept).
# - goandswim_coop_p1: 50 SL, MASTER 80 women, one row: a no-show and nothing timed on the page;
# - goandswim_akker_p18: a "Squalif" row with its reason ("- Falsa partenza") on a line below;
# - goandswim_coop_p68: 400 SL, MASTER 65 women: seven cumulative laps every 50 m, eight deltas on the team row;
# - goandswim_akker_p49: 800 SL, MASTER 70 women: seven cumulative laps every 100 m under the labels 50m..350m;
# - goandswim_akker_p50: 800 SL, MASTER 65 men: two rows of lap labels, a lone "-" under every row;
# - goandswim_akker_p23: 50 SL men: a name wrapped above the team (row 15); row 11 is a long name the nation code
#   touches ("POR": not peeled, see the profile notes);
# - goandswim_ravenna_p1: 50 SL, MASTER 85 men (Ravenna 2026): a lone "0" after the points;
# - goandswim_coop_p159: 100 RA, MASTER 20 women: the name of row 4 wraps to the line of the deltas, above the team
#   (which starts on the line of the points and wraps below it);
# - goandswim_coop_p234: 4x50 MI mixed relays, band 100-119: the relay row (team, cumulative laps, final time), then
#   the four swimmers marked "~", the first leg time in brackets after the first name (wrapped to the next line, or
#   the bracket alone), the years in their own column one per line from the first swimmer on, the team again with
#   the points;
# - goandswim_coop_p231: the same, band 160-199, with a no-show relay ("Non part") whose first swimmer name wraps;
# - goandswim_sanmarino_p328: a 4x200 SL relay (San Marino 2026, 50 m pool): the second row of cumulative laps on the
#   bracket line, its deltas on the second swimmer's line;
# - goandswim_coop_p235: the same, title "MASTER 80", the last relay name wrapped ("A.S.D." below it, with the first
#   year and the leg times), the team again on two lines at the end.
# Pages of other GoAndSwim PDFs (seasons 242-252), for the layouts the final review of 0.20.29 found:
# - goandswim_maranello_p218 (Maranello 2026): 4x50 SL relays, the title wrapped ("MASCHILE - Serie" on the next line),
#   the name of the first relay's last swimmer wrapped below it, before the team printed again;
# - goandswim_emilia_p395 (Emilia-Romagna 2025): the same wrap on a no-show relay ("Assente", no points);
# - goandswim_emilia_p136 (Emilia-Romagna 2025): a no-show whose name or team prints over two lines ("CHIARA" /
#   "POL GIOVANNI MASI"), that team printed nowhere else on the page;
# - goandswim_sassuolo_p22 (Sassuolo 2025): a no-show whose name wraps above its team ("DOMENICA" / "EQUIPE SPORTIVA
#   SRL SSD"), a team printed with points on the same page;
# - goandswim_ravenna_p218 (Ravenna 2026): a disqualified relay whose note prints over two lines below the team;
# - goandswim_ravenna_p79 (Ravenna 2026): 400 SL in a 50 m pool: row 2 prints its seven laps, rows 1 and 3 only some
#   of them (6 and 4: not evenly spaced);
# - goandswim_akker_p54 (De Akker 2026): 800 SL, a "Squalif" row with its note, the lone "-" of the 800 m rows below it;
# - goandswim_emilia_p278 / p258 (Emilia-Romagna 2025, 25 m pool, splits every 50 m, 0.20.41): 100 FA, MASTER 20
#   women, five rows printing one split each (at 50 m); 50 FA, MASTER 45 women, row 2 printing "00'32"72" before its
#   final "00'35"00" (not a lap: the meeting takes no 25 m split);
# - goandswim_sanmarino_p326 (San Marino 2026): 4x50 SL relays, title "MASTER 80-99 MISTI - Serie" (the band after
#   "MASTER").
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  def lengths(result) = result.laps.map(&:length)

  it 'reads the pages with the goandswim profile' do
    expect(tsv_document('goandswim_coop_p1').profile_id).to eq('goandswim')
  end

  it 'opens the event from a title printed after a lone "." and takes the category printed in it', :aggregate_failures do
    document = tsv_document('goandswim_coop_p1')
    event = document.events.first

    expect([event.length, event.stroke, event.gender]).to eq(%w[50 SL F])
    expect(tsv_results(document).map(&:category)).to eq(['MASTER 80'])
    expect(document.flags.map(&:code)).not_to include(:no_event)
  end

  it 'takes the nation printed after the name with no column (De Akker): not a part of the name' do
    results = tsv_results(tsv_document('goandswim_akker_p18'))
    expect(results.map(&:nation).uniq).to eq(['ITA'])
    expect(results.map(&:name).grep(/ ITA\z/)).to be_empty
  end

  it 'reads a name wrapped above the team: the team starts on the line of the points (continuation.stacked)', :aggregate_failures do
    results = tsv_results(tsv_document('goandswim_coop_p159'))
    wrapped = results.find { |row| row.rank == '4' }

    expect(wrapped.to_h.slice(:name, :team, :year, :score)).to eq(name: 'PECORA ANDREA EUGENIO', team: 'CIRCOLO SPORTIVO GDF MODENA', year: '2004', score: '0')
    expect(results.find { |row| row.rank == '3' }.team).to eq('COOPERNUOTO')
  end

  it 'reads a name wrapped above the team on a page with a nation after each name' do
    result = tsv_results(tsv_document('goandswim_akker_p23')).find { |row| row.rank == '15' }
    expect(result.to_h.slice(:name, :nation, :team)).to eq(name: 'FUMANTI DENISE EDOARDO ANTOINETTA', nation: 'ITA', team: 'DE AKKER BOLOGNA')
  end

  it 'reads a no-show printed "Non part" on a page with no timed row' do
    result = tsv_results(tsv_document('goandswim_coop_p1')).first
    expect(result.to_h.slice(:rank, :status, :timing, :year)).to eq(rank: nil, status: 'DNS', timing: nil, year: '1945')
  end

  it 'reads "Squalif" as a disqualification, with the reason printed below' do
    dsq = tsv_results(tsv_document('goandswim_akker_p18')).find { |result| result.status == 'DSQ' }
    expect(dsq.to_h.slice(:rank, :timing, :dsq_reason)).to eq(rank: nil, timing: nil, dsq_reason: '- Falsa partenza')
  end

  it 'keeps the lone "-" printed under an 800 m row out of the DSQ note above it' do
    dsq = tsv_results(tsv_document('goandswim_akker_p54')).find { |result| result.status == 'DSQ' }
    expect(dsq.dsq_reason).to eq('- Falsa partenza')
  end

  it 'drops the ",0" printed before the points of every row (record.drop): no unused words' do
    document = tsv_document('goandswim_akker_p18')
    flags = document.flags + tsv_results(document).flat_map(&:flags)
    expect(flags.map(&:code)).not_to include(:unused_words)
    expect(tsv_results(document).map(&:score).first(2)).to eq(%w[926 807])
    expect(tsv_results(document).flat_map(&:words).map(&:text)).to include(',0') # (counted as read: the page coverage)
  end

  # Review of 0.20.29 (goandswim_akker_p111, De Akker 2026: 50 RA, MASTER 75 women): a stray "53"36" printed on the
  # team line of a 50 m swim, whose final time is 01'03"20: no lap made of it, a warning instead.
  it 'makes no lap of a lone delta that does not add up to the final time, and flags it', :aggregate_failures do
    result = tsv_results(tsv_document('goandswim_akker_p111')).first
    expect(result.to_h.slice(:rank, :timing, :score)).to eq(rank: '1', timing: "01'03\"20", score: '742')
    expect(result.laps).to be_empty
    expect(result.flags.map { |flag| [flag.code, flag.message] }).to eq([[:lap_unplaced, 'delta(s) with no lap: 53"36']])
  end

  describe 'relays (Coopernuoto)' do
    def swimmers(result) = result.swimmers.map { |swimmer| [swimmer.name, swimmer.year] }

    it 'reads the swimmers marked "~", each with the year printed in order, the bracketed first leg time read', :aggregate_failures do
      document = tsv_document('goandswim_coop_p234')
      result = tsv_result(document, 'OLYMPIA BIBBIANO')

      expect(swimmers(result)).to eq([['MONACHELLO RICCARDO', '1999'], ['GATTARI MARIA', '2001'], ['CANELLA SABINA', '2001'],
                                      ['FINOCCHIARO AGNESE', '2001']])
      expect(result.to_h.slice(:rank, :category, :timing, :team, :relay_name, :score))
        .to eq(rank: '1', category: '100-119', timing: "01'53\"33", team: 'OLYMPIA BIBBIANO', relay_name: 'OLYMPIA BIBBIANO', score: '0')
      expect(tsv_laps(result).map { |lap| lap.first(3) }).to eq([[50, "00'28\"12", '28"12'], [100, "00'56\"67", '28"55'], [150, "01'25\"71", '29"04']])
    end

    it 'reads every relay of the page with four swimmers, no unused word nor unknown line', :aggregate_failures do
      document = tsv_document('goandswim_coop_p234')
      results = tsv_results(document)
      flags = document.flags + results.flat_map(&:flags)

      expect(results.size).to eq(9)
      expect(results.map { |result| result.swimmers.size }.uniq).to eq([4])
      expect(results.flat_map(&:swimmers).map(&:year)).to all(match(/\A(19|20)\d\d\z/))
      expect(results.flat_map(&:swimmers).map(&:name).grep(/[~()]|\d/)).to be_empty
      expect(flags.map(&:code) & %i[unused_words unknown_line]).to be_empty
      expect(results.map(&:team)).to eq(results.map(&:relay_name))
    end

    # Review of 0.20.29: the first leg time in brackets repeats the relay's 50 m lap; it is read, never a lap delta.
    it 'never takes the bracketed first leg time for a lap delta, the printed deltas kept', :aggregate_failures do
      %w[goandswim_coop_p234 goandswim_coop_p235 goandswim_maranello_p218 goandswim_sanmarino_p326].each do |name|
        document = tsv_document(name)
        expect(tsv_results(document).flat_map(&:flags).map(&:code)).not_to include(:lap_unplaced), name
        page = document.pages.first.to_h
        expect(page[:assigned_words]).to eq(page[:words]), name
      end
      result = tsv_result(tsv_document('goandswim_coop_p234'), 'OASI BOSCHETTO ETS')
      expect(tsv_laps(result).map { |lap| lap.first(3) }).to eq([[50, "00'38\"09", '38"09'], [100, "01'16\"55", '38"46'], [150, "01'54\"53", '37"98']])
    end

    it 'takes a bracket printed alone on the line below the first swimmer', :aggregate_failures do
      result = tsv_result(tsv_document('goandswim_coop_p234'), 'OASI BOSCHETTO ETS')
      expect(swimmers(result)).to eq([['PARENTE COSTANZA', '2000'], ['CORTI GIOACCHINO', '1991'], ['GRASSINI GIUSEPPINA FRANCESCO', '1999'],
                                      ['ADAMO ARTURO', '2002']])
    end

    it 'reads a relay name wrapped to the line below, the first year with it', :aggregate_failures do
      document = tsv_document('goandswim_coop_p235')
      result = tsv_result(document, 'AMICI DEL NUOTO VVFF MODENA A.S.D.')

      expect(result.to_h.slice(:rank, :relay_name, :team, :timing))
        .to eq(rank: '9', relay_name: 'AMICI DEL NUOTO VVFF MODENA A.S.D.', team: 'AMICI DEL NUOTO VVFF MODENA A.S.D.', timing: "02'22\"00")
      expect(swimmers(result)).to eq([['FERRARI LAETITIA', '1994'], ['MASTROGIACOMO AURORA', '2004'], ['MONACHELLO PATRIZIA GIULIO', '2006'],
                                      ['SEGONI INES', '2001']])
      expect(tsv_results(document).filter_map(&:year)).to be_empty
    end

    it 'reads the lap rows printed on the swimmer lines of a 4x200 as the laps of the relay', :aggregate_failures do
      result = tsv_result(tsv_document('goandswim_sanmarino_p328'), 'KLAB SPORT SSD')

      expect(swimmers(result)).to eq([['BERTINI STEFANIA', '1990'], ['SANTANDREA BERNADETTA', '1997'], ['GELSOMINO MATILDE', '1999'],
                                      ['GATTARI FRANCESCA', '1993']])
      expect(lengths(result)).to eq((1..15).map { |lap| lap * 50 })
      expect(result.laps.map(&:timing).values_at(0, 8, 14)).to eq(["00'27\"77", "04'49\"75", "08'07\"64"])
      expect(result.laps.map(&:delta).values_at(0, 8, 14)).to eq(['27"77', '32"93', '31"56'])
      expect(result.flags.map(&:code)).to be_empty
    end

    it 'gives the last swimmer the name wrapped below it, before the team printed again', :aggregate_failures do
      result = tsv_result(tsv_document('goandswim_maranello_p218'), 'OLYMPIA BIBBIANO')

      expect(result.to_h.slice(:relay_name, :team)).to eq(relay_name: 'OLYMPIA BIBBIANO', team: 'OLYMPIA BIBBIANO')
      expect(swimmers(result)).to eq([['TIRINNANZI DAVIDE', '1992'], ['PARENTE CAROLINA', '2001'], ['BERTINI LUIGI', '2000'],
                                      ['TIRINNANZI ALFREDO FILIPPO', '1992']])
    end

    it 'gives the last swimmer of a no-show relay (no points) the name wrapped below it', :aggregate_failures do
      result = tsv_result(tsv_document('goandswim_emilia_p395'), 'POL GIOVANNI MASI')

      expect(result.to_h.slice(:status, :relay_name, :team)).to eq(status: 'DNS', relay_name: 'POL GIOVANNI MASI', team: 'POL GIOVANNI MASI')
      expect(swimmers(result)).to eq([['GATTARI VERONICA', '1961'], ['CONCHIGLIA CLAUDIA', '1978'], ['GELSOMINO BENIAMINO', '1971'],
                                      ['SANGIACOMO ADRIANO CHIARA', '1967']])
    end

    it 'reads a DSQ note printed over two lines below the team', :aggregate_failures do
      result = tsv_result(tsv_document('goandswim_ravenna_p218'), 'NUOTO SUB FAENZA ASD')
      expect(result.to_h.slice(:status, :team, :dsq_reason))
        .to eq(status: 'DSQ', team: 'NUOTO SUB FAENZA ASD', dsq_reason: '- Cambio anticipato del terzo frazionista')
    end

    it 'reads a title wrapped to the next line, its gender and its category included', :aggregate_failures do
      document = tsv_document('goandswim_maranello_p218')
      event = document.events.first

      expect([event.stroke, event.gender, event.relay]).to eq(['SL', 'M', true])
      expect(tsv_results(document).map(&:category).uniq).to eq(['100-119'])
      expect(document.flags.map(&:code)).not_to include(:unknown_line)
    end

    it 'reads the age band of a relay title printing "MASTER" before it ("MASTER 80-99 MISTI - Serie")' do
      expect(tsv_results(tsv_document('goandswim_sanmarino_p326')).map(&:category).uniq).to eq(['80-99'])
    end

    it 'reads a no-show relay whose first swimmer name wraps to the next line', :aggregate_failures do
      result = tsv_result(tsv_document('goandswim_coop_p231'), 'SO.GE.SE SOC. COOP')
      expect(result.to_h.slice(:rank, :status, :timing, :team)).to eq(rank: nil, status: 'DNS', timing: nil, team: 'SO.GE.SE SOC. COOP')
      expect(swimmers(result)).to eq([['PERSICHETTI CARLOTTA FONTANA', '1978'], ['SPINOSA ARTURO', '1977'], ['MONACHELLO SUSANNA', '1993'],
                                      ['POCCI NATALE', '1982']])
    end
  end

  it 'gives the laps of a 400 m in a 25 m pool every 50 m' do
    result = tsv_results(tsv_document('goandswim_coop_p68')).find { |row| row.rank == '1' }
    expect(lengths(result)).to eq([50, 100, 150, 200, 250, 300, 350])
  end

  it 'gives the laps of an 800 m in a 50 m pool every 100 m, whatever the lap labels above them' do
    result = tsv_results(tsv_document('goandswim_akker_p49')).find { |row| row.rank == '1' }
    expect(lengths(result)).to eq([100, 200, 300, 400, 500, 600, 700])
    expect(result.laps.first.timing).to eq("02'15\"76")
  end

  it 'spaces the laps evenly only when they are: else the labels stay and the row is flagged', :aggregate_failures do
    document = tsv_document('goandswim_ravenna_p79')
    complete, six, four = %w[1 2 3].map { |rank| tsv_results(document).find { |row| row.rank == rank } }.values_at(1, 0, 2)

    expect(lengths(complete)).to eq([50, 100, 150, 200, 250, 300, 350])
    expect(complete.flags.map(&:code)).not_to include(:lap_spacing)
    expect([six, four].map { |row| row.flags.map(&:code) }).to all(include(:lap_spacing))
    expect(lengths(four)).not_to include(80, 160, 240, 320)
  end

  it 'gives a no-show the name line wrapped above its team when the rest is a team of the document', :aggregate_failures do
    result = tsv_results(tsv_document('goandswim_sassuolo_p22')).find { |row| row.name.to_s.start_with?('SANGIORGI EMANUELE') }

    expect(result.to_h.slice(:name, :team, :status)).to eq(name: 'SANGIORGI EMANUELE DOMENICA', team: 'EQUIPE SPORTIVA SRL SSD', status: 'DNS')
    expect(result.flags.map(&:code)).not_to include(:name_or_team)
  end

  it 'flags a no-show printing two lines of name or team that no team of the document settles', :aggregate_failures do
    result = tsv_results(tsv_document('goandswim_emilia_p136')).find { |row| row.name.to_s.start_with?('TOMMASI BERNARDO') }

    expect(result.flags.map(&:code)).to include(:name_or_team)
    expect(result.flags.find { |flag| flag.code == :name_or_team }.severity).to eq(:warn)
  end

  it 'drops the lone "0" Ravenna prints after the points: no unused words' do
    document = tsv_document('goandswim_ravenna_p1')
    flags = document.flags + tsv_results(document).flat_map(&:flags)
    expect(tsv_results(document).map(&:score)).to eq(['639,2'])
    expect(flags.map(&:code)).not_to include(:unused_words)
  end

  it 'drops the lone "-" printed under every 800 m row: no unused words' do
    document = tsv_document('goandswim_akker_p50')
    flags = document.flags + tsv_results(document).flat_map(&:flags)
    expect(tsv_results(document).size).to eq(3)
    expect(flags.map(&:code)).not_to include(:unused_words)
  end

  # 0.20.41 (Steve's ruling of 2026-12-20, RecordReader::FiftySplits)
  describe 'a time printed on a 50 m swim of a meeting whose splits are taken every 50 m' do
    def printed_row(document) = tsv_results(document).find { |result| result.timing == "00'35\"00" }

    it 'is no lap, named in a warning, once the 100 m swims of the PDF show the 50 m splits', :aggregate_failures do
      document = tsv_document('goandswim_emilia_p278', 'goandswim_emilia_p258')
      hundreds = document.events.find { |event| event.length == '100' }.results.select { |result| result.laps.any? }

      expect(hundreds.map { |result| result.laps.map(&:length) }).to all(eq([50]))
      expect(hundreds.size).to be >= PdfResults::RecordReader::FiftySplits::MIN_EVIDENCE
      expect(printed_row(document).laps).to eq([])
      expect(printed_row(document).flags.map(&:code)).to eq([:lap_not_a_split])
      expect(printed_row(document).flags.first.message).to include("00'32\"72")
      expect(printed_row(document).flags.first.page).to eq(258)
      expect(document.flags.first).to have_attributes(code: :fifty_splits, message: include("00'32\"72"))
    end

    it 'stays a 25 m lap without that evidence (the 50 m page alone)' do
      expect(tsv_laps(printed_row(tsv_document('goandswim_emilia_p258'))).map(&:first)).to eq([25])
    end
  end
end

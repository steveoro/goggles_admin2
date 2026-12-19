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

  it 'drops the ",0" printed before the points of every row (record.drop): no unused words' do
    document = tsv_document('goandswim_akker_p18')
    flags = document.flags + tsv_results(document).flat_map(&:flags)
    expect(flags.map(&:code)).not_to include(:unused_words)
    expect(tsv_results(document).map(&:score).first(2)).to eq(%w[926 807])
    expect(tsv_results(document).flat_map(&:words).map(&:text)).to include(',0') # (counted as read: the page coverage)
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
end

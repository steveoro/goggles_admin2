# frozen_string_literal: true

require 'rails_helper'

# The second FICR layout (F6 + F3 of docs/plans/pdf-reader-track-plan.md): a riepilogo printing "Pos. / Nominativo /
# Naz / Anno / Società / Ser. / Cor / Pos / Tempo / Pti. SC / Master" (or "FINA"), no laps, the status printed again
# under "Pos". Fixtures: pages of season-262 and 252 result PDFs, swimmer names replaced with FFaker NameIT names (team
# names kept).
# - xmas_p71 (4° Trofeo Christmas Swim 2026): a swimmer with three name words, "NP" and "SQ" rows, a DSQ reason;
# - xmas_p84: the meeting's own under-25 headings "20F master Femmine" and "20M Master Maschi";
# - gonzaga_p1 (7° Trofeo Gonzaga 2026): "A20 Under" headings, the "Pti. SC" column filled;
# - calabria_p29 (Coppa FIN Calabria 2ª tappa): "M20 Femmine" headings, the meeting title at the top of the page.
# - xmas25_p1 (3° Trofeo Christmas Swim 2025): heat sheets with a one-line header ("Pos. Crs. Nominativo Naz Anno Società
#   Tempo Pit Cat Pit SC FINA"), a hidden copy of the first layout's header printed under it.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  def row_of(result) = result.to_h.slice(:rank, :status, :heat, :lane, :heat_rank, :timing, :score, :team)
  def heading_of(result) = [result.category, result.gender]

  describe 'a riepilogo page of the second layout (Christmas Swim p. 71)' do
    subject(:document) { tsv_document('xmas_p71') }

    it 'reads every column of a ranked row', :aggregate_failures do
      expect(document.profile_id).to eq('ficr')
      expect(row_of(tsv_result(document, 'SANGIORGI COPPOLA'))).to eq(
        rank: '11', status: nil, heat: '18', lane: '2', heat_rank: '2', timing: '40.12', score: '583,99', team: 'ALBATROS S.C. SSD'
      )
    end

    it 'keeps a third name word in the name, out of the team' do
      expect(row_of(tsv_result(document, 'SANGIORGI DIOTAIUTI ESPOSITO'))).to include(rank: '2', timing: '39.76', team: 'MASTER VALENZANO SSD')
    end

    it 'takes the status printed again under "Pos" for a status, not for a team word', :aggregate_failures do
      no_show = tsv_result(document, 'PARENTE SANGIORGI')
      expect(row_of(no_show)).to include(status: 'DNS', heat: '20', lane: '8', heat_rank: nil, team: 'NETIUM SSD')
      expect(no_show.flags.map(&:code)).not_to include(:spill)
      expect(tsv_results(document).map(&:team).grep(/ (?:NP|SQ)\z/)).to eq([])
    end

    it 'reads a disqualified row with its reason' do
      dsq = tsv_result(document, 'TADDEI BARBAGALLO CORTI')
      expect([dsq.status, dsq.dsq_reason, dsq.team, dsq.heat_rank]).to eq(['DSQ', 'Falsa Partenza', 'ALBATROS S.C. SSD', nil])
    end
  end

  it "reads the Christmas Swim's own under-25 headings (p. 84)", :aggregate_failures do
    document = tsv_document('xmas_p84')
    expect(heading_of(tsv_result(document, 'SANGIORGI COPPOLA MONACHELLO'))).to eq(['20F master Femmine', 'F'])
    expect(heading_of(tsv_result(document, 'PECORA CONCHIGLIA'))).to eq(['20M Master Maschi', 'M'])
    expect(tsv_results(document).map(&:team).grep(/Master|master|Femmine|Maschi/)).to eq([])
  end

  it 'reads the points of the "Master" column, not the "Pti. SC" team points (Gonzaga p. 1)', :aggregate_failures do
    document = tsv_document('gonzaga_p1')
    first = tsv_result(document, 'SANGIORGI COPPOLA')
    expect(heading_of(first)).to eq(['A20 Under Femmine', 'F'])
    expect(row_of(first)).to eq(
      rank: '1', status: nil, heat: '7', lane: '5', heat_rank: '10', timing: '36.51', score: '715,14', team: 'GIS MILANO SSD SRL'
    )
  end

  it 'reads the "M20 Femmine" headings and every time, with no page title in a team (Calabria p. 29)', :aggregate_failures do
    document = tsv_document('calabria_p29')
    results = tsv_results(document)
    expect(heading_of(tsv_result(document, 'SANGIORGI COPPOLA'))).to eq(['M20 Femmine', 'F'])
    expect(heading_of(tsv_result(document, 'DIOTAIUTI ESPOSITO'))).to eq(['M20 Maschi', 'M'])
    expect(results.map(&:team).grep(/COPPA|TAPPA| NP\z/)).to eq([])
    expect(results.count { |result| result.timing.nil? && result.status.nil? }).to eq(0)
  end

  it 'reads the lane of the one-line heat-sheet header ("Crs."), out of the name (Christmas Swim 2025 p. 1)', :aggregate_failures do
    document = tsv_document('xmas25_p1')
    expect(row_of(tsv_result(document, 'SANGIORGI COPPOLA'))).to include(rank: '1', heat: '39', lane: '3', timing: '48.13', team: 'SPORTS AND EVENTS SSD')
    expect(tsv_results(document).map(&:name).grep(/\A\d/)).to eq([])
  end

  it 'lets a heat-position cell hold a status (FieldTypes)', :aggregate_failures do
    expect(PdfResults::RecordReader::FieldTypes.accepts?(:heat_rank, 'NP')).to be(true)
    expect(PdfResults::RecordReader::FieldTypes.accepts?(:heat_rank, 'SQ')).to be(true)
    expect(PdfResults::RecordReader::FieldTypes.accepts?(:heat_rank, 'Rossi')).to be(false)
  end
end

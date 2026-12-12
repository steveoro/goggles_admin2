# frozen_string_literal: true

require 'rails_helper'

# FIN results of the Italian Master championships (Campionati Italiani Master Indoor, Napoli 2026, profile 'fin'):
# - every category heading carries the category's base time ("MASTER 30F   TEMPO BASE :  25.98") and is followed by
#   the category's Italian record ("RI   27.27");
# - the winner of a category who set a new Italian record has "RI" printed after the points;
# - on the 400 m pages that start with the header, SOCIETA' is printed alone, farther under the header than elsewhere.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  let(:fixtures_dir) { Rails.root.join('spec/fixtures/pdf_results/tsv') }

  def read(name) = described_class.call(PdfResults::Geometry::WordSource.parse_tsv(File.read(fixtures_dir.join("#{name}.tsv"))))
  def results_of(document) = document.events.flat_map(&:results)
  def find_result(document, name) = results_of(document).find { |result| result.name == name }
  def flag_codes(document) = document.flags.map(&:code).uniq

  describe 'p3 (50 m riepilogo: category headings with the base time, record lines, NON CLASSIFICATI)' do
    subject(:document) { read('invernale_p3') }

    it 'reads the headings with the base time as category sections and drops the record lines' do
      expect(document.pages.first.to_h).to include(words: 631, assigned_words: 631, anchors: 54, records: 54)
      expect(flag_codes(document)).not_to include(:unknown_line)
      expect(results_of(document).map(&:team)).to all(satisfy { |team| team.present? && !team.match?(/MASTER|TEMPO BASE|\bRI\b/) })
    end

    it 'leaves the NON CLASSIFICATI section at the next category heading' do
      expect(find_result(document, 'CUPELLARO Paola').to_h).to include(status: 'DSQ', rank: nil, dsq_reason: 'Falsa partenza (44.47)')
      expect(find_result(document, 'BERTOLA Eugenio').to_h).to include(status: nil, rank: '1', category: '30F', timing: '28.70')
      expect(results_of(document).count { |result| result.status.present? }).to eq(1)
    end

    it 'drops the record mark printed after the points of a winner (no part of the team)' do
      winner = find_result(document, 'SANGIORGI Alfonso').to_h
      expect(winner).to include(rank: '1', team: 'SO.GE.SE SOC. COOP', timing: '28.02', category: '20F', status: nil, dsq_reason: nil)
    end
  end

  describe 'p9 (400 m: two-line records, a heading right under the team line of the last record)' do
    subject(:document) { read('invernale_p9') }

    it 'keeps the heading and the record mark out of the team of the record above' do
      expect(flag_codes(document)).not_to include(:unknown_line)
      expect(find_result(document, 'LONGO Sofia').to_h).to include(rank: '1', team: 'Flaminio Sporting Club', timing: "7'23.78", category: '75F')
      expect(find_result(document, 'LONGO Sofia').laps.size).to eq(7)
      expect(find_result(document, 'MORELLI Maria').to_h).to include(rank: '2', team: 'Gonzaga Sport Club ssd', category: '70F')
    end
  end

  describe "p45 (400 m page starting with the header: SOCIETA' printed alone, 2.8 line heights under it)" do
    subject(:document) { read('invernale_p45') }

    it "joins SOCIETA' to the header: the team line of each record is the team, not the end of the name" do
      expect(flag_codes(document)).not_to include(:unknown_line)
      expect(find_result(document, 'DUBUQUE Corinna').to_h).to include(rank: '12', team: 'Magma ssd', timing: "6'45.10", category: '65M')
      expect(find_result(document, 'ROBEL Sabina').to_h).to include(rank: '1', team: 'Roma Nuoto Master ssd', category: '60M')
      expect(results_of(document).map(&:team)).to all(be_present)
      expect(document.pages.first.to_h).to include(words: 771, assigned_words: 771, records: 31)
    end
  end
end

# frozen_string_literal: true

require 'rails_helper'
require_relative '../../support/pdf_results/tsv_fixtures'

# A FIN riepilogo with BATT / CRS columns (heat, lane) and a "NON CLASSIFICATI" section whose row prints a number in
# the POS column (Campionato Regionale Master Sicilia 2025, p. 75, Mistaffetta 4x50 m Misti): the row stays unranked in
# its section, and the section ends at the next category heading, whose rows are ranked as printed (0.20.22 fixed the
# section end; the 0.20.22 review asked for this layout to be pinned).
#
# Fixture: fin_sicilia25_p75, the record holders' names replaced with FFaker NameIT names (team names kept). The page
# alone matches no profile (the detection reads the first page): the fin profile is given.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  subject(:results) { tsv_results(tsv_document('fin_sicilia25_p75', profile: PdfResults::ProfileRegistry.find('fin'))) }

  let(:unranked) { results.find { |result| result.rank.nil? } }

  it 'keeps the row under NON CLASSIFICATI unranked, disqualified, with its heat and lane', :aggregate_failures do
    expect(results.count { |result| result.rank.nil? }).to eq(1)
    expect(unranked).to have_attributes(category: '120', relay_name: 'Idra Nuoto e Fitness ssd', heat: '1', lane: '1', status: 'DSQ', status_text: 'SQ')
    expect(unranked.timing).to be_blank
  end

  it 'ends the section at the next category heading: its rows are ranked as printed', :aggregate_failures do
    after = results.drop(results.index(unranked) + 1)
    expect(after.first(9).map(&:category).uniq).to eq(['160'])
    expect(after.first(9).map(&:rank)).to eq(%w[1 2 3 4 5 6 7 8 9])
    expect(after.first(9).map(&:status)).to all(be_nil)
  end
end

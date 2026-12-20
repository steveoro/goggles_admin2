# frozen_string_literal: true

require 'rails_helper'
require_relative '../../support/pdf_results/tsv_fixtures'

# FICR heat sheets whose heat headings carry the gender ("Serie 04 Femmine", "Serie 08 Maschi": 12° Trofeo Nuoto Master
# Canottieri Baldesio 2026, 166 lines), backlog F4 note found by the 0.20.22 review: the `heat` section read only
# "Serie 05" and "» segue Serie 06", so these rows got no heat and the headings stayed unknown lines.
#
# Fixture: ficr_baldesio26_p6 (page 6, 100 m SL "Master Misti", heats 04 to 02 of the women), swimmer names replaced with
# FFaker NameIT names (team names kept).
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  subject(:document) { tsv_document('ficr_baldesio26_p6') }

  it 'reads a heat heading with the gender as the heat of the rows below it', :aggregate_failures do
    expect(document.profile_id).to eq('ficr')
    heats = tsv_results(document).map(&:heat)
    expect(heats).to all(be_present)
    expect(heats.uniq).to eq(%w[04 03 02])
    expect(tsv_results(document).first(4).map(&:rank)).to eq(%w[1 2 3 4])
  end

  it 'leaves no heading as an unknown line' do
    unknown = document.flags.select { |flag| flag.code == :unknown_line }.map(&:message)
    expect(unknown.grep(/Serie/)).to be_empty
  end
end

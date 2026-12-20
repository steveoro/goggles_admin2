# frozen_string_literal: true

require 'rails_helper'
require_relative '../../support/pdf_results/tsv_fixtures'

# A FIN relay heat sheet whose third swimmer prints no year and no category (9° Trofeo Flegreo 2024, p. 84, 4x50 m
# relays, "Caravaggio S.V. Aqua ssd", category 120, heat 3): the name-only line, aligned with the swimmer rows above it,
# is the third swimmer. Before 0.20.38's review fixes it was read into the relay name ("<team> <SURNAME Name>") and the
# relay had three swimmers. Fixture: fin_flegreo24_p84, the swimmer names replaced with FFaker NameIT names (team names
# kept); the page alone matches no profile: the fin profile is given.
RSpec.describe PdfResults::RecordReader, type: :strategy do
  include PdfTsvFixtures

  let(:results) { tsv_results(tsv_document('fin_flegreo24_p84', profile: PdfResults::ProfileRegistry.find('fin'))) }
  let(:relays) { results.select { |result| result.relay_name.to_s.start_with?('Caravaggio') } }

  it 'reads a swimmer printed without year nor category as a swimmer, not as a part of the relay name', :aggregate_failures do
    relay = relays.find { |result| result.category == '120' }
    expect(relay.relay_name).to eq('Caravaggio S.V. Aqua ssd')
    expect(relay.swimmers.size).to eq(4)
    expect(relay.swimmers.map(&:year)).to eq(['1989', '1985', nil, '1996'])
    expect(relay.swimmers.map(&:name)).to all(match(/\A[[:upper:]' ]+ [[:alpha:]]/))
  end

  it 'reads the other relays of the page with their four swimmers and plain relay names', :aggregate_failures do
    expect(results.map { |result| result.swimmers.size }.uniq).to eq([4])
    expect(relays.map(&:relay_name).uniq).to eq(['Caravaggio S.V. Aqua ssd'])
  end
end

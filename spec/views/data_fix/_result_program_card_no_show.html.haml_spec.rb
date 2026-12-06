# frozen_string_literal: true

require 'rails_helper'

# Step 5 program cards and the no-show rule (Import::ResultOutcome): a staged no-show is not disqualified, so it shows
# its printed marker (grey badge), never a DSQ badge; a disqualified row keeps its DSQ badge, its note as the tooltip.
RSpec.describe 'data_fix/_result_program_card.html.haml' do
  let(:program_key) { '1-50SL-M30-M' }

  def staged_row(name, seconds, rank, disqualified: false, notes: nil)
    GogglesDb::DataImportMeetingIndividualResult.new(import_key: "#{program_key}/M|#{name}|Ugo|1990|ZZ Team", meeting_program_key: program_key,
                                                     swimmer_key: "M|#{name}|Ugo|1990|ZZ Team", rank:, minutes: 0, seconds:, hundredths: 0,
                                                     disqualified:, notes:)
  end

  def render_card(results)
    # (a BaseController helper_method, missing in a view spec)
    without_partial_double_verification { allow(view).to receive(:swimmer_has_missing_data?).and_return({}) }
    render(partial: 'data_fix/result_program_card',
           locals: { program_key:, results:, deletion_candidates: [], swimmers_by_id: {}, swimmers_by_key: {}, teams_by_id: {},
                     teams_by_key: {}, team_key_by_swimmer_key: {}, laps_by_parent_key: {}, card_index: 0, program_card_index_by_key: {},
                     outcome_planner: nil, rank_note: nil })
    Nokogiri::HTML.fragment(rendered)
  end

  def row_cells(page, name)
    page.css('tbody tr[id$="-row"]').find { |row| row.css('td')[2].text.include?(name) }.css('td')
  end

  it 'shows the marker of a no-show instead of a DSQ badge, with no rank and no time', :aggregate_failures do
    cells = row_cells(render_card([staged_row('NOSHOW', 0, 0, notes: 'NP')]), 'NOSHOW')
    status = cells[5]
    expect(status.at_css('.badge.text-bg-secondary').text.squish).to eq('NP')
    expect(status.at_css('.badge.text-bg-secondary')['title']).to eq(I18n.t('data_import.data_fix.no_show_marker_title'))
    expect(status.text).not_to include('DSQ')
    expect(cells[1].text.squish).to eq('-')
    expect(cells[4].text.squish).to eq('—')
  end

  it 'keeps the DSQ badge of a disqualified row, its note as the tooltip', :aggregate_failures do
    status = row_cells(render_card([staged_row('RETIRED', 0, 0, disqualified: true, notes: 'RT')]), 'RETIRED')[5]
    badge = status.at_css('.badge.text-bg-danger')
    expect(badge.text.squish).to eq('DSQ')
    expect(badge['title']).to eq(I18n.t('data_import.data_fix.dsq_notes_title', notes: 'RT'))
    expect(status.at_css('.badge.text-bg-secondary')).to be_nil
  end

  it 'shows neither badge on a timeless row without a marker' do
    status = row_cells(render_card([staged_row('BLANK', 0, 0)]), 'BLANK')[5]
    expect(status.css('.badge.text-bg-danger, .badge.text-bg-secondary')).to be_empty
  end
end

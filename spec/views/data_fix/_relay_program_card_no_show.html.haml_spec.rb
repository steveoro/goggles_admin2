# frozen_string_literal: true

require 'rails_helper'

# Step 5 relay cards and the no-show rule (Import::ResultOutcome): a relay that did not start is not disqualified, so
# it shows its printed marker (grey badge), never a DSQ badge; a disqualified relay keeps its DSQ badge.
RSpec.describe 'data_fix/_relay_program_card.html.haml' do
  let(:program_key) { '1-S4X50SL-120-159-X' }

  def staged_relay(team, seconds, rank, disqualified: false, notes: nil)
    GogglesDb::DataImportMeetingRelayResult.new(import_key: "#{program_key}/#{team}-#{seconds}", meeting_program_key: program_key, team_key: team,
                                                rank:, minutes: 0, seconds:, hundredths: 0, disqualified:, notes:)
  end

  def render_card(relay_results)
    # (BaseController helper_methods, missing in a view spec)
    without_partial_double_verification do
      allow(view).to receive(:swimmer_has_missing_data?).and_return({})
      allow(view).to receive(:relay_result_has_issues?) { |relay, **kwargs| DataFix::IssueDetector.relay_result_has_issues?(relay, **kwargs) }
    end
    render(partial: 'data_fix/relay_program_card',
           locals: { program_key:, relay_results:, swimmers_by_id: {}, swimmers_by_key: {}, teams_by_id: {}, teams_by_key: {},
                     relay_swimmers_by_parent_key: {}, relay_laps_by_parent_key: {}, relay_swimmer_names: {}, card_index: 0, rank_note: nil })
    Nokogiri::HTML.fragment(rendered)
  end

  it 'shows the marker of a relay no-show instead of a DSQ badge', :aggregate_failures do
    page = render_card([staged_relay('ZZ Team', 0, 0, notes: 'NP')])
    marker = page.at_css('.badge.text-bg-secondary')
    expect(marker.text.squish).to eq('NP')
    expect(marker['title']).to eq(I18n.t('data_import.data_fix.no_show_marker_title'))
    expect(page.at_css('.badge.text-bg-danger')).to be_nil
  end

  it 'keeps the DSQ badge of a disqualified relay, and the time of a valid one', :aggregate_failures do
    page = render_card([staged_relay('ZZ Valid', 95, 1), staged_relay('ZZ Dsq', 0, 0, disqualified: true, notes: 'Cambio anticipato')])
    badge = page.at_css('.badge.text-bg-danger')
    expect(badge.text.squish).to eq('DSQ')
    expect(badge['title']).to eq(I18n.t('data_import.data_fix.dsq_notes_title', notes: 'Cambio anticipato'))
    expect(page.at_css('h5').text.squish).to eq("1'35\"00")
    expect(page.at_css('.badge.text-bg-secondary')).to be_nil
  end
end

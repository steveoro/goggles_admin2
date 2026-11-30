# frozen_string_literal: true

require 'rails_helper'

# Step 5 program card: the results changing team (0.10.111, DataFix::ResultOutcomePlanner 'team_change').
RSpec.describe 'data_fix/_result_program_card.html.haml' do
  let(:program_key) { '1-50SL-M30-M' }
  let(:swimmer) { FactoryBot.build_stubbed(:swimmer) }
  let(:team_change) do
    { 'from_team_id' => 1691, 'from_team_name' => 'Vita ssd', 'to_team_id' => nil, 'to_team_name' => 'Ita 12001 ssd',
      'to_team_label' => 'Ita 12001 ssd (nuova squadra)' }
  end

  def staged_row(import_key)
    GogglesDb::DataImportMeetingIndividualResult.new(import_key:, meeting_program_key: program_key, meeting_individual_result_id: 900,
                                                     swimmer_id: swimmer.id, team_id: nil, team_key: 'Ita 12001 ssd', rank: 1,
                                                     minutes: 0, seconds: 30, hundredths: 0)
  end

  def render_card(outcomes)
    planner = instance_double(DataFix::ResultOutcomePlanner)
    allow(planner).to receive(:outcome_for) { |import_key| outcomes[import_key] }
    results = outcomes.keys.map { |import_key| staged_row(import_key) }
    render(partial: 'data_fix/result_program_card',
           locals: { program_key:, results:, deletion_candidates: [], swimmers_by_id: { swimmer.id => swimmer }, swimmers_by_key: {},
                     teams_by_id: {}, teams_by_key: { 'Ita 12001 ssd' => { 'key' => 'Ita 12001 ssd', 'name' => 'Ita 12001 ssd' } },
                     team_key_by_swimmer_key: {}, laps_by_parent_key: {}, card_index: 0, program_card_index_by_key: {},
                     outcome_planner: planner })
    Nokogiri::HTML.fragment(rendered)
  end

  it 'shows the TEAM CHANGE pill and the from → to line in the Team column of a result changing team' do
    page = render_card(
      "#{program_key}/MOVED" => { 'outcome' => 'update', 'label' => 'x', 'team_change' => team_change },
      "#{program_key}/STAYS" => { 'outcome' => 'no_change', 'label' => 'x' }
    )
    moved, stays = page.css('tbody tr[id$="-row"]').map { |row| row.css('td')[3] }

    expect(moved.at_css('.badge').text.strip).to eq(I18n.t('data_import.data_fix.outcome_team_change_badge'))
    expect(moved.text.squish).to include(I18n.t('data_import.data_fix.outcome_team_change', from: 'Vita ssd', to: 'Ita 12001 ssd (nuova squadra)'))
    expect(stays.text).not_to include(I18n.t('data_import.data_fix.outcome_team_change_badge'))
    expect(stays.text).not_to include('→')
  end
end

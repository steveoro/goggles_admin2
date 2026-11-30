# frozen_string_literal: true

require 'rails_helper'

# Step 5 reconciliation rows to review: the team transition of a candidate paired across teams (0.10.111).
RSpec.describe 'data_fix/_overwrite_review_candidates.html.haml' do
  let(:candidate) do
    { 'id' => 900, 'swimmer_name' => 'LO PINTO ANNA', 'team_id' => 1691, 'team_name' => 'Vita ssd', 'meeting_program_key' => '1-50SL-U20-F',
      'merge_target_program_key' => '1-50SL-M20-F', 'action' => 'correct', 'review_reasons' => ['team_change'], 'team_change' => true,
      'merge_target_team_id' => nil, 'merge_target_team_key' => 'Ita 12001 ssd' }
  end

  def render_candidates(*candidates)
    render(partial: 'data_fix/overwrite_review_candidates', locals: { candidates: })
    Nokogiri::HTML.fragment(rendered)
  end

  def new_team_label(name) = "#{name} (#{I18n.t('data_import.data_fix.new_team_label')})"

  it 'shows the old team → the target team key, as a new team when the target has no team id' do
    text = render_candidates(candidate).at_css('li').text.squish
    expect(text).to include(I18n.t('data_import.data_fix.outcome_team_change', from: 'Vita ssd', to: new_team_label('Ita 12001 ssd')))
  end

  it 'shows an existing target team by its key, and only the team name without a team change' do
    existing = render_candidates(candidate.merge('merge_target_team_id' => 1741)).at_css('li').text.squish
    expect(existing).to include(I18n.t('data_import.data_fix.outcome_team_change', from: 'Vita ssd', to: 'Ita 12001 ssd'))

    plain = render_candidates(candidate.merge('team_change' => false, 'review_reasons' => [])).at_css('li').text.squish
    expect(plain).to include('Vita ssd')
    expect(plain).not_to include('Vita ssd →')
  end
end

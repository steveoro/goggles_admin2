# frozen_string_literal: true

require 'rails_helper'

# Phase 2 (Teams) "Team rankings" card, shown only when the Phase 2 data carries team_scores.
RSpec.describe DataFix::TeamsController do
  include AdminSignInHelpers

  let(:admin_user) { prepare_admin_user }
  let(:temp_dir) { Dir.mktmpdir }
  let(:source_file) { File.join(temp_dir, 'pdf_source-lt4.json') }
  let(:phase2_file) { source_file.sub('.json', '-phase2.json') }
  let(:season) { FactoryBot.create(:season) }
  let(:team) { FactoryBot.create(:team) }
  let(:phase2_data) do
    {
      'season_id' => season.id,
      'teams' => [
        { 'key' => 'Ranked Matched', 'name' => team.name, 'editable_name' => team.editable_name, 'team_id' => team.id, 'fuzzy_matches' => [] },
        { 'key' => 'Ranked New', 'name' => 'Ranked New', 'editable_name' => 'Ranked New', 'team_id' => nil, 'fuzzy_matches' => [] }
      ],
      'team_affiliations' => []
    }
  end

  before(:each) do
    sign_in_admin(admin_user)
    File.write(source_file, JSON.generate({ 'layoutType' => 4, 'teams' => {}, 'events' => [] }))
  end

  after(:each) { FileUtils.rm_rf(temp_dir) }

  def write_phase2(data)
    PhaseFileManager.new(phase2_file).write!(data:, meta: { 'generator' => 'test' })
  end

  it 'renders the team rankings card with the matched teams and a warning on unmatched keys', :aggregate_failures do
    write_phase2(phase2_data.merge('team_scores' => [
                                     { 'team_key' => 'Ranked Matched', 'rank' => 1, 'ind_score' => 35_209.93, 'overall_score' => 35_959.93 },
                                     { 'team_key' => 'Ranked New', 'rank' => 2, 'ind_score' => 0.0, 'overall_score' => 100.0 },
                                     { 'team_key' => 'Ranked Removed', 'rank' => 3, 'ind_score' => 1.0, 'overall_score' => 1.0 }
                                   ]))

    get review_teams_path(file_path: source_file, phase2_v2: 1)

    expect(response).to be_successful
    card = response.parsed_body.at_css('#phase2-team-scores-card')
    expect(card).to be_present
    expect(card.at_css('.card-header').text).to include("#{I18n.t('data_import.data_fix.team_scores.title')} (3)")
    rows = card.css('tbody tr')
    expect(rows.size).to eq(3)
    expect(rows[0].text).to include('Ranked Matched', "(ID: #{team.id})", '35209.93', '35959.93')
    expect(rows[0].text).not_to include(I18n.t('data_import.data_fix.team_scores.missing_team'))
    expect(rows[1].text).to include('Ranked New', I18n.t('data_import.data_fix.team_scores.missing_team'))
    expect(rows[2].text).to include('Ranked Removed', I18n.t('data_import.data_fix.team_scores.missing_team'))
  end

  # (0.20.49) the commit stores one score per team (the first): the card counts those and marks the others
  it 'counts one score per team and marks a later score of the same team', :aggregate_failures do
    teams = phase2_data['teams'] + [{ 'key' => 'Ranked Matched Bis', 'name' => team.name, 'editable_name' => team.editable_name, 'team_id' => team.id,
                                      'fuzzy_matches' => [] }]
    write_phase2(phase2_data.merge('teams' => teams, 'team_scores' => [
                                     { 'team_key' => 'Ranked Matched', 'rank' => 1, 'ind_score' => 2.0, 'overall_score' => 2.0 },
                                     { 'team_key' => 'Ranked New', 'rank' => 2, 'ind_score' => 1.0, 'overall_score' => 1.0 },
                                     { 'team_key' => 'Ranked Matched Bis', 'rank' => 3, 'ind_score' => 0.5, 'overall_score' => 0.5 }
                                   ]))

    get review_teams_path(file_path: source_file, phase2_v2: 1)

    card = response.parsed_body.at_css('#phase2-team-scores-card')
    expect(card.at_css('.card-header').text).to include(I18n.t('data_import.data_fix.team_scores.kept_of', kept: 2, total: 3))
    rows = card.css('tbody tr')
    expect(rows[2].text).to include(I18n.t('data_import.data_fix.team_scores.same_team', key: 'Ranked Matched'))
    expect(rows[0].text).not_to include(I18n.t('data_import.data_fix.team_scores.same_team', key: 'Ranked Matched'))
  end

  # (0.20.42) the commit gives an alias key the team of its canonical key (DataFix::TeamAliases)
  it 'shows the team of the canonical key on a row of an alias key, without the warning', :aggregate_failures do
    cut = "#{team.name} Mas"
    teams = [phase2_data['teams'].first.merge('key' => "#{team.name} Master"),
             { 'key' => cut, 'name' => cut, 'editable_name' => cut, 'team_id' => nil, 'alias_of' => "#{team.name} Master", 'fuzzy_matches' => [] }]
    write_phase2(phase2_data.merge('teams' => teams, 'team_scores' => [{ 'team_key' => cut, 'rank' => 1, 'ind_score' => 10.0, 'overall_score' => 12.0 }]))

    get review_teams_path(file_path: source_file, phase2_v2: 1)

    row = response.parsed_body.at_css('#phase2-team-scores-card tbody tr')
    expect(row.text).to include(cut, "(ID: #{team.id})")
    expect(row.text).not_to include(I18n.t('data_import.data_fix.team_scores.missing_team'))
  end

  it 'omits the card when the Phase 2 data has no team_scores' do
    write_phase2(phase2_data)

    get review_teams_path(file_path: source_file, phase2_v2: 1)

    expect(response).to be_successful
    expect(response.body).not_to include('phase2-team-scores-card')
  end
end

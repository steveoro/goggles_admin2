# frozen_string_literal: true

require 'rails_helper'

# (0.20.49) The team scores of Step 2 as the commit stores them (Import::Committers::Main#commit_team_scores): one score
# per team, the first one; a team printed two ways (an alias key, DataFix::TeamAliases) or two keys bound to one DB team
# are one team.
RSpec.describe DataFix::TeamScores do
  def score(key, rank) = { 'team_key' => key, 'rank' => rank, 'ind_score' => 10.0 * rank, 'overall_score' => 11.0 * rank }

  let(:teams) do
    [
      { 'key' => 'Nuoto Club', 'team_id' => 42 },
      { 'key' => 'Nuoto Club Bis', 'team_id' => 42 },
      { 'key' => 'Aquatic Sport Wellnes', 'team_id' => nil },
      { 'key' => 'Aquatic Sport Wellne', 'team_id' => nil, 'same_team_as' => 'Aquatic Sport Wellnes' },
      { 'key' => 'Other New', 'team_id' => nil }
    ]
  end

  it 'keeps the first score of each team and marks the later ones as the same team', :aggregate_failures do
    scores = [score('Nuoto Club', 1), score('Aquatic Sport Wellne', 2), score('Nuoto Club Bis', 3), score('Aquatic Sport Wellnes', 4),
              score('Other New', 5)]
    result = described_class.new(scores, teams)
    expect(result.rows.map(&:same_as)).to eq([nil, nil, 'Nuoto Club', 'Aquatic Sport Wellne', nil])
    expect(result.kept_count).to eq(3)
    expect(result.size).to eq(5)
    expect(result.rows[1].team['key']).to eq('Aquatic Sport Wellnes')
  end

  it 'keeps every score whose team is missing from Phase 2 (the commit skips them on its own)', :aggregate_failures do
    result = described_class.new([score('Removed', 1), score('Removed', 2)], teams)
    expect(result.rows.map(&:same_as)).to eq([nil, nil])
    expect(result.rows.map(&:team)).to eq([nil, nil])
    expect(result.kept_count).to eq(2)
  end
end

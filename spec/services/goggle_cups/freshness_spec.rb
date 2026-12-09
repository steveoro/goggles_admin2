# frozen_string_literal: true

require 'rails_helper'

# 0.20.10: the stored ranking of a cup against the one the local results give (calculator stubbed: the comparison, the
# stored settings, the base year and the Outbox look-up are what is checked here).
RSpec.describe GoggleCups::Freshness do
  let(:team) { FactoryBot.create(:team) }
  let(:stored_json) do
    { 'swimmer_ids' => [11, 12], 'no_duplicated_events' => true,
      'data' => { 'base_timings' => {}, 'scores' => {
        '11' => [score_hash(501, 20_100, 'Old meeting', 990.0)], '12' => [score_hash(502, 20_100, 'Old meeting', 1000.0)]
      } } }
  end
  let(:cup) { FactoryBot.create(:goggle_cup, team:, season_year: 2026, swimmers_ids: '11,12', ranking_data: stored_json.to_json) }
  let(:fresh) do
    [entry(11, [[501, 20_100, 'Old meeting', 990.0]]), entry(12, [[777, 20_148, 'Trofeo Riccione', 1010.0], [502, 20_100, 'Old meeting', 1000.0]])]
  end
  let(:calculator) { instance_double(GogglesDb::GogglesCup::RankingCalculator, call: fresh) }

  def score_hash(mir_id, meeting_id, name, score)
    { 'meeting_individual_result_id' => mir_id, 'meeting_id' => meeting_id, 'meeting_name' => name, 'meeting_date' => '2026-11-28',
      'row_score' => score }
  end

  def entry(swimmer_id, rows)
    top_rows = rows.map do |mir_id, meeting_id, name, score|
      { row: GogglesDb::GoggleCupRanking::DataDeserializer::ScoreRow.new(score_hash(mir_id, meeting_id, name, score)), row_score: score }
    end
    { swimmer_id:, top_rows: }
  end

  before(:each) do
    allow(GogglesDb::GogglesCup::RankingCalculator).to receive(:new).and_return(calculator)
    allow(GogglesDb::AbstractBestResult).to receive(:with_base_year)
  end

  it 'finds the swimmers whose top results changed and the meetings of the new results' do
    result = described_class.new(cup).call
    expect(result).to have_attributes(cup_id: cup.id, stale?: true, changed_swimmers: [12], unpushed_meetings: [])
    expect(result.new_meetings.map(&:to_h)).to eq([{ id: 20_148, name: 'Trofeo Riccione', date: '2026-11-28' }])
    expect(result.recompute_ready?).to be true
  end

  it 'computes with the stored swimmer list and switch, on the cup championship year, then resets the base year' do
    described_class.new(cup).call
    expect(GogglesDb::GogglesCup::RankingCalculator).to have_received(:new).with(team_id: team.id, swimmer_ids: [11, 12], no_duplicated_events: true)
    years = []
    allow(GogglesDb::AbstractBestResult).to receive(:with_base_year) { |year| years << year }
    described_class.new(cup).call
    expect(years).to eq([2026, nil])
  end

  it 'is up to date when the computed top results are the stored ones' do
    allow(calculator).to receive(:call).and_return([entry(12, [[502, 20_100, 'Old meeting', 1000.0]]), entry(11, [[501, 20_100, 'Old meeting', 990.0]])])
    expect(described_class.new(cup).call).to have_attributes(stale?: false, changed_swimmers: [], new_meetings: [])
  end

  it 'lists the new meetings whose commit script is not on production yet (no recompute then)' do
    create_sql_script(Dir.mktmpdir, 'results.new/262/0001-2026-11-28-riccione-lt4.sql', file: false, state: 'sent',
                                                                                        origin: { 'meeting_id' => 20_148 })
    result = described_class.new(cup).call
    expect(result.unpushed_meetings.map(&:id)).to eq([20_148])
    expect(result.recompute_ready?).to be false
  end

  it 'answers nil for a cup without a stored ranking' do
    expect(described_class.new(FactoryBot.create(:goggle_cup, team:, ranking_data: nil)).call).to be_nil
  end
end

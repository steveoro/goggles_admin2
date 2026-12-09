# frozen_string_literal: true

require 'rails_helper'

# 0.20.10: the out-of-date GoggleCups of the current championship year, stored for the inbox.
RSpec.describe GoggleCups::FreshnessJob do
  let(:year) { GogglesDb::Season.current_championship_year(GogglesDb::SeasonType.mas_fin) }
  let(:team) { FactoryBot.create(:team) }
  let!(:stale_cup) { FactoryBot.create(:goggle_cup, team:, season_year: year, description: 'Stale cup', ranking_data: '{"data":{}}') }
  let!(:fresh_cup) { FactoryBot.create(:goggle_cup, team:, season_year: year, ranking_data: '{"data":{}}') }
  let!(:old_cup) { FactoryBot.create(:goggle_cup, team:, season_year: year - 1, ranking_data: '{"data":{}}') }
  let(:meeting) { GoggleCups::Freshness::Meeting.new(id: 20_148, name: 'Trofeo Riccione', date: '2026-11-28') }

  def result(cup, stale:)
    GoggleCups::Freshness::Result.new(cup_id: cup.id, stale:, changed_swimmers: stale ? [1, 2] : [], new_meetings: stale ? [meeting] : [],
                                      unpushed_meetings: [], checked_at: Time.current)
  end

  before(:each) do
    # (the test DB holds other cups of these years: only this cup is out of date)
    allow(GoggleCups::Freshness).to receive(:new) { |cup| instance_double(GoggleCups::Freshness, call: result(cup, stale: cup == stale_cup)) }
    allow(APIProxy).to receive(:call)
  end

  after(:each) { Ops::Snapshot.where(key: described_class::SNAPSHOT_KEY).delete_all }

  it 'runs on the maintenance queue' do
    expect(described_class.new.queue_name).to eq('maintenance')
  end

  it 'stores the out-of-date cups of the current year in the ops snapshot (not the closed ones), without calling the API' do
    payload = described_class.perform_now
    expect(payload['cups']).to contain_exactly(
      hash_including('id' => stale_cup.id, 'description' => 'Stale cup', 'changed_swimmers' => 2, 'team_id' => team.id,
                     'meetings' => [{ 'id' => 20_148, 'name' => 'Trofeo Riccione', 'date' => '2026-11-28' }], 'unpushed_meeting_ids' => [])
    )
    expect(Ops::Snapshot.read(described_class::SNAPSHOT_KEY).payload['cups'].pluck('id')).to eq([stale_cup.id])
    expect(GoggleCups::Freshness).to have_received(:new).with(fresh_cup)
    expect(GoggleCups::Freshness).not_to have_received(:new).with(old_cup)
    expect(APIProxy).not_to have_received(:call)
  end

  it 'skips a cup whose check fails' do
    allow(GoggleCups::Freshness).to receive(:new).with(stale_cup).and_raise(StandardError, 'boom')
    expect(described_class.perform_now['cups']).to be_empty # (fresh_cup and the others are up to date)
  end
end

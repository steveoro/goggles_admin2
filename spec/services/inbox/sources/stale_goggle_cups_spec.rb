# frozen_string_literal: true

require 'rails_helper'
require_relative '../summary_fixtures'

# 0.20.10: GoggleCups whose stored ranking the new results change (read from the GoggleCups::FreshnessJob snapshot).
RSpec.describe Inbox::Sources::StaleGoggleCups do
  include InboxSummaryFixtures

  around(:each) { |example| I18n.with_locale(:en) { example.run } }

  let(:context) { inbox_context }
  let(:cup_entry) do
    { 'id' => 107, 'description' => 'Coppa 2026', 'season_year' => 2026, 'team_id' => 42, 'team_name' => 'Team',
      'changed_swimmers' => 6, 'meetings' => [{ 'id' => 20_148, 'name' => 'Trofeo Riccione', 'date' => '2026-11-28' }],
      'unpushed_meeting_ids' => [] }
  end

  def store(cups)
    Ops::Snapshot.write!(GoggleCups::FreshnessJob::SNAPSHOT_KEY, { 'checked_at' => Time.current.iso8601, 'cups' => cups })
  end

  after(:each) { Ops::Snapshot.where(key: GoggleCups::FreshnessJob::SNAPSHOT_KEY).delete_all }

  it 'is registered in the inbox registry' do
    expect(Inbox::Registry.sources).to include(described_class)
  end

  it 'emits one review item per out-of-date cup, opening the cup page' do
    store([cup_entry])
    item = described_class.new.items(context).sole
    expect(item).to have_attributes(key: 'goggle_cup:107:stale', kind: :goggle_cup_stale, band: :review, subject: { goggle_cup_id: 107 })
    expect(item.title).to eq('GoggleCup ranking out of date: Coppa 2026 (2026)')
    expect(item.detail).to eq('6 swimmers change with the new results of Trofeo Riccione: recompute the ranking')
    expect(item.action).to have_attributes(http_method: :get, path: '/best_results/goggles_cup_preview?goggle_cup_id=107&season_year=2026&team_id=42')
  end

  it 'says to push first while a meeting of the new results is not on production' do
    store([cup_entry.merge('unpushed_meeting_ids' => [20_148])])
    expect(described_class.new.items(context).sole.detail).to include('push them to production first')
  end

  it 'says the scores changed when no meeting is new (corrected results or base timings)' do
    store([cup_entry.merge('meetings' => [], 'changed_swimmers' => 2)])
    expect(described_class.new.items(context).sole.detail).to start_with('The scores of 2 swimmers change (results corrected')
  end

  it 'emits nothing without a snapshot or with no out-of-date cup' do
    expect(described_class.new.items(context)).to be_empty
    store([])
    expect(described_class.new.items(context)).to be_empty
  end
end

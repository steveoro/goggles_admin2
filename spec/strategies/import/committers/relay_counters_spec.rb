# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Committers::RelayCounters do
  subject(:counters) { described_class.new(sql_log:) }

  let(:sql_log) { [] }
  let(:mrr) { FactoryBot.create(:meeting_relay_result) }
  let!(:legs) { [1, 2].map { |order| FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: mrr, relay_order: order) } }

  it 'logs nothing when nothing was touched' do
    expect(counters.flush!).to eq([])
    expect(sql_log).to be_empty
    expect(counters.touched?).to be(false)
  end

  it 'logs and runs the recount of the touched relays and legs (relays first), then forgets them', :aggregate_failures do
    GogglesDb::MeetingRelayResult.where(id: mrr.id).update_all(meeting_relay_swimmers_count: 9) # rubocop:disable Rails/SkipsModelValidations
    GogglesDb::MeetingRelaySwimmer.where(id: legs.first.id).update_all(relay_laps_count: 7) # rubocop:disable Rails/SkipsModelValidations
    counters.touch_relay!(mrr.id)
    counters.touch_relay!(mrr.id)
    counters.touch_leg!(legs.first.id)
    counters.touch_leg!(nil)

    statements = counters.flush!

    expect(statements).to eq(
      ['UPDATE meeting_relay_results SET meeting_relay_swimmers_count = (SELECT COUNT(*) FROM meeting_relay_swimmers ' \
       "WHERE meeting_relay_swimmers.meeting_relay_result_id = meeting_relay_results.id) WHERE id IN (#{mrr.id});",
       'UPDATE meeting_relay_swimmers SET relay_laps_count = (SELECT COUNT(*) FROM relay_laps ' \
       "WHERE relay_laps.meeting_relay_swimmer_id = meeting_relay_swimmers.id) WHERE id IN (#{legs.first.id});"]
    )
    expect(sql_log).to eq(statements)
    expect(mrr.reload.meeting_relay_swimmers_count).to eq(2)
    expect(legs.first.reload.relay_laps_count).to eq(0)
    expect(counters.touched?).to be(false)
  end
end

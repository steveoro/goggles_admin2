# frozen_string_literal: true

require 'rails_helper'

# (re-import corrections, phase A) The rank a row is staged with: the printed one for a row valid for ranking, 0 for
# a disqualified, out-of-race or timeless row whatever the source prints; individual and relay rows read the same keys.
RSpec.describe Import::Phase5Populator, type: :strategy do
  subject(:populator) do
    described_class.new(source_path: '/tmp/zz-phase5-ranks-spec-lt4.json', progress: Import::Progress::Null.new,
                        **(1..4).to_h { |phase| [:"phase#{phase}_path", "/tmp/zz-phase5-ranks-spec-lt4-phase#{phase}.json"] })
  end

  let(:timed) { { minutes: 0, seconds: 30, hundredths: 0 } }
  let(:timeless) { { minutes: 0, seconds: 0, hundredths: 0 } }

  def stage_mir(result, timing: timed)
    populator.send(:create_mir_record, import_key: "1-50SL-M45-M/zz-rank-#{result.to_a.flatten.join('-')}-#{timing[:seconds]}", result:,
                                       timing:, swimmer_id: nil, swimmer_key: 'M|ZZRANK|ADA|1980|ZZ Team', team_id: nil, badge_id: nil,
                                       team_key: 'ZZ Team', meeting_program_id: nil, meeting_program_key: '1-50SL-M45-M',
                                       meeting_individual_result_id: nil)
  end

  def stage_mrr(result, timing: timed)
    populator.send(:create_mrr_record, import_key: "1-S4X50SL-M120-X/zz-rank-#{result.to_a.flatten.join('-')}-#{timing[:seconds]}",
                                       result:, timing_hash: timing, team_id: nil, team_affiliation_id: nil, team_key: 'ZZ Team',
                                       meeting_program_id: nil, meeting_program_key: '1-S4X50SL-M120-X', meeting_relay_result_id: nil)
  end

  it 'stages the printed rank of a valid individual row and 0 for the rows not valid for ranking', :aggregate_failures do
    expect(stage_mir({ 'ranking' => '3' }).rank).to eq(3)
    expect(stage_mir({ 'ranking' => '2', 'disqualified' => true }).rank).to eq(0)
    expect(stage_mir({ 'ranking' => '4', 'out_of_race' => true }).rank).to eq(0)
    expect(stage_mir({ 'ranking' => '5' }, timing: timeless).rank).to eq(0)
  end

  it 'does the same for a relay row, which now reads the printed position like an individual row', :aggregate_failures do
    expect(stage_mrr({ 'position' => '2' }).rank).to eq(2)
    expect(stage_mrr({ 'ranking' => '1', 'disqualified' => 'true' }).rank).to eq(0)
    expect(stage_mrr({ 'ranking' => '1', 'out_of_race' => true }).rank).to eq(0)
    expect(stage_mrr({ 'ranking' => '6' }, timing: timeless).rank).to eq(0)
  end
end

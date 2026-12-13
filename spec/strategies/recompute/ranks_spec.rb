# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Recompute::Ranks do
  let(:meeting) { FactoryBot.create(:meeting) }
  let(:program) { health_individual_program(meeting) }

  def mir(seconds, rank, **attributes)
    FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds:, hundredths: 0, rank:, **attributes)
  end

  # (+row+ holds the rank stored before the run)
  def update_line(row, rank, program_id: program.id)
    "UPDATE #{row.class.table_name} SET updated_at=NOW(), rank=#{rank} WHERE id = #{row.id}; " \
      "-- MPrg: #{program_id}, #{row.to_timing}, was #{row.rank.nil? ? 'NULL' : row.rank}"
  end

  def ranker
    described_class.new(meeting: GogglesDb::Meeting.find(meeting.id)).call
  end

  it 'collects one UPDATE per row whose rank changes (one rank rule), in one transaction', :aggregate_failures do
    fast = mir(30, 3)
    slow = mir(40, 1)
    zero = mir(0, 2)
    ok = mir(35, 2)
    result = ranker
    updates = result.sql_log.grep(/\AUPDATE/)
    # (valid rows in rank order, then the rows set to rank 0, by id)
    expect(updates).to eq([update_line(fast, 1), update_line(slow, 3), update_line(zero, 0)])
    expect(updates.join).not_to include("id = #{ok.id};")
    expect(result.sql_log.first(3)).to eq(Merge::Badge.start_transaction_log)
    expect(result.sql_log.last).to eq(Merge::Badge.end_transaction_log.last)
    expect(result.updates_by_meeting).to eq(meeting.id => 3)
    expect(result.season).to eq(meeting.season)
  end

  it 'gives rank 0 to the disqualified (with or without a time), out-of-race and timeless rows', :aggregate_failures do
    first = mir(30, 1)
    dsq_timed = mir(25, 2, disqualified: true)
    dsq_timeless = mir(0, 5, disqualified: true)
    out_of_race = mir(28, 3, out_of_race: true)
    timeless = mir(0, 0)
    updates = ranker.sql_log.grep(/\AUPDATE/)
    expect(updates).to eq([update_line(dsq_timed, 0), update_line(dsq_timeless, 0), update_line(out_of_race, 0)])
    expect(updates.join).not_to include("id = #{first.id};", "id = #{timeless.id};")
  end

  it 'gives equal times the same rank and skips the next one (1, 1, 3), ties written in id order' do
    tie_a = mir(30, 1)
    tie_b = mir(30, 2)
    third = mir(31, 2)
    expect(ranker.sql_log.grep(/\AUPDATE/)).to eq([update_line(tie_b, 1), update_line(third, 3)])
    expect(tie_a.id).to be < tie_b.id
  end

  it 'ranks the relay results of a relay program with the same rule' do
    relay = health_add_mrr(meeting)
    relay.update_columns(minutes: 2, seconds: 0, hundredths: 0, rank: 5, disqualified: false, out_of_race: false) # rubocop:disable Rails/SkipsModelValidations
    dsq = FactoryBot.create(:meeting_relay_result, meeting_program: relay.meeting_program, minutes: 1, seconds: 59, hundredths: 0,
                                                   rank: 1, disqualified: true)
    updates = ranker.sql_log.grep(/\AUPDATE meeting_relay_results/)
    expect(updates).to eq([update_line(relay.reload, 1, program_id: relay.meeting_program_id), update_line(dsq, 0, program_id: relay.meeting_program_id)])
  end

  it 'collects nothing when every rank already follows the rule' do
    mir(30, 1)
    mir(30, 1)
    mir(31, 3)
    mir(0, 0, disqualified: true)
    expect(ranker.updates_count).to eq(0)
  end

  it 'yields :meeting and :meeting_done only, instead of printing' do
    mir(30, 1)
    events = []
    expect { described_class.new(meeting: GogglesDb::Meeting.find(meeting.id)).call { |event, _payload| events << event } }.not_to output.to_stdout
    expect(events).to eq(%i[meeting meeting_done])
  end

  it 'writes no UPDATE when every rank is right', :aggregate_failures do
    mir(30, 1)
    result = ranker
    expect(result.updates_count).to eq(0)
    expect(result.sql_log).to eq(
      Merge::Badge.start_transaction_log +
      ["--\r\n-- *** Recompute ranks: season #{meeting.season_id}, 1 meeting(s) ***\r\n--\r\n",
       "-- Meeting 1/1, ID #{meeting.id} '#{meeting.description}', MIRs: 1, MRRs: 0, rank updates: 0"] +
      Merge::Badge.end_transaction_log
    )
  end

  it 'groups the UPDATEs by program id, individual and relay programs alike' do
    relay = health_add_mrr(meeting)
    relay.update_columns(minutes: 2, seconds: 0, hundredths: 0, rank: 3, disqualified: false, out_of_race: false) # rubocop:disable Rails/SkipsModelValidations
    individual = mir(30, 2)
    expect(relay.meeting_program_id).to be < program.id
    expect(ranker.sql_log.grep(/\AUPDATE/)).to eq([update_line(relay.reload, 1, program_id: relay.meeting_program_id), update_line(individual, 1)])
  end

  it 'lists every meeting with programs of the season, by id, with its counts', :aggregate_failures do
    mir(30, 1)
    second = FactoryBot.create(:meeting, season: meeting.season)
    wrong = FactoryBot.create(:meeting_individual_result, meeting_program: health_individual_program(second),
                                                          minutes: 0, seconds: 30, hundredths: 0, rank: 2)
    result = described_class.new(season: GogglesDb::Season.find(meeting.season_id)).call
    expect(result.sql_log.grep(/\A-- Meeting/)).to eq(
      ["-- Meeting 1/2, ID #{meeting.id} '#{meeting.description}', MIRs: 1, MRRs: 0, rank updates: 0",
       "-- Meeting 2/2, ID #{second.id} '#{second.description}', MIRs: 1, MRRs: 0, rank updates: 1"]
    )
    expect(result.sql_log.grep(/\AUPDATE/)).to eq([update_line(wrong, 1, program_id: wrong.meeting_program_id)])
    expect(result.updates_by_meeting).to eq(meeting.id => 0, second.id => 1)
    expect(result.meetings.map(&:id)).to eq([meeting.id, second.id])
  end

  it 'writes NULL ranks, saying was NULL' do
    valid = mir(30, 1).tap { |row| row.update_columns(rank: nil) } # rubocop:disable Rails/SkipsModelValidations
    dsq = mir(31, 1, disqualified: true).tap { |row| row.update_columns(rank: nil) } # rubocop:disable Rails/SkipsModelValidations
    expect(ranker.sql_log.grep(/\AUPDATE/)).to eq([update_line(valid, 1), update_line(dsq, 0)])
  end

  it 'leaves no wrong rank once its UPDATEs run' do
    # (ties, a timed DSQ faster than the valid rows, a swapped pair, a timeless row with a rank)
    [[30, 1], [30, 2], [25, 1, { disqualified: true }], [33, 5], [32, 4], [0, 3]].each { |seconds, rank, flags| mir(seconds, rank, **flags.to_h) }
    updates = ranker.sql_log.grep(/\AUPDATE/)
    # (the UPDATE statements only: the example runs inside the spec transaction)
    updates.each { |line| GogglesDb::Meeting.connection.execute(line.split(';').first) }
    expect(updates.size).to eq(5)
    expect(Recompute::WrongRanks.call(season_id: meeting.season_id, meeting_id: meeting.id)).to eq([])
  end

  it 'prefers the season to the meeting and needs one of them' do
    expect(described_class.new(season: meeting.season, meeting:).meeting).to be_nil
    expect { described_class.new }.to raise_error(ArgumentError)
  end
end

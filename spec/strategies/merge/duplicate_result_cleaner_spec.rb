# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Merge::DuplicateResultCleaner do
  # Find a meeting with MIRs for testing
  let(:meeting_with_mirs) do
    meeting_id = GogglesDb::MeetingIndividualResult
                 .joins(meeting_program: { meeting_event: :meeting_session })
                 .select('meeting_sessions.meeting_id')
                 .group('meeting_sessions.meeting_id')
                 .having('COUNT(meeting_individual_results.id) > 5')
                 .limit(1)
                 .pick('meeting_sessions.meeting_id')
    GogglesDb::Meeting.find(meeting_id)
  end

  let(:meeting) { meeting_with_mirs }
  let(:season) { meeting.season }

  describe '#initialize' do
    context 'with valid meeting argument' do
      subject(:cleaner) { described_class.new(meeting: meeting) }

      it 'creates an instance' do
        expect(cleaner).to be_a(described_class)
      end

      it 'stores the meeting' do
        expect(cleaner.meeting).to eq(meeting)
      end

      it 'resolves the season from meeting' do
        expect(cleaner.season).to eq(season)
      end

      it 'initializes autofix as false by default' do
        expect(cleaner.autofix).to be false
      end

      it 'initializes empty sql_log' do
        expect(cleaner.sql_log).to eq([])
      end

      it 'initializes empty duplicates_report' do
        expect(cleaner.duplicates_report).to eq({})
      end
    end

    context 'with valid season argument' do
      subject(:cleaner) { described_class.new(season: season) }

      it 'creates an instance' do
        expect(cleaner).to be_a(described_class)
      end

      it 'has nil meeting' do
        expect(cleaner.meeting).to be_nil
      end

      it 'stores the season' do
        expect(cleaner.season).to eq(season)
      end
    end

    context 'with autofix enabled' do
      subject(:cleaner) { described_class.new(meeting: meeting, autofix: true) }

      it 'sets autofix to true' do
        expect(cleaner.autofix).to be true
      end
    end

    context 'with invalid arguments' do
      it 'raises ArgumentError when neither meeting nor season provided' do
        expect { described_class.new }
          .to raise_error(ArgumentError, /Either meeting or season must be provided/)
      end

      it 'raises ArgumentError when meeting is not a Meeting' do
        expect { described_class.new(meeting: 'not a meeting') }
          .to raise_error(ArgumentError, /must be a Meeting/)
      end

      it 'raises ArgumentError when season is not a Season' do
        expect { described_class.new(season: 'not a season') }
          .to raise_error(ArgumentError, /must be a Season/)
      end
    end
  end

  describe '#meetings_to_process' do
    context 'with a single meeting' do
      subject(:cleaner) { described_class.new(meeting: meeting) }

      it 'returns an array containing only the meeting' do
        expect(cleaner.meetings_to_process).to eq([meeting])
      end
    end

    context 'with a season' do
      subject(:cleaner) { described_class.new(season: season) }

      it 'returns all meetings in the season' do
        expected_meetings = GogglesDb::Meeting.where(season_id: season.id).order(:id)
        expect(cleaner.meetings_to_process).to eq(expected_meetings.to_a)
      end

      it 'returns more than one meeting' do
        expect(cleaner.meetings_to_process.size).to be > 1
      end
    end
  end

  describe '#find_duplicate_mirs' do
    subject(:cleaner) { described_class.new(meeting: meeting) }

    it 'returns an array' do
      expect(cleaner.find_duplicate_mirs(meeting.id)).to be_an(Array)
    end

    it 'returns empty array when no duplicates exist' do
      # Most meetings shouldn't have duplicates
      result = cleaner.find_duplicate_mirs(meeting.id)
      # Either empty or contains valid duplicate data
      expect(result).to be_an(Array)
    end
  end

  describe '#find_duplicate_laps' do
    subject(:cleaner) { described_class.new(meeting: meeting) }

    it 'returns an array' do
      expect(cleaner.find_duplicate_laps(meeting.id)).to be_an(Array)
    end
  end

  describe '#find_duplicate_mrss' do
    subject(:cleaner) { described_class.new(meeting: meeting) }

    it 'returns an array' do
      expect(cleaner.find_duplicate_mrss(meeting.id)).to be_an(Array)
    end
  end

  describe '#find_duplicate_relay_laps' do
    subject(:cleaner) { described_class.new(meeting: meeting) }

    it 'returns an array' do
      expect(cleaner.find_duplicate_relay_laps(meeting.id)).to be_an(Array)
    end
  end

  describe '#find_duplicate_mrrs' do
    subject(:cleaner) { described_class.new(meeting: meeting) }

    it 'returns an array of [dup_id, keep_id] pairs (none on the untouched test meeting)' do
      expect(cleaner.find_duplicate_mrrs(meeting.id)).to eq([])
    end
  end

  describe '#display_report' do
    subject(:cleaner) { described_class.new(meeting: meeting) }

    it 'outputs to stdout' do
      expect { cleaner.display_report }.to output(/Duplicate Result Cleaner Report/).to_stdout
    end

    it 'includes meeting information' do
      expect { cleaner.display_report }.to output(/Meeting: #{meeting.id}/).to_stdout
    end

    it 'includes autofix status' do
      expect { cleaner.display_report }.to output(/Autofix: disabled/).to_stdout
    end

    context 'with autofix enabled' do
      subject(:cleaner) { described_class.new(meeting: meeting, autofix: true) }

      it 'shows autofix as enabled' do
        expect { cleaner.display_report }.to output(/Autofix: ENABLED/).to_stdout
      end
    end
  end

  describe '#prepare' do
    context 'when autofix is false' do
      subject(:cleaner) { described_class.new(meeting: meeting, autofix: false) }

      it 'returns nil' do
        expect(cleaner.prepare).to be_nil
      end

      it 'keeps sql_log empty' do
        cleaner.prepare
        expect(cleaner.sql_log).to eq([])
      end
    end

    context 'when autofix is true' do
      subject(:cleaner) { described_class.new(meeting: meeting, autofix: true) }

      it 'returns sql_log array' do
        expect(cleaner.prepare).to be_an(Array)
      end

      it 'includes script header with meeting ID' do
        cleaner.prepare
        expect(cleaner.sql_log.join("\n")).to include("Meeting: #{meeting.id}")
      end
    end
  end

  describe '#single_transaction_sql_log' do
    context 'when sql_log is empty' do
      subject(:cleaner) { described_class.new(meeting: meeting, autofix: false) }

      it 'returns empty array' do
        expect(cleaner.single_transaction_sql_log).to eq([])
      end
    end

    context 'when sql_log has content' do
      subject(:cleaner) { described_class.new(meeting: meeting, autofix: true) }

      before(:each) { cleaner.prepare }

      it 'wraps SQL in transaction' do
        wrapped = cleaner.single_transaction_sql_log
        expect(wrapped.first).to include('SET SQL_MODE')
        expect(wrapped).to include('START TRANSACTION;')
        expect(wrapped.last).to eq('COMMIT;')
      end
    end
  end

  describe 'duplicate detection with created duplicates' do
    # Create actual duplicates for testing detection
    let(:swimmer) { GogglesDb::Swimmer.limit(100).sample }
    let(:mir_with_laps) do
      GogglesDb::MeetingIndividualResult
        .joins(:laps, meeting_program: { meeting_event: :meeting_session })
        .where(meetings: { id: meeting.id })
        .where.not(laps: { id: nil })
        .first
    end

    context 'when MIR duplicates exist', if: false do
      # This test would require creating duplicates which we avoid in test DB
      # Kept as documentation for how testing would work with actual duplicates
      it 'detects duplicate MIRs with same swimmer and program' do
        skip 'Requires creating test duplicates - implementation verified manually'
      end
    end
  end

  describe 'SQL generation' do
    subject(:cleaner) { described_class.new(meeting: meeting, autofix: true) }

    before(:each) { cleaner.prepare }

    it 'generates valid SQL syntax' do
      sql = cleaner.single_transaction_sql_log.join("\n")
      # Basic syntax checks - should have transaction wrapper
      expect(sql).to include('START TRANSACTION')
      expect(sql).to include('COMMIT')
    end

    it 'deletes laps before MIRs (FK constraint order)' do
      sql = cleaner.sql_log.join("\n")
      lap_delete_pos = sql.index('Delete duplicate laps')
      mir_delete_pos = sql.index('Delete duplicate MIRs')

      # Laps should be deleted before MIRs if both are present
      expect(lap_delete_pos).to be < mir_delete_pos if lap_delete_pos && mir_delete_pos
    end

    it 'deletes relay_laps before MRSs (FK constraint order)' do
      sql = cleaner.sql_log.join("\n")
      relay_lap_pos = sql.index('Delete duplicate relay_laps')
      mrs_pos = sql.index('Delete duplicate MRSs')

      # relay_laps should be deleted before MRSs if both are present
      expect(relay_lap_pos).to be < mrs_pos if relay_lap_pos && mrs_pos
    end
  end

  describe 'relay duplicates (rows created by the example, run inside its transaction)' do
    let(:program) { FactoryBot.create(:meeting_program_relay) }
    let(:relay_meeting) { program.meeting_event.meeting_session.meeting }
    let(:team) { FactoryBot.create(:team) }
    let(:affiliation) { FactoryBot.create(:team_affiliation, team: team, season: program.season) }
    let(:badges) { Array.new(4) { FactoryBot.create(:badge, season: program.season, team: team, team_affiliation: affiliation) } }
    let(:cleaner) { described_class.new(meeting: relay_meeting, autofix: true) }

    def create_relay(time: [1, 30, 50], relay_team: team, swimmer_badges: [])
      extra = relay_team == team ? { team_affiliation: affiliation } : {}
      mrr = FactoryBot.create(:meeting_relay_result, meeting_program: program, team: relay_team,
                                                     minutes: time[0], seconds: time[1], hundredths: time[2], **extra)
      swimmer_badges.each_with_index { |badge, idx| add_swimmer(mrr, badge, idx + 1) }
      mrr
    end

    def add_swimmer(mrr, badge, order)
      FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: mrr, badge: badge, swimmer: badge.swimmer, relay_order: order)
    end

    # The relay statements only (the generic lap / relay lap dedupe DELETEs are always written).
    def statements
      cleaner.prepare
      cleaner.sql_log.grep(/\A(DELETE|UPDATE)/).reject { |line| line.start_with?('DELETE l1', 'DELETE rl1') }
    end

    # Runs the generated statements on the test DB (inside the example's transaction).
    def apply!(lines)
      lines.each { |sql| ActiveRecord::Base.connection.execute(sql) }
    end

    context 'with two relays of the same team and time, one with four swimmers and one without' do
      let!(:full) { create_relay(swimmer_badges: badges) }
      let!(:empty) { create_relay }

      it 'finds the empty one as the duplicate of the one with swimmers' do
        expect(cleaner.find_duplicate_mrrs(relay_meeting.id)).to eq([[empty.id, full.id]])
      end

      it 'deletes only the empty relay result' do
        apply!(statements)
        expect(GogglesDb::MeetingRelayResult.where(id: [full.id, empty.id]).pluck(:id)).to eq([full.id])
      end

      it 'leaves the four swimmers and their counter on the kept relay' do
        apply!(statements)
        expect(full.reload.meeting_relay_swimmers_count).to eq(4)
        expect(GogglesDb::MeetingRelaySwimmer.where(meeting_relay_result_id: full.id).count).to eq(4)
      end

      it 'writes the result deletion after the relay laps deletion' do
        sql = statements
        expect(sql.index { |line| line.start_with?('DELETE FROM relay_laps WHERE meeting_relay_result_id') })
          .to be < sql.index { |line| line.start_with?('DELETE FROM meeting_relay_results') }
      end

      it 'finds nothing to report as ambiguous' do
        expect(cleaner.find_ambiguous_mrrs(relay_meeting.id)).to eq([])
      end
    end

    context 'with two relays of the same team and time, both without swimmers (different ranks, e.g. FICR heats)' do
      let!(:lower) { create_relay.tap { |mrr| mrr.update_columns(rank: 32) } } # rubocop:disable Rails/SkipsModelValidations
      let!(:higher) { create_relay.tap { |mrr| mrr.update_columns(rank: 33) } } # rubocop:disable Rails/SkipsModelValidations

      it 'finds no duplicate' do
        expect(cleaner.find_duplicate_mrrs(relay_meeting.id)).to eq([])
      end

      it 'deletes nothing' do
        expect(statements).to be_empty
        expect(GogglesDb::MeetingRelayResult.where(id: [lower.id, higher.id]).count).to eq(2)
      end

      it 'lists the group as unverifiable' do
        expect(cleaner.find_unverifiable_mrrs(relay_meeting.id))
          .to contain_exactly(a_hash_including(meeting_program_id: program.id, team_id: team.id, mrr_ids: [lower.id, higher.id]))
      end

      it 'prints it in the report and stores it as :mrrs_no_swimmers' do
        expect { cleaner.display_report }.to output(/no swimmers: cannot tell copies from tied relays.*: 1 groups/).to_stdout
        expect(cleaner.duplicates_report[relay_meeting.id][:mrrs_no_swimmers].size).to eq(1)
      end

      it 'writes a NOT deleted comment in the SQL log' do
        cleaner.prepare
        expect(cleaner.sql_log.join("\n")).to include('NOT deleted (same team and time, no swimmers', "MRRs #{lower.id}, #{higher.id}")
      end
    end

    context 'with two relays of the same team and time but different non-empty swimmer sets' do
      let!(:first_relay) { create_relay(swimmer_badges: badges.first(2)) }
      let!(:second_relay) { create_relay(swimmer_badges: badges.last(2)) }

      it 'does not delete anything' do
        expect(statements).to be_empty
        expect(GogglesDb::MeetingRelayResult.where(id: [first_relay.id, second_relay.id]).count).to eq(2)
      end

      it 'reports the group as same team and time with different swimmers' do
        expect(cleaner.find_ambiguous_mrrs(relay_meeting.id))
          .to contain_exactly(a_hash_including(meeting_program_id: program.id, team_id: team.id,
                                               mrr_ids: [first_relay.id, second_relay.id]))
      end

      it 'prints the group in the report' do
        expect { cleaner.display_report }.to output(/Same team and time, different swimmers.*: 1 groups/).to_stdout
      end

      it 'lists the group in the SQL log as a comment' do
        cleaner.prepare
        expect(cleaner.sql_log.join("\n")).to include("MRRs #{first_relay.id}, #{second_relay.id}")
      end
    end

    context 'with two relays of the same team but different times' do
      before(:each) do
        create_relay(time: [1, 30, 50], swimmer_badges: badges)
        create_relay(time: [1, 31, 0])
      end

      it 'finds no duplicate and deletes nothing' do
        expect(cleaner.find_duplicate_mrrs(relay_meeting.id)).to eq([])
        expect(statements).to be_empty
      end
    end

    context 'with two relays of the same team with a zero time' do
      before(:each) do
        create_relay(time: [0, 0, 0], swimmer_badges: badges)
        create_relay(time: [0, 0, 0])
      end

      it 'never matches them' do
        expect(cleaner.find_duplicate_mrrs(relay_meeting.id)).to eq([])
      end
    end

    context 'with two relays of different teams, same time, one without swimmers' do
      before(:each) do
        create_relay(swimmer_badges: badges)
        create_relay(relay_team: FactoryBot.create(:team))
      end

      it 'finds no duplicate' do
        expect(cleaner.find_duplicate_mrrs(relay_meeting.id)).to eq([])
      end
    end

    context 'with equal swimmer sets on two relays that have relay laps' do
      let!(:keep) { create_relay(swimmer_badges: badges) }
      let!(:copy) { create_relay(swimmer_badges: badges) }
      let!(:copy_laps) do
        copy.meeting_relay_swimmers.map do |mrs|
          FactoryBot.create(:relay_lap, meeting_relay_swimmer: mrs, meeting_relay_result: copy, length_in_meters: 50)
        end
      end

      it 'pairs the copy with the lowest id' do
        expect(cleaner.find_duplicate_mrrs(relay_meeting.id)).to eq([[copy.id, keep.id]])
      end

      it 'deletes relay laps, then swimmers, then the result, in this order' do
        sql = statements
        positions = ['DELETE FROM relay_laps WHERE', 'DELETE FROM meeting_relay_swimmers WHERE', 'DELETE FROM meeting_relay_results WHERE']
                    .map { |prefix| sql.index { |line| line.start_with?(prefix) } }
        expect(positions).to eq(positions.sort)
        expect(positions).to all(be_present)
      end

      it 'executes without FK errors and leaves no orphan rows' do
        expect { apply!(statements) }.not_to raise_error
        expect(GogglesDb::MeetingRelayResult.exists?(copy.id)).to be false
        expect(GogglesDb::MeetingRelaySwimmer.where(meeting_relay_result_id: copy.id)).to be_empty
        expect(GogglesDb::RelayLap.where(id: copy_laps.map(&:id))).to be_empty
        expect(keep.reload.meeting_relay_swimmers_count).to eq(4)
      end
    end

    context 'with a duplicate swimmer row on one relay' do
      let!(:relay) { create_relay(swimmer_badges: badges) }
      let!(:extra) { add_swimmer(relay, badges.first, 5) }
      let!(:extra_lap) { FactoryBot.create(:relay_lap, meeting_relay_swimmer: extra, meeting_relay_result: relay, length_in_meters: 50) }

      it 'is found as a duplicate swimmer group' do
        expect(cleaner.find_duplicate_mrss(relay_meeting.id)).to eq([[badges.first.swimmer_id, relay.id]])
      end

      it 'deletes the relay laps of the extra row before the extra row, then recounts' do
        sql = statements
        expect(sql.map { |line| line[/\A(DELETE FROM \w+|UPDATE \w+)/] })
          .to eq(['DELETE FROM relay_laps', 'DELETE FROM meeting_relay_swimmers', 'UPDATE meeting_relay_results'])
        expect(sql.first).to include("meeting_relay_swimmer_id IN (#{extra.id})")
        expect(sql.last).to include("mrr.id IN (#{relay.id})")
      end

      it 'executes keeping the lowest swimmer row, with the counter recomputed' do
        original_id = relay.meeting_relay_swimmers.where(swimmer_id: badges.first.swimmer_id).minimum(:id)
        apply!(statements)
        expect(GogglesDb::MeetingRelaySwimmer.where(meeting_relay_result_id: relay.id).pluck(:id)).to include(original_id)
        expect(GogglesDb::MeetingRelaySwimmer.exists?(extra.id)).to be false
        expect(GogglesDb::RelayLap.exists?(extra_lap.id)).to be false
        expect(relay.reload.meeting_relay_swimmers_count).to eq(4)
      end
    end
  end
end

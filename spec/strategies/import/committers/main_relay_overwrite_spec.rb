# frozen_string_literal: true

require 'rails_helper'

# Relay re-import corrections end to end (plan phase C3): LT4 source -> Import::Phase5Populator (RelayBinder) ->
# the relay overwrite block of the Phase 5 file (DataFix::RelayResultOverwriteReconciler, as the build refreshes it)
# -> Import::Committers::Main#commit_all (Import::Committers::RelayOverwrite) -> DB rows and SQL log.
# One team of the 'relay overwrite fixture' (4x50 SL women, season 242); the stored relays of the team sit in the
# 120-159 program, as a first FICR import filed them, the source prints each relay under its own category.
RSpec.describe Import::Committers::Main, type: :strategy do
  include_context 'with a relay overwrite fixture'

  let(:categories_cache) { PdfResults::CategoriesCache.cached_for(season) }
  let(:relay_key) { DataFix::OverwriteMetadata::RELAY_META_KEY }

  before(:each) do
    badges
    relay_overwrite_program('120-159')
    relay_overwrite_program('160-199')
  end

  def phase_path(phase) = File.join(tmp_dir, "relay-overwrite-lt4-phase#{phase}.json")
  def swimmer_key(swimmer) = "F|#{swimmer.last_name}|#{swimmer.first_name}|1980"

  # A source relay of the team printed under +category+; +members+ indexes into swimmers (one per leg, 43.00 each).
  def relay(timing, members, category:, rank: '1')
    laps = members.each_with_index.map do |member, idx|
      { 'distance' => "#{(idx + 1) * 50}m", 'delta' => '43.00', 'swimmer' => "#{swimmer_key(swimmers[member])}|#{team.name}" }
    end
    { 'ranking' => rank, 'team' => team.name, 'timing' => timing, 'category' => category, 'laps' => laps }
  end

  def write_source!(relays)
    event_hash = { 'eventCode' => '4X50SL', 'eventGender' => 'F', 'eventLength' => '4x50', 'eventStroke' => 'SL', 'relay' => true,
                   'sessionOrder' => 1, 'eventDescription' => '4x50 m Stile Libero Femmine', 'results' => relays }
    File.write(source_path, JSON.generate('layoutType' => 4, 'seasonId' => 242, 'dates' => '2025-03-15', 'events' => [event_hash]))
  end

  def write_json(phase, data) = File.write(phase_path(phase), JSON.pretty_generate('_meta' => {}, 'data' => data))

  def write_phase_files!
    write_json(1, phase1_data)
    write_json(2, phase2_data)
    write_json(3, phase3_data)
    write_json(4, 'sessions' => [{ 'session_order' => 1, 'events' => [phase4_event] }])
  end

  def phase1_data
    { 'id' => meeting.id, 'season_id' => season.id, 'name' => meeting.description, 'header_date' => '2025-03-15',
      'meeting_session' => [{ 'id' => meeting_session.id, 'session_order' => 1, 'description' => meeting_session.description,
                              'day_part_type_id' => meeting_session.day_part_type_id }] }
  end

  def phase2_data
    { 'teams' => [{ 'key' => team.name, 'name' => team.name, 'editable_name' => team.editable_name, 'team_id' => team.id }],
      'team_affiliations' => [{ 'team_key' => team.name, 'season_id' => season.id, 'team_id' => team.id,
                                'team_affiliation_id' => affiliation.id, 'name' => team.name }] }
  end

  def phase4_event
    { 'key' => 'S4X50SL', 'id' => event.id, 'meeting_event_id' => event.id, 'session_order' => 1, 'event_type_id' => event.event_type_id,
      'event_order' => event.event_order, 'heat_type_id' => event.heat_type_id }
  end

  def phase3_data
    { 'season_id' => season.id,
      'swimmers' => swimmers.map { |swimmer| { 'key' => swimmer_key(swimmer), 'swimmer_id' => swimmer.id, 'gender_type_code' => 'F' } },
      'badges' => badges.map do |badge|
        { 'swimmer_key' => swimmer_key(badge.swimmer), 'team_key' => team.name, 'season_id' => season.id, 'swimmer_id' => badge.swimmer_id,
          'team_id' => team.id, 'category_type_id' => badge_category.id, 'category_type_code' => badge_category.code, 'badge_id' => badge.id }
      end }
  end

  # Stages the source, then refreshes the relay overwrite block as Pipeline::Recipes.build_phase5 does (with the given
  # switches; a block can change the snapshot as the Step 5 actions do).
  def build!(relays, correction: true, purge: false)
    write_source!(relays)
    write_phase_files!
    Import::Phase5Populator.new(source_path:, phase1_path: phase_path(1), phase2_path: phase_path(2), phase3_path: phase_path(3),
                                phase4_path: phase_path(4), categories_cache:, progress: Import::Progress::Null.new).populate!
    block = DataFix::OverwriteMetadata.refresh_overwrite(overwrite: nil, meeting_id: meeting.id, import_rows: staged_relay_rows, key: relay_key)
                                      .merge('correction_enabled' => correction, 'purge_enabled' => purge)
    block['snapshot'] = yield(block['snapshot']) if block_given?
    DataFix::OverwriteMetadata.store_overwrite!(phase_path(5), block, key: relay_key)
  end

  def committer
    @committer ||= described_class.new(source_path:, **(1..5).to_h { |phase| [:"phase#{phase}_path", phase_path(phase)] })
  end

  def team_relays = GogglesDb::MeetingRelayResult.unscoped.joins(:meeting_program).where(meeting_programs: { meeting_event_id: event.id }, team_id: team.id)
  def legs_of(mrr) = GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: mrr.id).order(:relay_order)
  def category_of(mrr) = GogglesDb::MeetingProgram.unscoped.find(mrr.reload.meeting_program_id).category_type.code
  def program_exists?(code) = GogglesDb::MeetingProgram.unscoped.exists?(id: relay_overwrite_program(code).id)
  def sql = committer.sql_log.join("\n")
  def sql_lines = committer.sql_log.flat_map { |entry| entry.split("\n") }

  # The relays of the team in the event, their legs and the programs of the event (the end state of a commit).
  def end_state
    {
      relays: team_relays.order(:id).pluck(:id, :meeting_program_id, :minutes, :seconds, :hundredths, :rank, :meeting_relay_swimmers_count),
      legs: GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: team_relays.select(:id)).order(:id)
                                          .pluck(:id, :meeting_relay_result_id, :relay_order, :swimmer_id),
      programs: GogglesDb::MeetingProgram.unscoped.where(meeting_event_id: event.id).order(:id).pluck(:id, :category_type_id, :gender_type_id)
    }
  end

  describe '(a) the relays of an event stored in one program' do
    let!(:first) { store_relay('120-159', "2'50.00", members: [0, 1, 2, 3]) }
    let!(:second) { store_relay('120-159', "2'55.00", members: [4, 5, 6, 7], rank: 2) }

    before(:each) do
      build!([relay("2'50.00", [0, 1, 2, 3], category: '160-199'), relay("2'55.00", [4, 5, 6, 7], category: '200-239')])
    end

    it 'moves each one to its category with its swimmers, duplicates nothing and sweeps the emptied program', :aggregate_failures do
      leg_ids = [first, second].map { |mrr| legs_of(mrr).pluck(:id) }

      expect { committer.commit_all }.not_to(change(team_relays, :count))

      expect([category_of(first), category_of(second)]).to eq(%w[160-199 200-239])
      expect([legs_of(first).pluck(:id), legs_of(second).pluck(:id)]).to eq(leg_ids)
      expect(legs_of(second).pluck(:swimmer_id)).to eq(swimmers[4, 4].map(&:id))
      expect(committer.stats).to include(mrrs_reassigned: 2, mrrs_created: 0, mrss_created: 0, programs_deleted: 1, programs_created: 1)
      expect(program_exists?('120-159')).to be(false)
      expect(sql).to include("UPDATE `meeting_relay_results`\r\n  SET `meeting_program_id`=#{relay_overwrite_program('160-199').id}\r\n  " \
                             "WHERE `id`=#{first.id};")
    end

    # (e) the SQL log of (a) replayed on a copy of the DB before the commit (production) gives the same end state
    it 'logs a script that replayed on the DB before the commit gives the same end state', :aggregate_failures do
      committed = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        committer.commit_all
        committed = end_state
        raise ActiveRecord::Rollback
      end
      expect(end_state).not_to eq(committed)

      statements = committer.sql_log.reject do |entry|
        entry.strip.empty? || entry.strip.start_with?('--') || entry.match?(/\A\s*(SET (SQL_MODE|AUTOCOMMIT)|START TRANSACTION|COMMIT|ROLLBACK)\b/)
      end
      statements.each { |statement| ActiveRecord::Base.connection.execute(statement) }

      expect(end_state).to eq(committed)
    end
  end

  describe '(b) the Saronno shape: two relays of the team with the same time in two programs, one stored relay without swimmers' do
    let!(:stored) { store_relay('120-159', "2'53.55") }

    it 'moves the stored relay to the first one (source order), gives it its legs and creates the second', :aggregate_failures do
      build!([relay("2'53.55", [0, 1, 2, 3], category: '160-199'), relay("2'53.55", [4, 5, 6, 7], category: '200-239', rank: '2')])

      expect { committer.commit_all }.to change(team_relays, :count).by(1)

      expect(category_of(stored)).to eq('160-199')
      expect(legs_of(stored).pluck(:swimmer_id)).to eq(swimmers.first(4).map(&:id))
      created = team_relays.where.not(id: stored.id).sole
      expect(category_of(created)).to eq('200-239')
      expect(committer.stats).to include(mrrs_reassigned: 1, mrrs_created: 1, programs_deleted: 1)
    end
  end

  describe "(c) 'keep' chosen for a paired relay" do
    let!(:first) { store_relay('120-159', "2'50.00", members: [0, 1, 2, 3]) }

    it 'creates the source relay and leaves the stored one untouched', :aggregate_failures do
      build!([relay("2'50.00", [0, 1, 2, 3], category: '160-199')]) do |snapshot|
        DataFix::RelayResultOverwriteReconciler.update_action(snapshot:, candidate_id: first.id, action: 'keep')
      end
      before = first.attributes.except('updated_at')

      expect { committer.commit_all }.to change(team_relays, :count).by(1)

      expect(first.reload.attributes.except('updated_at')).to eq(before)
      expect(committer.stats).to include(mrrs_reassigned: 0, mrrs_created: 1, programs_deleted: 0)
      expect(program_exists?('120-159')).to be(true)
    end

    it 'does the same with Correction off (the correction stays inert)' do
      build!([relay("2'50.00", [0, 1, 2, 3], category: '160-199')], correction: false)

      expect { committer.commit_all }.to change(team_relays, :count).by(1)
      expect(category_of(first)).to eq('120-159')
    end
  end

  describe '(d) a provable duplicate of a bound relay' do
    let!(:bound) { store_relay('160-199', "2'50.00", members: [0, 1, 2, 3]) }
    let!(:duplicate) { store_relay('120-159', "2'50.00", members: [0, 1, 2, 3]) }
    let!(:sub_leg_lap) do
      leg = legs_of(duplicate).find_by!(relay_order: 1)
      FactoryBot.create(:relay_lap, meeting_relay_swimmer: leg, meeting_relay_result: duplicate, swimmer: swimmers[0], team:, length_in_meters: 25)
    end
    let(:relays) { [relay("2'50.00", [0, 1, 2, 3], category: '160-199')] }

    it 'is deleted with Purge on and merge off: relay laps, relay swimmers, then the relay', :aggregate_failures do
      build!(relays, purge: true) do |snapshot|
        DataFix::RelayResultOverwriteReconciler.update_merge_selection(snapshot:, candidate_id: duplicate.id, merge: false)
      end

      committer.commit_all

      expect(GogglesDb::MeetingRelayResult.unscoped.exists?(id: duplicate.id)).to be(false)
      expect(GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: duplicate.id)).to be_empty
      expect(GogglesDb::RelayLap.unscoped.exists?(id: sub_leg_lap.id)).to be(false)
      expect(committer.stats).to include(mrrs_deleted: 1, mrss_deleted: 4, relay_laps_deleted: 1, mrrs_merged: 0, programs_deleted: 1)
      deletes = sql_lines.grep(/\ADELETE FROM `(relay_laps|meeting_relay_swimmers|meeting_relay_results)`/).map { |line| line[/`(\w+)`/, 1] }
      expect(deletes).to eq(%w[relay_laps meeting_relay_swimmers meeting_relay_results])
    end

    it 'is merged by default with Purge on: its relay laps move to the bound relay, then it is deleted', :aggregate_failures do
      build!(relays, purge: true)

      committer.commit_all

      expect(GogglesDb::MeetingRelayResult.unscoped.exists?(id: duplicate.id)).to be(false)
      target_leg = legs_of(bound).find_by!(relay_order: 1)
      expect(sub_leg_lap.reload).to have_attributes(meeting_relay_result_id: bound.id, meeting_relay_swimmer_id: target_leg.id)
      expect(target_leg.reload.relay_laps_count).to eq(1)
      expect(committer.stats).to include(mrrs_merged: 1, relay_laps_merged: 1, mrrs_deleted: 0)
    end

    it 'stays with Purge off (the default deletion is inert)', :aggregate_failures do
      build!(relays)

      committer.commit_all

      expect(GogglesDb::MeetingRelayResult.unscoped.exists?(id: duplicate.id)).to be(true)
      expect(committer.stats).to include(mrrs_deleted: 0, mrrs_merged: 0, mrrs_created: 0)
    end
  end

  describe 'fail-closed checks' do
    let!(:first) { store_relay('120-159', "2'50.00", members: [0, 1, 2, 3]) }

    it 'refuses a snapshot whose stored relay changed since it was built (stale), before any write', :aggregate_failures do
      build!([relay("2'50.00", [0, 1, 2, 3], category: '160-199')])
      first.update!(seconds: 51)

      expect { committer.commit_all }.to raise_error(StandardError, /Stale relay-result overwrite/)
      expect(category_of(first)).to eq('120-159')
    end

    it 'refuses a snapshot of an unknown version, before any write', :aggregate_failures do
      build!([relay("2'50.00", [0, 1, 2, 3], category: '160-199')]) { |snapshot| snapshot.merge('version' => 4) }

      expect { committer.commit_all }.to raise_error(ArgumentError, /Invalid relay-result overwrite snapshot/)
      expect(category_of(first)).to eq('120-159')
    end
  end
end

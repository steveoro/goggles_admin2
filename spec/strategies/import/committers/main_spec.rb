# frozen_string_literal: true

require 'rails_helper'
require 'bigdecimal'

# rubocop:disable-next RSpec/InstanceVariable
RSpec.describe Import::Committers::Main do
  let(:season) do
    # Random FIN-type season from the last available ones:
    # (badges, affiliations and results may exist already for some swimmers, but not always)
    GogglesDb::Season.for_season_type(GogglesDb::SeasonType.mas_fin).last(5).sample
  end

  # Temp dummy source file base:
  let(:source_path) { Rails.root.join('spec/fixtures/import/sample_meeting.json').to_s }
  # Use a new empty fake season if needed:
  let(:new_fin_season) do
    FactoryBot.create(:season,
                      season_type_id: GogglesDb::SeasonType::MAS_FIN_ID,
                      edition_type_id: GogglesDb::EditionType::YEARLY_ID,
                      timing_type_id: GogglesDb::TimingType::AUTOMATIC_ID)
  end

  describe '#hydrate_phase2_team_links_from_affiliations!' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |p| File.write(p, '{}') } }
    let(:committer) { create_committer(src_path) }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    it 'preserves explicit new-team intent by clearing stale affiliation links' do
      canonical_team = FactoryBot.create(:team)
      canonical_affiliation = FactoryBot.create(:team_affiliation, team: canonical_team, season: season)

      teams_data = [{ 'key' => 'Sociale Sport ssd', 'team_id' => nil }]
      affiliations_data = [{
        'team_key' => 'Sociale Sport ssd',
        'team_id' => nil,
        'season_id' => season.id,
        'team_affiliation_id' => canonical_affiliation.id
      }]

      committer.send(:hydrate_phase2_team_links_from_affiliations!, teams_data, affiliations_data)

      expect(teams_data.first['team_id']).to be_nil
      expect(affiliations_data.first['team_affiliation_id']).to be_nil
      expect(affiliations_data.first['team_id']).to be_nil
      expect(affiliations_data.first['season_id']).to eq(season.id)
      expect(committer.stats[:affiliation_links_auto_fixed]).to be >= 1
    end

    it 'propagates canonical team_id when incoming team is explicitly linked to an existing row' do
      canonical_team = FactoryBot.create(:team)
      wrong_team = FactoryBot.create(:team)
      canonical_affiliation = FactoryBot.create(:team_affiliation, team: canonical_team, season: season)

      teams_data = [{ 'key' => 'Sociale Sport ssd', 'team_id' => wrong_team.id }]
      affiliations_data = [{
        'team_key' => 'Sociale Sport ssd',
        'team_id' => wrong_team.id,
        'season_id' => season.id,
        'team_affiliation_id' => canonical_affiliation.id
      }]

      committer.send(:hydrate_phase2_team_links_from_affiliations!, teams_data, affiliations_data)

      expect(teams_data.first['team_id']).to eq(canonical_team.id)
      expect(affiliations_data.first['team_affiliation_id']).to eq(canonical_affiliation.id)
      expect(affiliations_data.first['team_id']).to eq(canonical_team.id)
      expect(affiliations_data.first['season_id']).to eq(season.id)
      expect(committer.stats[:team_links_auto_fixed]).to be >= 1
      expect(committer.stats[:affiliation_links_auto_fixed]).to be >= 1
    end
  end

  # Helper to generate phase paths from source
  def phase_path_for(source, phase_num)
    dir = File.dirname(source)
    base = File.basename(source, '.json')
    File.join(dir, "#{base}-phase#{phase_num}.json")
  end

  # Helper to write phase JSON files
  def write_phase_json(source, phase_num, data)
    path = phase_path_for(source, phase_num)
    content = { '_meta' => { 'generated_at' => Time.now.iso8601 }, 'data' => data }
    File.write(path, JSON.pretty_generate(content))
    path
  end

  # Helper to create committer with proper paths
  def create_committer(source)
    described_class.new(
      source_path: source,
      phase1_path: phase_path_for(source, 1),
      phase2_path: phase_path_for(source, 2),
      phase3_path: phase_path_for(source, 3),
      phase4_path: phase_path_for(source, 4),
      phase5_path: phase_path_for(source, 5)
    )
  end

  describe 'initialization' do
    it 'loads phase files when they exist' do
      Dir.mktmpdir do |tmp|
        src = File.join(tmp, 'test_meeting.json')
        File.write(src, '{}')

        # Create phase files
        write_phase_json(src, 1, { 'season_id' => season.id, 'meeting' => {}, 'sessions' => [] })
        write_phase_json(src, 2, { 'teams' => [], 'team_affiliations' => [] })

        committer = create_committer(src)
        committer.send(:load_phase_files!)

        expect(committer.instance_variable_get(:@phase1_data)).not_to be_nil
        expect(committer.instance_variable_get(:@phase2_data)).not_to be_nil
      end
    end

    it 'initializes stats hash' do
      Dir.mktmpdir do |tmp|
        src = File.join(tmp, 'test_meeting.json')
        File.write(src, '{}')

        committer = create_committer(src)
        stats = committer.stats

        expect(stats[:meetings_created]).to eq(0)
        expect(stats[:teams_created]).to eq(0)
        expect(stats[:swimmers_created]).to eq(0)
        expect(stats[:badges_created]).to eq(0)
        expect(stats[:events_created]).to eq(0)
        expect(stats[:team_links_auto_fixed]).to eq(0)
        expect(stats[:affiliation_links_auto_fixed]).to eq(0)
        expect(stats[:errors]).to eq([])
      end
    end
  end

  # NOTE: commit_team_affiliation, commit_badge, commit_meeting_event methods
  # were refactored to dedicated committer classes. Tests for those are in their
  # respective spec files (team_affiliation_spec.rb, badge_spec.rb, meeting_event_spec.rb).
  #
  # The Main committer now delegates to these classes via commit_phase2_entities,
  # commit_phase3_entities, commit_phase4_entities methods.

  describe '#delete_overwrite_candidates!' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |p| File.write(p, '{}') } }
    let(:committer) { create_committer(src_path) }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    it 'deletes laps before MIRs and records deletion statistics' do
      lap_scope = instance_double(ActiveRecord::Relation, count: 2, delete_all: 2)
      mir_scope = instance_double(ActiveRecord::Relation, delete_all: 2)
      allow(GogglesDb::Lap).to receive(:where).with(meeting_individual_result_id: [10, 11]).and_return(lap_scope)
      allow(GogglesDb::MeetingIndividualResult).to receive(:where).with(id: [10, 11]).and_return(mir_scope)
      committer.instance_variable_set(:@overwrite_deletion_ids, [10, 11])

      committer.send(:delete_overwrite_candidates!)

      expect(committer.stats[:laps_deleted]).to eq(2)
      expect(committer.stats[:mirs_deleted]).to eq(2)
      expect(committer.sql_log).to eq([
                                        'DELETE FROM laps WHERE meeting_individual_result_id IN (10, 11);',
                                        'DELETE FROM meeting_individual_results WHERE id IN (10, 11);'
                                      ])
    end
  end

  describe '#reconcile_reassigned_laps!' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |path| File.write(path, '{}') } }
    let(:committer) { create_committer(src_path) }
    let(:mir) { FactoryBot.create(:meeting_individual_result) }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    it 'preserves compatible old laps for an exact-timing reassignment and realigns them to the corrected program' do
      lap = FactoryBot.create(:lap, meeting_individual_result: mir, length_in_meters: 50)
      updated_program = FactoryBot.create(:meeting_program)
      mir.update!(meeting_program: updated_program)

      committer.send(:reconcile_reassigned_laps!, mir.id, { 'timing_exact' => true }, [])

      lap.reload
      expect(lap.meeting_individual_result_id).to eq(mir.id)
      expect(lap.meeting_program_id).to eq(updated_program.id)
      expect(committer.stats[:mirs_reassigned]).to eq(1)
      expect(committer.stats[:laps_reassigned]).to eq(1)
      expect(committer.sql_log.grep(/UPDATE `laps`/).size).to eq(1)
      expect(committer.sql_log.grep(/DELETE FROM laps/)).to be_empty
    end

    it 'deletes stale lengths for a timing-change reassignment and keeps authoritative lengths' do
      stale_lap = FactoryBot.create(:lap, meeting_individual_result: mir, length_in_meters: 50)
      authoritative_lap = FactoryBot.create(:lap, meeting_individual_result: mir, length_in_meters: 100)
      imported_lap = instance_double(GogglesDb::DataImportLap, length_in_meters: 100)

      committer.send(:reconcile_reassigned_laps!, mir.id, { 'timing_exact' => false }, [imported_lap])

      expect(GogglesDb::Lap.exists?(stale_lap.id)).to be(false)
      expect(GogglesDb::Lap.exists?(authoritative_lap.id)).to be(true)
      expect(committer.stats[:laps_deleted]).to eq(1)
      expect(committer.sql_log.grep(/DELETE FROM laps/).size).to eq(1)
    end

    it 'deletes all existing laps when timing changed and the authoritative row has no laps' do
      lap = FactoryBot.create(:lap, meeting_individual_result: mir, length_in_meters: 50)

      committer.send(:reconcile_reassigned_laps!, mir.id, { 'timing_exact' => false }, [])

      expect(GogglesDb::Lap.exists?(lap.id)).to be(false)
      expect(committer.stats[:laps_deleted]).to eq(1)
      expect(committer.stats[:mirs_reassigned]).to eq(1)
    end
  end

  describe 'in-place overwrite reassignment' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |path| File.write(path, '{}') } }
    let(:committer) { create_committer(src_path) }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    # rubocop:disable-next RSpec/ExampleLength, RSpec/MultipleExpectations
    it 'updates the existing MIR in place, reuses its matching lap row, and realigns surviving laps' do
      source_mir = FactoryBot.create(:meeting_individual_result, rank: 7, minutes: 0, seconds: 30, hundredths: 0)
      wrong_program = source_mir.meeting_program
      correct_category = FactoryBot.create(:category_type, season: wrong_program.category_type.season, code: 'M99', federation_code: '99')
      correct_program = FactoryBot.create(
        :meeting_program,
        meeting_event: wrong_program.meeting_event,
        category_type: correct_category,
        gender_type: wrong_program.gender_type,
        pool_type: wrong_program.pool_type,
        event_order: wrong_program.event_order
      )
      event = wrong_program.meeting_event
      program_key = [
        event.meeting_session.session_order,
        event.event_type.code,
        correct_category.code,
        correct_program.gender_type.code
      ].join('-')
      swimmer_key = "M|#{source_mir.swimmer.last_name}|#{source_mir.swimmer.first_name}|#{source_mir.swimmer.year_of_birth}|TEAM"
      import_key = "#{program_key}/#{swimmer_key}"
      data_import_mir = FactoryBot.create(
        :data_import_meeting_individual_result,
        import_key:,
        meeting_program_key: program_key,
        phase_file_path: src_path,
        meeting_program_id: correct_program.id,
        swimmer_id: source_mir.swimmer_id,
        team_id: source_mir.team_id,
        badge_id: source_mir.badge_id,
        swimmer_key:,
        team_key: 'TEAM',
        rank: 3,
        minutes: 0,
        seconds: 30,
        hundredths: 0
      )
      FactoryBot.create(
        :data_import_lap,
        parent_import_key: import_key,
        import_key: "#{import_key}/50",
        meeting_individual_result_key: import_key,
        phase_file_path: src_path,
        length_in_meters: 50,
        minutes: 0,
        seconds: 30,
        hundredths: 0,
        minutes_from_start: 0,
        seconds_from_start: 30,
        hundredths_from_start: 0
      )
      existing_lap = FactoryBot.create(
        :lap,
        meeting_individual_result: source_mir,
        meeting_program: wrong_program,
        swimmer: source_mir.swimmer,
        team: source_mir.team,
        length_in_meters: 50,
        minutes: 0,
        seconds: 31,
        hundredths: 0
      )
      reassignment = {
        'source_mir_id' => source_mir.id,
        'import_key' => import_key,
        'timing' => data_import_mir.to_timing.to_s,
        'timing_exact' => true
      }
      committer.instance_variable_set(:@overwrite_reassign_by_import_key, import_key => reassignment)
      committer.instance_variable_set(:@season_id, source_mir.badge.season_id)

      expect do
        committer.send(:commit_individual_results_for_program, program_key, correct_program.id)
      end.not_to change(GogglesDb::MeetingIndividualResult, :count)

      source_mir.reload
      expect(source_mir.meeting_program_id).to eq(correct_program.id)
      expect(source_mir.rank).to eq(3)
      expect(source_mir.seconds).to eq(30)
      expect(GogglesDb::Lap.where(meeting_individual_result_id: source_mir.id, length_in_meters: 50).count).to eq(1)
      existing_lap.reload
      expect(existing_lap.meeting_program_id).to eq(correct_program.id)
      expect(existing_lap.seconds).to eq(30)
      expect(committer.stats[:mirs_created]).to eq(0)
      expect(committer.stats[:mirs_updated]).to eq(1)
      expect(committer.stats[:mirs_reassigned]).to eq(1)
      expect(committer.stats[:laps_updated]).to eq(1)
      expect(committer.stats[:laps_reassigned]).to eq(1)
    end
  end

  describe '#merge_overwrite_candidates!' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |p| File.write(p, '{}') } }
    let(:committer) { create_committer(src_path) }
    let(:source_mir) { FactoryBot.create(:meeting_individual_result) }
    let(:target_mir) { FactoryBot.create(:meeting_individual_result, badge: source_mir.badge) }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    it 'moves source laps to the target with one bulk update and deletes the source MIR', :aggregate_failures do
      source_laps = [50, 100, 150].map do |length|
        FactoryBot.create(:lap, meeting_individual_result: source_mir, length_in_meters: length)
      end

      committer.instance_variable_set(:@overwrite_merge_targets, {
                                        source_mir.id => {
                                          'import_key' => 'import-target',
                                          'program_key' => '1-50SL-M55-M',
                                          'meeting_program_id' => target_mir.meeting_program_id,
                                          'swimmer_id' => target_mir.swimmer_id,
                                          'team_id' => target_mir.team_id,
                                          'timing' => target_mir.to_timing.to_s
                                        }
                                      })
      committer.instance_variable_set(:@mir_id_by_import_key, { 'import-target' => target_mir.id })

      committer.send(:merge_overwrite_candidates!)

      source_laps.each do |source_lap|
        source_lap.reload
        expect(source_lap).to have_attributes(
          meeting_individual_result_id: target_mir.id,
          meeting_program_id: target_mir.meeting_program_id,
          swimmer_id: target_mir.swimmer_id,
          team_id: target_mir.team_id
        )
      end
      merge_sql = committer.sql_log.grep(/UPDATE `laps`/)
      expect(merge_sql.size).to eq(1)
      expect(merge_sql.first).to include("SET `meeting_individual_result_id`=#{target_mir.id}")
      expect(merge_sql.first).to include("`meeting_program_id`=#{target_mir.meeting_program_id}")
      expect(merge_sql.first).to include("WHERE `meeting_individual_result_id`=#{source_mir.id}")
      expect(merge_sql.first).not_to match(/SET\s+WHERE/)
      expect(GogglesDb::MeetingIndividualResult.exists?(source_mir.id)).to be false
      expect(committer.stats[:laps_merged]).to eq(3)
      expect(committer.stats[:mirs_merged]).to eq(1)
    end

    it 'bulk-moves non-conflicting laps and deletes source laps whose length exists on the target' do
      conflicting_lap = FactoryBot.create(:lap, meeting_individual_result: source_mir, length_in_meters: 50)
      movable_lap = FactoryBot.create(:lap, meeting_individual_result: source_mir, length_in_meters: 100)
      target_lap = FactoryBot.create(:lap, meeting_individual_result: target_mir, length_in_meters: 50)

      committer.instance_variable_set(:@overwrite_merge_targets, {
                                        source_mir.id => {
                                          'import_key' => 'import-target',
                                          'program_key' => '1-50SL-M55-M',
                                          'meeting_program_id' => target_mir.meeting_program_id,
                                          'swimmer_id' => target_mir.swimmer_id,
                                          'team_id' => target_mir.team_id,
                                          'timing' => target_mir.to_timing.to_s
                                        }
                                      })
      committer.instance_variable_set(:@mir_id_by_import_key, { 'import-target' => target_mir.id })

      committer.send(:merge_overwrite_candidates!)

      expect(GogglesDb::Lap.exists?(conflicting_lap.id)).to be false
      expect(GogglesDb::Lap.exists?(target_lap.id)).to be true
      expect(movable_lap.reload.meeting_individual_result_id).to eq(target_mir.id)
      merge_sql = committer.sql_log.grep(/UPDATE `laps`/)
      expect(merge_sql.size).to eq(1)
      expect(merge_sql.first).to include('`length_in_meters` NOT IN (50)')
      expect(committer.stats[:laps_merged]).to eq(1)
      expect(committer.stats[:laps_deleted]).to eq(1)
      expect(committer.stats[:mirs_merged]).to eq(1)
    end

    it 'falls back to plain deletion when the target cannot be resolved' do
      FactoryBot.create(:lap, meeting_individual_result: source_mir, length_in_meters: 50)

      committer.instance_variable_set(:@overwrite_merge_targets, {
                                        source_mir.id => {
                                          'import_key' => 'missing-target',
                                          'program_key' => '1-50SL-M55-M',
                                          'meeting_program_id' => nil,
                                          'swimmer_id' => nil,
                                          'team_id' => nil,
                                          'timing' => nil
                                        }
                                      })

      committer.send(:merge_overwrite_candidates!)

      expect(GogglesDb::MeetingIndividualResult.exists?(source_mir.id)).to be false
      expect(committer.stats[:mirs_deleted]).to eq(1)
      expect(committer.stats[:laps_deleted]).to be >= 1
    end
  end

  describe '#commit_all (meetings.results_acquired)' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |p| File.write(p, '{}') } }
    let(:committer) { create_committer(src_path) }

    # Runs commit_all with the phase commits stubbed out, binding the committer to +meeting+;
    # +results_block+, when given, runs in place of the phase 5 commit (inside the transaction).
    def run_commit_all_for(meeting, &results_block)
      allow(committer).to receive(:commit_phase1_entities) { committer.instance_variable_set(:@meeting, meeting) }
      allow(committer).to receive_messages(commit_phase2_entities: nil, commit_phase3_entities: nil,
                                           commit_phase4_entities: nil)
      allow(committer).to receive(:commit_phase5_entities) { results_block&.call }
      committer.commit_all
    end

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    it 'sets results_acquired and logs the UPDATE when the committed meeting has individual results', :aggregate_failures do
      mir = FactoryBot.create(:meeting_individual_result)
      meeting = GogglesDb::Meeting.find(mir.meeting.id)
      meeting.update_columns(results_acquired: false, manifest: true) # rubocop:disable Rails/SkipsModelValidations

      run_commit_all_for(meeting)

      meeting.reload
      expect(meeting.results_acquired).to be true
      expect(meeting.manifest).to be true
      update_sql = committer.sql_log.grep(/UPDATE `meetings`/)
      expect(update_sql.size).to eq(1)
      expect(update_sql.first).to match(/`results_acquired`=(TRUE|1)/)
      expect(update_sql.first).to include("WHERE `id`=#{meeting.id};")
      expect(update_sql.first).not_to include('manifest')
      expect(committer.stats[:meetings_updated]).to eq(1)
      expect(committer.sql_log.index(update_sql.first)).to be < committer.sql_log.index('COMMIT;')
    end

    it 'sets results_acquired when the results are relays committed during phase 5' do
      mrr = FactoryBot.create(:meeting_relay_result)
      meeting = GogglesDb::Meeting.find(mrr.meeting.id)
      meeting.update_columns(results_acquired: false) # rubocop:disable Rails/SkipsModelValidations
      mrr_attrs = mrr.attributes.except('id', 'lock_version', 'created_at', 'updated_at')
      mrr.destroy!

      run_commit_all_for(meeting) { GogglesDb::MeetingRelayResult.create!(mrr_attrs) }

      expect(meeting.reload.results_acquired).to be true
      expect(committer.sql_log.grep(/UPDATE `meetings`/).size).to eq(1)
    end

    it 'leaves results_acquired false on a structure-only (result-free) commit' do
      meeting = FactoryBot.create(:meeting, manifest: true, results_acquired: false)

      run_commit_all_for(meeting)

      expect(meeting.reload.results_acquired).to be false
      expect(committer.sql_log.grep(/UPDATE `meetings`/)).to be_empty
      expect(committer.stats[:meetings_updated]).to eq(0)
    end

    it 'does not log anything when results_acquired is already set' do
      mir = FactoryBot.create(:meeting_individual_result)
      meeting = GogglesDb::Meeting.find(mir.meeting.id)
      meeting.update_columns(results_acquired: true) # rubocop:disable Rails/SkipsModelValidations

      run_commit_all_for(meeting)

      expect(committer.sql_log.grep(/UPDATE `meetings`/)).to be_empty
      expect(committer.stats[:meetings_updated]).to eq(0)
    end
  end

  describe '#commit_team_scores' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |p| File.write(p, '{}') } }
    let(:committer) { create_committer(src_path) }
    let(:team_affiliation) { FactoryBot.create(:team_affiliation) }
    let(:meeting) { FactoryBot.create(:meeting, season: team_affiliation.season) }
    let(:score_hash) { { 'team_key' => 'Ranked Team', 'rank' => 1, 'ind_score' => 100.0, 'overall_score' => 150.0 } }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    # Binds the committer to +meeting+ (as Phase 1 would) with the given Phase 2 data.
    def prepare_committer(phase2_data)
      committer.instance_variable_set(:@meeting, meeting)
      committer.instance_variable_set(:@season_id, meeting.season_id)
      committer.instance_variable_set(:@phase2_data, { 'data' => phase2_data })
    end

    it 'runs after the overwrite merge and before the results_acquired flag inside commit_all' do
      allow(committer).to receive(:commit_phase1_entities) { committer.instance_variable_set(:@meeting, meeting) }
      allow(committer).to receive_messages(commit_phase2_entities: nil, commit_phase3_entities: nil,
                                           commit_phase4_entities: nil, commit_phase5_entities: nil)
      allow(committer).to receive(:merge_overwrite_candidates!).and_call_original
      allow(committer).to receive(:commit_team_scores).and_call_original
      allow(committer).to receive(:mark_results_acquired!).and_call_original

      committer.commit_all

      expect(committer).to have_received(:merge_overwrite_candidates!).ordered
      expect(committer).to have_received(:commit_team_scores).ordered
      expect(committer).to have_received(:mark_results_acquired!).ordered
    end

    it 'commits each score for the resolved team & affiliation', :aggregate_failures do
      prepare_committer('teams' => [{ 'key' => 'Ranked Team', 'team_id' => team_affiliation.team_id }],
                        'team_scores' => [score_hash])

      committer.send(:commit_team_scores)

      row = GogglesDb::MeetingTeamScore.find_by(meeting_id: meeting.id, team_id: team_affiliation.team_id)
      expect(row).to have_attributes(rank: 1, team_affiliation_id: team_affiliation.id, season_id: meeting.season_id)
      expect(row.sum_relay_points.to_f).to eq(50.0)
      expect(committer.stats).to include(team_scores_created: 1, team_scores_skipped: 0)
      expect(committer.sql_log.grep(/INSERT INTO `meeting_team_scores`/).size).to eq(1)
    end

    it 'skips, counts and logs a score whose team cannot be resolved, without adding errors', :aggregate_failures do
      unresolved = score_hash.merge('team_key' => 'Removed Team QQZX 4711')
      prepare_committer('teams' => [], 'team_scores' => [unresolved])

      committer.send(:commit_team_scores)

      expect(GogglesDb::MeetingTeamScore.where(meeting_id: meeting.id)).to be_empty
      expect(committer.stats).to include(team_scores_created: 0, team_scores_skipped: 1)
      expect(committer.stats[:errors]).to be_empty
      expect(committer.logger.entries.last).to include(action: 'team_score_skipped')
      expect(committer.logger.entries.last[:entity_key]).to include('Removed Team QQZX 4711')
    end

    it 'is a no-op when the Phase 2 data has no team_scores' do
      prepare_committer('teams' => [{ 'key' => 'Ranked Team', 'team_id' => team_affiliation.team_id }])

      committer.send(:commit_team_scores)

      expect(committer.sql_log).to be_empty
      expect(committer.stats).to include(team_scores_created: 0, team_scores_updated: 0, team_scores_skipped: 0)
    end
  end

  describe '#sql_log_content' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |p| File.write(p, '{}') } }
    let(:committer) { create_committer(src_path) }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    it 'returns formatted SQL log as string' do
      # SQL log is an array that can be joined
      expect(committer.sql_log).to be_an(Array)
      expect(committer.sql_log_content).to be_a(String)
    end
  end

  describe 'error handling' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |p| File.write(p, '{}') } }
    let(:committer) { create_committer(src_path) }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    it 'initializes with empty errors array' do
      expect(committer.stats[:errors]).to eq([])
    end

    it 'provides access to stats for error tracking' do
      expect(committer.stats).to be_a(Hash)
      expect(committer.stats).to have_key(:errors)
    end
  end

  # NOTE: Most normalization helpers were moved to dedicated committer classes.
  # Tests for those are in their respective spec files:
  # - team_spec.rb: normalize_team_attributes
  # - team_affiliation_spec.rb: normalize_team_affiliation_attributes
  # - swimmer_spec.rb: normalize_swimmer_attributes
  # - badge_spec.rb: normalize_badge_attributes
  # - calendar_spec.rb: commit_calendar, build_calendar_attributes
  # - meeting_individual_result_spec.rb: normalize_attributes
  # - lap_spec.rb: normalize_attributes

  describe 'normalization helpers (still in Main)' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |p| File.write(p, '{}') } }
    let(:committer) { create_committer(src_path) }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    describe '#normalize_swimming_pool_attributes' do
      it 'resolves pool type code, casts booleans, and strips unknown keys' do
        pool_type = GogglesDb::PoolType.first || FactoryBot.create(:pool_type)

        pool_hash = {
          'name' => 'Downtown Pool',
          'pool_type_code' => pool_type.code,
          'multiple_pools' => '1',
          'garden' => 'false',
          'unexpected' => 'value'
        }

        normalized = committer.send(:normalize_swimming_pool_attributes, pool_hash, city_id: 42)

        expect(normalized['pool_type_id']).to eq(pool_type.id)
        expect(normalized['multiple_pools']).to be(true)
        expect(normalized['garden']).to be(false)
        expect(normalized['city_id']).to eq(42)
        expect(normalized).not_to have_key('unexpected')
      end
    end

    describe '#normalize_meeting_event_attributes' do
      it 'resolves heat type code, casts flags, and sanitizes attributes' do
        heat_type = GogglesDb::HeatType.first || FactoryBot.create(:heat_type)

        event_hash = {
          'meeting_session_id' => 7,
          'event_type_id' => 3,
          'heat_type' => heat_type.code,
          'out_of_race' => 'false',
          'split_gender_start_list' => '1',
          'unexpected' => 'value'
        }

        normalized = committer.send(
          :normalize_meeting_event_attributes,
          event_hash,
          meeting_session_id: 7,
          event_type_id: 3
        )

        expect(normalized['heat_type_id']).to eq(heat_type.id)
        expect(normalized['out_of_race']).to be(false)
        expect(normalized['split_gender_start_list']).to be(true)
        expect(normalized['meeting_session_id']).to eq(7)
        expect(normalized['event_type_id']).to eq(3)
        expect(normalized).not_to have_key('unexpected')
      end
    end

    describe '#normalize_meeting_program_attributes' do
      it 'fills required foreign keys, casts booleans, and strips extras' do
        program_hash = {
          'out_of_race' => '0',
          'autofilled' => 'true',
          'unexpected' => 'value'
        }

        normalized = committer.send(
          :normalize_meeting_program_attributes,
          program_hash,
          meeting_event_id: 10,
          category_type_id: 20,
          gender_type_id: 30
        )

        expect(normalized['meeting_event_id']).to eq(10)
        expect(normalized['category_type_id']).to eq(20)
        expect(normalized['gender_type_id']).to eq(30)
        expect(normalized['out_of_race']).to be(false)
        expect(normalized['autofilled']).to be(true)
        expect(normalized).not_to have_key('unexpected')
      end
    end
  end

  describe 'phase 6 in-memory FK hydration' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'phase6-test.json').tap { |p| File.write(p, '{}') } }
    let(:committer) { create_committer(src_path) }
    let(:meeting) { FactoryBot.create(:meeting, season: season) }
    let(:team) { FactoryBot.create(:team) }
    let(:swimmer) { FactoryBot.create(:swimmer) }
    let(:team_affiliation) { FactoryBot.create(:team_affiliation, team: team, season: season) }
    let(:category_type) { season.category_types.where(relay: false).first || FactoryBot.create(:category_type, season: season) }
    let(:badge) do
      FactoryBot.create(
        :badge,
        swimmer: swimmer,
        team: team,
        team_affiliation: team_affiliation,
        season: season,
        category_type: category_type
      )
    end

    before(:each) do
      committer.instance_variable_set(:@meeting, meeting)
      committer.instance_variable_set(:@season_id, season.id)
      committer.instance_variable_set(:@categories_cache, PdfResults::CategoriesCache.new(season))
      committer.send(:team_committer).store_id(team.editable_name, team.id)
      committer.send(:swimmer_committer).store_id('M|DOE|JOHN|1985', swimmer.id)
      committer.send(:team_affiliation_committer).store_id(
        team.editable_name,
        team_affiliation.id,
        team_id: team.id,
        season_id: season.id
      )
      committer.send(:badge_committer).store_id('M|DOE|JOHN|1985', team.editable_name, badge.id)
    end

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    it 'hydrates MIR badge_id from cache/lookup without creating duplicate badges' do
      mir = GogglesDb::DataImportMeetingIndividualResult.new(
        import_key: '1-100SL-M25-M/M|DOE|JOHN|1985',
        swimmer_key: 'M|DOE|JOHN|1985',
        team_key: team.editable_name,
        badge_id: nil,
        swimmer_id: nil,
        team_id: nil
      )

      expect do
        committer.send(:hydrate_individual_result_links!, mir)
      end.not_to change(GogglesDb::Badge, :count)

      expect(mir.swimmer_id).to eq(swimmer.id)
      expect(mir.team_id).to eq(team.id)
      expect(mir.badge_id).to eq(badge.id)
    end

    it 'hydrates MRR team_affiliation_id from cache/lookup without creating duplicate affiliations' do
      mrr = GogglesDb::DataImportMeetingRelayResult.new(
        import_key: '1-S4X50SL-M120-M/TEAM/02:00.00',
        team_key: team.editable_name,
        team_id: nil,
        team_affiliation_id: nil
      )

      expect do
        committer.send(:hydrate_relay_result_links!, mrr)
      end.not_to change(GogglesDb::TeamAffiliation, :count)

      expect(mrr.team_id).to eq(team.id)
      expect(mrr.team_affiliation_id).to eq(team_affiliation.id)
    end

    it 'hydrates MRS badge_id from cache/lookup without creating duplicate badges' do
      mrr = GogglesDb::DataImportMeetingRelayResult.new(
        import_key: '1-S4X50SL-M120-M/TEAM/02:00.00',
        team_key: team.editable_name,
        team_id: team.id,
        team_affiliation_id: team_affiliation.id
      )
      mrs = GogglesDb::DataImportMeetingRelaySwimmer.new(
        import_key: '1-S4X50SL-M120-M/TEAM/02:00.00-swimmer1',
        parent_import_key: mrr.import_key,
        swimmer_key: 'M|DOE|JOHN|1985',
        swimmer_id: nil,
        badge_id: nil,
        relay_order: 1
      )

      expect do
        committer.send(:hydrate_relay_swimmer_links!, mrs, parent_mrr: mrr)
      end.not_to change(GogglesDb::Badge, :count)

      expect(mrs.swimmer_id).to eq(swimmer.id)
      expect(mrs.badge_id).to eq(badge.id)
    end

    it 'creates missing team affiliation while hydrating MRR links' do
      new_team = FactoryBot.create(:team)
      committer.send(:team_committer).store_id(new_team.editable_name, new_team.id)

      mrr = GogglesDb::DataImportMeetingRelayResult.new(
        import_key: '2-S4X50SL-M160-M/NEWTEAM/02:10.00',
        team_key: new_team.editable_name,
        team_id: new_team.id,
        team_affiliation_id: nil
      )

      expect do
        committer.send(:hydrate_relay_result_links!, mrr)
      end.to change(GogglesDb::TeamAffiliation, :count).by(1)

      expect(mrr.team_affiliation_id).to be_present
      created_affiliation = GogglesDb::TeamAffiliation.find(mrr.team_affiliation_id)
      expect(created_affiliation.team_id).to eq(new_team.id)
      expect(created_affiliation.season_id).to eq(season.id)
    end

    it 'creates missing badge while hydrating MRS links when swimmer and team are coherent' do
      new_team = FactoryBot.create(:team)
      eligible_swimmer = FactoryBot.create(
        :swimmer,
        first_name: 'JOHN',
        last_name: 'DOE',
        year_of_birth: 1975,
        gender_type: GogglesDb::GenderType.male
      )
      swimmer_key = 'M|DOE|JOHN|1975'

      committer.send(:team_committer).store_id(new_team.editable_name, new_team.id)
      committer.send(:swimmer_committer).store_id(swimmer_key, eligible_swimmer.id)

      mrr = GogglesDb::DataImportMeetingRelayResult.new(
        import_key: '2-S4X50SL-M160-M/NEWTEAM/02:10.00',
        team_key: new_team.editable_name,
        team_id: new_team.id,
        team_affiliation_id: nil
      )
      committer.send(:hydrate_relay_result_links!, mrr)

      mrs = GogglesDb::DataImportMeetingRelaySwimmer.new(
        import_key: '2-S4X50SL-M160-M/NEWTEAM/02:10.00-swimmer1',
        parent_import_key: mrr.import_key,
        swimmer_key: swimmer_key,
        swimmer_id: eligible_swimmer.id,
        badge_id: nil,
        relay_order: 1
      )

      preexisting_badge = GogglesDb::Badge.find_by(
        season_id: season.id,
        swimmer_id: eligible_swimmer.id,
        team_id: new_team.id
      )

      committer.send(:hydrate_relay_swimmer_links!, mrs, parent_mrr: mrr)

      expect(mrs.badge_id).to be_present
      created_badge = GogglesDb::Badge.find(mrs.badge_id)
      expect(created_badge.swimmer_id).to eq(eligible_swimmer.id)
      expect(created_badge.team_id).to eq(new_team.id)
      expect(created_badge.season_id).to eq(season.id)
      expect(created_badge.id).to eq(preexisting_badge.id) if preexisting_badge
    end

    it 'still raises preflight error on coherent-link mismatch after hydration' do
      other_team = FactoryBot.create(:team)
      other_affiliation = FactoryBot.create(:team_affiliation, team: other_team, season: season)
      wrong_badge = FactoryBot.create(
        :badge,
        swimmer: swimmer,
        team: other_team,
        team_affiliation: other_affiliation,
        season: season,
        category_type: category_type
      )

      mrr = GogglesDb::DataImportMeetingRelayResult.new(
        import_key: '1-S4X50SL-M120-M/TEAM/02:00.00',
        team_key: team.editable_name,
        team_id: team.id,
        team_affiliation_id: team_affiliation.id
      )
      mrs = GogglesDb::DataImportMeetingRelaySwimmer.new(
        import_key: '1-S4X50SL-M120-M/TEAM/02:00.00-swimmer1',
        parent_import_key: mrr.import_key,
        swimmer_key: 'M|DOE|JOHN|1985',
        swimmer_id: swimmer.id,
        badge_id: wrong_badge.id,
        relay_order: 1
      )

      expect do
        committer.send(:validate_relay_swimmer_row!, mrs, parent_mrr: mrr)
      end.to raise_error(StandardError, %r{badge/team/swimmer mismatch})
    end
  end

  describe 'relay category/gender auto-computation' do
    let(:season) { GogglesDb::Season.find(242) } # Use known season with relay categories
    let(:meeting) do
      GogglesDb::Meeting.joins(:season).where(seasons: { id: season.id }).first ||
        FactoryBot.create(:meeting, season: season, header_date: Date.new(2024, 12, 6))
    end
    let(:committer) do
      Dir.mktmpdir do |tmp|
        src = File.join(tmp, 'test.json')
        File.write(src, '{}')

        # Create phase files with swimmer data
        write_phase_json(src, 1, { 'season_id' => season.id, 'meeting' => { 'id' => meeting.id }, 'sessions' => [] })
        write_phase_json(src, 2, { 'teams' => [] })
        write_phase_json(src, 3, {
                           'swimmers' => [
                             { 'key' => 'M|ROSSI|Mario|1970', 'gender_type_code' => 'M', 'swimmer_id' => 1 },
                             { 'key' => 'M|BIANCHI|Luigi|1975', 'gender_type_code' => 'M', 'swimmer_id' => 2 },
                             { 'key' => 'F|VERDI|Anna|1980', 'gender_type_code' => 'F', 'swimmer_id' => 3 },
                             { 'key' => 'F|NERI|Sara|1985', 'gender_type_code' => 'F', 'swimmer_id' => 4 }
                           ]
                         })
        write_phase_json(src, 4, { 'sessions' => [] })
        write_phase_json(src, 5, { 'programs' => [] })

        c = create_committer(src)
        c.send(:load_phase_files!)

        # Set up internal state
        c.instance_variable_set(:@meeting, meeting)
        c.instance_variable_set(:@season_id, season.id)
        c.instance_variable_set(:@categories_cache, PdfResults::CategoriesCache.new(season))
        return c
      end
    end

    describe '#extract_yob_from_swimmer_key' do
      it 'extracts YOB from 4-token format (GENDER|LAST|FIRST|YEAR)' do
        result = committer.send(:extract_yob_from_swimmer_key, 'M|ROSSI|Mario|1970')
        expect(result).to eq(1970)
      end

      it 'extracts YOB from 3-token format (LAST|FIRST|YEAR)' do
        result = committer.send(:extract_yob_from_swimmer_key, 'ROSSI|Mario|1970')
        expect(result).to eq(1970)
      end

      it 'extracts YOB as last token regardless of format' do
        # YOB is always the last token in swimmer keys
        expect(committer.send(:extract_yob_from_swimmer_key, 'F|ABBRUSCATO Maria|F.|1957')).to eq(1957)
      end

      it 'returns nil for invalid YOB' do
        expect(committer.send(:extract_yob_from_swimmer_key, 'ROSSI|Mario|invalid')).to be_nil
        expect(committer.send(:extract_yob_from_swimmer_key, nil)).to be_nil
        expect(committer.send(:extract_yob_from_swimmer_key, '')).to be_nil
      end

      it 'returns nil for out-of-range YOB' do
        expect(committer.send(:extract_yob_from_swimmer_key, 'ROSSI|Mario|1800')).to be_nil
        expect(committer.send(:extract_yob_from_swimmer_key, 'ROSSI|Mario|2200')).to be_nil
      end

      it 'returns nil for keys with less than 3 tokens' do
        expect(committer.send(:extract_yob_from_swimmer_key, 'ROSSI|Mario')).to be_nil
      end
    end

    describe '#extract_gender_from_swimmer_key' do
      it 'extracts gender from 4-token format (GENDER|LAST|FIRST|YEAR)' do
        expect(committer.send(:extract_gender_from_swimmer_key, 'M|ROSSI|Mario|1970')).to eq('M')
        expect(committer.send(:extract_gender_from_swimmer_key, 'F|VERDI|Anna|1980')).to eq('F')
      end

      it 'returns nil for 3-token format (no gender prefix)' do
        expect(committer.send(:extract_gender_from_swimmer_key, 'ROSSI|Mario|1970')).to be_nil
      end

      it 'returns nil for invalid gender code' do
        expect(committer.send(:extract_gender_from_swimmer_key, 'X|ROSSI|Mario|1970')).to be_nil
      end

      it 'returns nil for blank input' do
        expect(committer.send(:extract_gender_from_swimmer_key, nil)).to be_nil
        expect(committer.send(:extract_gender_from_swimmer_key, '')).to be_nil
      end
    end

    describe '#normalize_to_partial_key' do
      it 'normalizes 4-token format to partial key (strips gender)' do
        result = committer.send(:normalize_to_partial_key, 'M|ROSSI|Mario|1970')
        expect(result).to eq('|ROSSI|Mario|1970')
      end

      it 'normalizes 3-token format to partial key' do
        result = committer.send(:normalize_to_partial_key, 'ROSSI|Mario|1970')
        expect(result).to eq('|ROSSI|Mario|1970')
      end

      it 'returns nil for blank input' do
        expect(committer.send(:normalize_to_partial_key, nil)).to be_nil
        expect(committer.send(:normalize_to_partial_key, '')).to be_nil
      end
    end

    describe '#normalize_gender_code' do
      it 'normalizes male codes' do
        expect(committer.send(:normalize_gender_code, 'M')).to eq('M')
        expect(committer.send(:normalize_gender_code, 'Male')).to eq('M')
        expect(committer.send(:normalize_gender_code, 'MASCHIO')).to eq('M')
      end

      it 'normalizes female codes' do
        expect(committer.send(:normalize_gender_code, 'F')).to eq('F')
        expect(committer.send(:normalize_gender_code, 'Female')).to eq('F')
        expect(committer.send(:normalize_gender_code, 'FEMMINA')).to eq('F')
      end

      it 'returns nil for unknown codes' do
        expect(committer.send(:normalize_gender_code, 'X')).to be_nil
        expect(committer.send(:normalize_gender_code, nil)).to be_nil
        expect(committer.send(:normalize_gender_code, '')).to be_nil
      end
    end

    describe '#lookup_swimmer_gender_from_phase3' do
      it 'finds gender by exact key match' do
        result = committer.send(:lookup_swimmer_gender_from_phase3, 'M|ROSSI|Mario|1970')
        expect(result).to eq('M')
      end

      it 'finds gender by partial key match' do
        # The phase3 has 'M|ROSSI|Mario|1970', should match partial key from 3-token format
        result = committer.send(:lookup_swimmer_gender_from_phase3, 'ROSSI|Mario|1970')
        expect(result).to eq('M')
      end

      it 'returns nil for unknown swimmer' do
        result = committer.send(:lookup_swimmer_gender_from_phase3, 'UNKNOWN|Person|1990')
        expect(result).to be_nil
      end
    end

    describe '#compute_relay_category_from_swimmers' do
      context 'when MRS data is available' do
        before(:each) do
          # Create test MRR with 4 swimmers
          @mrr = GogglesDb::DataImportMeetingRelayResult.create!(
            import_key: 'test-mrr-1',
            meeting_program_key: '1-4X50SL-N/A-X',
            phase_file_path: '/tmp/test.json',
            rank: 1,
            minutes: 1, seconds: 45, hundredths: 0
          )

          # Create 4 relay swimmers with YOBs (ages ~54, 49, 44, 39 = 186 total at 2024)
          [
            { order: 1, key: 'M|ROSSI|Mario|1970' },
            { order: 2, key: 'M|BIANCHI|Luigi|1975' },
            { order: 3, key: 'F|VERDI|Anna|1980' },
            { order: 4, key: 'F|NERI|Sara|1985' }
          ].each do |swimmer_data|
            GogglesDb::DataImportMeetingRelaySwimmer.create!(
              import_key: "mrs#{swimmer_data[:order]}-#{@mrr.import_key}-#{swimmer_data[:key]}",
              parent_import_key: @mrr.import_key,
              phase_file_path: '/tmp/test.json',
              relay_order: swimmer_data[:order],
              swimmer_key: swimmer_data[:key],
              minutes: 0, seconds: 25, hundredths: 0
            )
          end
        end

        after(:each) do
          GogglesDb::DataImportMeetingRelaySwimmer.where(parent_import_key: @mrr.import_key).destroy_all
          @mrr.destroy
        end

        it 'computes relay category from swimmer ages' do
          # Ages at 2024: 54 + 49 + 44 + 39 = 186
          result = committer.send(:compute_relay_category_from_swimmers, '1-4X50SL-N/A-X')
          expect(result).to be_a(GogglesDb::CategoryType)
          expect(result.relay?).to be true
          # Should match a relay category with age range containing 186
          expect(result.age_begin..result.age_end).to cover(186)
        end
      end

      context 'when no MRS data is available' do
        it 'returns nil' do
          result = committer.send(:compute_relay_category_from_swimmers, '99-4X50SL-N/A-X')
          expect(result).to be_nil
        end
      end

      context 'when meeting is not set' do
        it 'returns nil' do
          committer.instance_variable_set(:@meeting, nil)
          result = committer.send(:compute_relay_category_from_swimmers, '1-4X50SL-N/A-X')
          expect(result).to be_nil
        end
      end
    end

    describe '#compute_relay_gender_from_swimmers' do
      context 'with all-male relay' do
        before(:each) do
          @mrr = GogglesDb::DataImportMeetingRelayResult.create!(
            import_key: 'test-mrr-male',
            meeting_program_key: '1-4X50SL-M100-M',
            phase_file_path: '/tmp/test.json',
            rank: 1,
            minutes: 1, seconds: 45, hundredths: 0
          )

          4.times do |i|
            GogglesDb::DataImportMeetingRelaySwimmer.create!(
              import_key: "mrs#{i + 1}-#{@mrr.import_key}",
              parent_import_key: @mrr.import_key,
              phase_file_path: '/tmp/test.json',
              relay_order: i + 1,
              swimmer_key: "M|SWIMMER#{i}|Name|#{1970 + (i * 5)}",
              minutes: 0, seconds: 25, hundredths: 0
            )
          end
        end

        after(:each) do
          GogglesDb::DataImportMeetingRelaySwimmer.where(parent_import_key: @mrr.import_key).destroy_all
          @mrr.destroy
        end

        it 'returns M for all-male relay' do
          result = committer.send(:compute_relay_gender_from_swimmers, '1-4X50SL-M100-M')
          expect(result).to eq('M')
        end
      end

      context 'with all-female relay' do
        before(:each) do
          @mrr = GogglesDb::DataImportMeetingRelayResult.create!(
            import_key: 'test-mrr-female',
            meeting_program_key: '1-4X50SL-M100-F',
            phase_file_path: '/tmp/test.json',
            rank: 1,
            minutes: 1, seconds: 45, hundredths: 0
          )

          4.times do |i|
            GogglesDb::DataImportMeetingRelaySwimmer.create!(
              import_key: "mrs#{i + 1}-#{@mrr.import_key}",
              parent_import_key: @mrr.import_key,
              phase_file_path: '/tmp/test.json',
              relay_order: i + 1,
              swimmer_key: "F|SWIMMER#{i}|Name|#{1970 + (i * 5)}",
              minutes: 0, seconds: 25, hundredths: 0
            )
          end
        end

        after(:each) do
          GogglesDb::DataImportMeetingRelaySwimmer.where(parent_import_key: @mrr.import_key).destroy_all
          @mrr.destroy
        end

        it 'returns F for all-female relay' do
          result = committer.send(:compute_relay_gender_from_swimmers, '1-4X50SL-M100-F')
          expect(result).to eq('F')
        end
      end

      context 'with mixed relay' do
        before(:each) do
          @mrr = GogglesDb::DataImportMeetingRelayResult.create!(
            import_key: 'test-mrr-mixed',
            meeting_program_key: '1-4X50SL-N/A-X',
            phase_file_path: '/tmp/test.json',
            rank: 1,
            minutes: 1, seconds: 45, hundredths: 0
          )

          # 2 male + 2 female swimmers
          [
            { order: 1, key: 'M|ROSSI|Mario|1970' },
            { order: 2, key: 'M|BIANCHI|Luigi|1975' },
            { order: 3, key: 'F|VERDI|Anna|1980' },
            { order: 4, key: 'F|NERI|Sara|1985' }
          ].each do |swimmer_data|
            GogglesDb::DataImportMeetingRelaySwimmer.create!(
              import_key: "mrs#{swimmer_data[:order]}-#{@mrr.import_key}",
              parent_import_key: @mrr.import_key,
              phase_file_path: '/tmp/test.json',
              relay_order: swimmer_data[:order],
              swimmer_key: swimmer_data[:key],
              minutes: 0, seconds: 25, hundredths: 0
            )
          end
        end

        after(:each) do
          GogglesDb::DataImportMeetingRelaySwimmer.where(parent_import_key: @mrr.import_key).destroy_all
          @mrr.destroy
        end

        it 'returns X for mixed relay' do
          result = committer.send(:compute_relay_gender_from_swimmers, '1-4X50SL-N/A-X')
          expect(result).to eq('X')
        end
      end

      context 'when no MRS data is available' do
        it 'returns nil' do
          result = committer.send(:compute_relay_gender_from_swimmers, '99-4X50SL-N/A-X')
          expect(result).to be_nil
        end
      end
    end

    describe '#resolve_category_type' do
      it 'resolves relay age-range codes via direct cache lookup' do
        relay_cat = season.category_types.where(relay: true).first
        skip('No relay categories in season 242') unless relay_cat

        result = committer.send(:resolve_category_type, relay_cat.code, is_relay: true)
        expect(result).to eq(relay_cat)
      end

      it 'resolves relay age-range codes via DB lookup when not in cache' do
        relay_cat = season.category_types.where(relay: true).first
        skip('No relay categories in season 242') unless relay_cat

        committer.instance_variable_set(:@categories_cache, nil)
        result = committer.send(:resolve_category_type, relay_cat.code, is_relay: true)
        expect(result).to eq(relay_cat)
      end

      it 'resolves simplified relay codes (e.g., "M100") via age extraction fallback' do
        # Find a non-undivided relay category and derive a simplified code from its age_begin
        relay_cat = season.category_types.where(relay: true, undivided: false).first
        skip('No non-undivided relay categories in season 242') unless relay_cat

        simplified_code = "M#{relay_cat.age_begin}"
        result = committer.send(:resolve_category_type, simplified_code, is_relay: true)
        expect(result).to be_a(GogglesDb::CategoryType)
        expect(result.relay?).to be true
      end

      it 'resolves individual category codes via direct cache lookup' do
        indiv_cat = season.category_types.where(relay: false).first
        skip('No individual categories in season 242') unless indiv_cat

        result = committer.send(:resolve_category_type, indiv_cat.code, is_relay: false)
        expect(result).to eq(indiv_cat)
      end

      it 'returns nil for unknown relay category codes' do
        result = committer.send(:resolve_category_type, '999-999', is_relay: true)
        expect(result).to be_nil
      end

      it 'returns nil for blank category codes' do
        expect(committer.send(:resolve_category_type, nil, is_relay: true)).to be_nil
        expect(committer.send(:resolve_category_type, '', is_relay: true)).to be_nil
      end
    end
  end

  # == Team changes (DataFix::BadgeTeamChange, meeting 20144) ==

  describe '#validate_reassignment_target! with a team change' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |path| File.write(path, '{}') } }
    let(:committer) { create_committer(src_path) }
    let(:source_mir) { FactoryBot.create(:meeting_individual_result, minutes: 0, seconds: 30, hundredths: 0) }
    let(:target_program) { FactoryBot.create(:meeting_program, meeting_event: source_mir.meeting_program.meeting_event, gender_type: source_mir.gender_type) }
    let(:new_team) { FactoryBot.create(:team) }
    let(:team_key) { 'Ita 12001 ssd' }
    let(:data_import_mir) do
      GogglesDb::DataImportMeetingIndividualResult.new(import_key: 'target-key', swimmer_id: source_mir.swimmer_id, team_id: new_team.id,
                                                       team_key:, minutes: 0, seconds: 30, hundredths: 0)
    end
    let(:reassignment) do
      { 'source_mir_id' => source_mir.id, 'import_key' => 'target-key', 'timing' => data_import_mir.to_timing.to_s, 'timing_exact' => true,
        'team_change' => true, 'from_team_id' => source_mir.team_id, 'team_key' => team_key, 'team_id' => nil }
    end

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    def validate(target = reassignment)
      committer.send(:validate_reassignment_target!, target, data_import_mir, target_program.id)
    end

    it 'accepts the team change planned by the reconciler (same old team and team key)' do
      expect { validate }.not_to raise_error
    end

    it 'refuses a team change the snapshot does not carry, or planned from another team or for another team key', :aggregate_failures do
      expect { validate(reassignment.merge('team_change' => false)) }.to raise_error(StandardError, /team mismatch/)
      expect { validate(reassignment.merge('from_team_id' => source_mir.team_id + 1)) }.to raise_error(StandardError, /team mismatch/)
      expect { validate(reassignment.merge('team_key' => 'Another team')) }.to raise_error(StandardError, /team mismatch/)
    end

    it 'still refuses another swimmer' do
      data_import_mir.swimmer_id = FactoryBot.create(:swimmer).id
      expect { validate }.to raise_error(StandardError, /swimmer mismatch/)
    end

    it 'finds a correct-program result of the swimmer on any team (conflict)' do
      FactoryBot.create(:meeting_individual_result, meeting_program: target_program, swimmer: source_mir.swimmer,
                                                    badge: FactoryBot.create(:badge, swimmer: source_mir.swimmer))
      expect { validate }.to raise_error(StandardError, /correct-program MIR already exists/)
    end
  end

  describe 'a bound result changing team (#commit_individual_results_for_program)' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |path| File.write(path, '{}') } }
    let(:committer) { create_committer(src_path) }
    let(:existing_mir) do
      FactoryBot.create(:meeting_individual_result, minutes: 0, seconds: 31, hundredths: 0, disqualification_code_type: nil)
    end
    let(:badge) { existing_mir.badge }
    let(:new_team) { FactoryBot.create(:team) }
    let(:new_affiliation) { FactoryBot.create(:team_affiliation, team: new_team, season: badge.season) }
    let(:program) { existing_mir.meeting_program }
    let(:program_key) do
      [program.meeting_event.meeting_session.session_order, program.event_type.code, program.category_type.code, program.gender_type.code].join('-')
    end
    let(:swimmer_key) { "M|#{existing_mir.swimmer.last_name}|#{existing_mir.swimmer.first_name}|#{existing_mir.swimmer.year_of_birth}" }
    let(:import_key) { "#{program_key}/#{swimmer_key}" }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    it 'updates it in place and realigns all its laps to the new team', :aggregate_failures do
      old_team_id = existing_mir.team_id
      laps = [50, 100].map do |length|
        FactoryBot.create(:lap, meeting_individual_result: existing_mir, length_in_meters: length, team_id: old_team_id)
      end
      badge.update!(team: new_team, team_affiliation: new_affiliation) # (the badge moved by Phase 3)
      FactoryBot.create(:data_import_meeting_individual_result, import_key:, meeting_program_key: program_key, phase_file_path: src_path,
                                                                meeting_program_id: program.id, swimmer_id: existing_mir.swimmer_id,
                                                                team_id: new_team.id, badge_id: badge.id, swimmer_key:, team_key: 'NEW',
                                                                meeting_individual_result_id: existing_mir.id, rank: 1, minutes: 0,
                                                                seconds: 30, hundredths: 0)
      FactoryBot.create(:data_import_lap, parent_import_key: import_key, import_key: "#{import_key}/50", meeting_individual_result_key: import_key,
                                          phase_file_path: src_path, meeting_individual_result_id: nil, length_in_meters: 50, minutes: 0,
                                          seconds: 15, hundredths: 0, minutes_from_start: 0, seconds_from_start: 15, hundredths_from_start: 0)
      committer.instance_variable_set(:@season_id, badge.season_id)

      expect { committer.send(:commit_individual_results_for_program, program_key, program.id) }
        .not_to change(GogglesDb::MeetingIndividualResult.unscoped, :count)

      expect(existing_mir.reload).to have_attributes(team_id: new_team.id, team_affiliation_id: new_affiliation.id, badge_id: badge.id)
      expect(laps.map { |lap| lap.reload.team_id }).to eq([new_team.id, new_team.id])
      expect(committer.stats).to include(mirs_updated: 1, mirs_team_changed: 1, laps_team_realigned: 1, mirs_reassigned: 0)
      realign_sql = committer.sql_log.grep(/UPDATE `laps`/).last
      expect(realign_sql).to include("`team_id`=#{new_team.id}", "meeting_individual_result_id = #{existing_mir.id}")
    end

    it 'does not touch the laps of a bound result keeping its team' do
      FactoryBot.create(:lap, meeting_individual_result: existing_mir, length_in_meters: 100)
      FactoryBot.create(:data_import_meeting_individual_result, import_key:, meeting_program_key: program_key, phase_file_path: src_path,
                                                                meeting_program_id: program.id, swimmer_id: existing_mir.swimmer_id,
                                                                team_id: existing_mir.team_id, badge_id: badge.id, swimmer_key:,
                                                                team_key: 'SAME', meeting_individual_result_id: existing_mir.id,
                                                                rank: 1, minutes: 0, seconds: 30, hundredths: 0)
      committer.instance_variable_set(:@season_id, badge.season_id)

      committer.send(:commit_individual_results_for_program, program_key, program.id)

      expect(committer.stats).to include(mirs_team_changed: 0, laps_team_realigned: 0)
      expect(committer.sql_log.grep(/UPDATE `laps`/)).to be_empty
    end
  end

  describe '#sweep_moved_badge_results!' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'test.json').tap { |path| File.write(path, '{}') } }
    let(:committer) { create_committer(src_path) }
    let(:absent_mir) { FactoryBot.create(:meeting_individual_result, minutes: 0, seconds: 0, hundredths: 0) }
    let(:badge) { absent_mir.badge }
    let(:old_team_id) { absent_mir.team_id }
    let(:new_team) { FactoryBot.create(:team) }
    let(:new_affiliation) { FactoryBot.create(:team_affiliation, team: new_team, season: badge.season) }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    it "moves this meeting's results still on the old team of a moved badge, with their laps", :aggregate_failures do
      lap = FactoryBot.create(:lap, meeting_individual_result: absent_mir, length_in_meters: 50, team_id: old_team_id)
      other_meeting_mir = FactoryBot.create(:meeting_individual_result, badge:, swimmer: badge.swimmer, team_id: old_team_id,
                                                                        team_affiliation: absent_mir.team_affiliation)
      from_team_id = old_team_id
      badge.update!(team: new_team, team_affiliation: new_affiliation)
      committer.instance_variable_set(:@meeting, absent_mir.meeting)
      committer.instance_variable_set(:@moved_badges, [{ 'badge_id' => badge.id, 'from_team_id' => from_team_id }])

      committer.send(:sweep_moved_badge_results!)

      expect(absent_mir.reload).to have_attributes(team_id: new_team.id, team_affiliation_id: new_affiliation.id, badge_id: badge.id)
      expect(lap.reload.team_id).to eq(new_team.id)
      expect(other_meeting_mir.reload.team_id).to eq(from_team_id)
      expect(committer.stats).to include(mirs_team_swept: 1, laps_team_realigned: 1)
      mir_sql, lap_sql = committer.sql_log
      expect(mir_sql).to start_with('UPDATE `meeting_individual_results`')
      expect(mir_sql).to include("`team_id`=#{new_team.id}", "`team_affiliation_id`=#{new_affiliation.id}",
                                 "`id` IN (#{absent_mir.id})", "`badge_id`=#{badge.id}", "`team_id`=#{from_team_id}")
      expect(lap_sql).to start_with('UPDATE `laps`')
      expect(lap_sql).to include("`team_id`=#{new_team.id}", "`meeting_individual_result_id` IN (#{absent_mir.id})")
    end

    it 'does nothing without moved badges' do
      committer.instance_variable_set(:@meeting, absent_mir.meeting)
      committer.send(:sweep_moved_badge_results!)
      expect(committer.sql_log).to be_empty
    end
  end

  # The meeting 20144 incident, end to end: a first import fuzzy-matched the team key to the wrong team (old_team) and
  # created there the season badge and the results of the swimmer; the authoritative re-import sets the key to a NEW
  # team (Phase 2 team_id nil, created by the commit). Phase 6 must move the old badge (same id) to the new team with
  # the results of this meeting and their laps, instead of creating a second badge and a second set of results.
  describe 'commit_all with a badge team change (meeting 20144 replay)' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'incident-lt4.json').tap { |path| File.write(path, '{}') } }
    let(:committer) { create_committer(src_path) }
    let!(:cat_m25) { FactoryBot.create(:category_type, season: fin_season, code: 'M25', age_begin: 25, age_end: 29) }
    let!(:cat_m30) { FactoryBot.create(:category_type, season: fin_season, code: 'M30', age_begin: 30, age_end: 34) }
    let(:meeting) { FactoryBot.create(:meeting, season: fin_season) }
    let(:meeting_session) { FactoryBot.create(:meeting_session, meeting:, session_order: 1) }
    let(:event100) { FactoryBot.create(:meeting_event, meeting_session:, event_type: GogglesDb::EventType.find_by(code: '100SL')) }
    let(:event50) { FactoryBot.create(:meeting_event, meeting_session:, event_type: GogglesDb::EventType.find_by(code: '50SL')) }
    # P1: imported; P2: not in the new source (e.g. a zero-time row of the first import)
    let(:program1) { FactoryBot.create(:meeting_program, meeting_event: event100, category_type: cat_m25, gender_type: GogglesDb::GenderType.male) }
    let(:program2) { FactoryBot.create(:meeting_program, meeting_event: event50, category_type: cat_m25, gender_type: GogglesDb::GenderType.male) }
    let(:old_team) { FactoryBot.create(:team) }
    let(:old_affiliation) { FactoryBot.create(:team_affiliation, team: old_team, season: fin_season) }
    let(:swimmer) { FactoryBot.create(:swimmer, gender_type: GogglesDb::GenderType.male) }
    let(:team_key) { "Ita 12001 ssd #{SecureRandom.hex(4)}" }
    let!(:old_badge) do
      FactoryBot.create(:badge, swimmer:, season: fin_season, team: old_team, team_affiliation: old_affiliation, category_type: cat_m25)
    end
    let(:badge_entry) do
      { 'swimmer_key' => swimmer_key, 'team_key' => team_key, 'season_id' => fin_season.id, 'swimmer_id' => swimmer.id,
        'team_id' => nil, 'category_type_id' => cat_m25.id, 'category_type_code' => 'M25', 'number' => '?', 'badge_id' => nil }
    end

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    def fin_season = new_fin_season
    def swimmer_key = "M|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}"
    def new_team_name = team_key.upcase

    # An existing result of the first import (old team, old badge) with laps on the old team.
    def old_result(program, seconds:, laps: [])
      mir = FactoryBot.create(:meeting_individual_result, meeting_program: program, badge: old_badge, swimmer:, team: old_team,
                                                          team_affiliation: old_affiliation, rank: 2, minutes: 0, seconds:, hundredths: 0,
                                                          disqualification_code_type: nil)
      laps.each do |length|
        FactoryBot.create(:lap, meeting_individual_result: mir, meeting_program: program, swimmer:, team: old_team, length_in_meters: length)
      end
      mir
    end

    # A staged row of the new source (team key of the new team: no team id, no badge id), +bound_to+ = the existing
    # result bound by the Phase 5 second pass.
    def stage_result(program_key, seconds:, bound_to: nil, meeting_program_id: nil, laps: [])
      import_key = "#{program_key}/#{swimmer_key}"
      FactoryBot.create(:data_import_meeting_individual_result, import_key:, meeting_program_key: program_key, phase_file_path: src_path,
                                                                meeting_program_id:, swimmer_id: swimmer.id, team_id: nil, badge_id: nil,
                                                                swimmer_key:, team_key:, meeting_individual_result_id: bound_to&.id,
                                                                rank: 1, minutes: 0, seconds:, hundredths: 0).tap do
        laps.each do |length, lap_seconds|
          FactoryBot.create(:data_import_lap, parent_import_key: import_key, import_key: "#{import_key}/#{length}",
                                              meeting_individual_result_key: import_key, phase_file_path: src_path,
                                              meeting_individual_result_id: nil, length_in_meters: length, minutes: 0, seconds: lap_seconds,
                                              hundredths: 0, minutes_from_start: 0, seconds_from_start: lap_seconds, hundredths_from_start: 0)
        end
      end
    end

    # Phase files of the re-import: existing meeting, session and events; new team key; one badge entry.
    def write_phase_files!(programs:, badges: [badge_entry], overwrite: nil)
      write_phase_json(src_path, 1, phase1_payload)
      write_phase_json(src_path, 2, phase2_payload)
      write_phase_json(src_path, 3, { 'season_id' => fin_season.id, 'swimmers' => [{ 'key' => swimmer_key, 'swimmer_id' => swimmer.id }],
                                      'badges' => badges })
      write_phase_json(src_path, 4, { 'sessions' => [{ 'session_order' => 1, 'events' => [event100, event50].map { |event| event_entry(event) } }] })
      meta = { 'populate' => { 'binding_version' => Import::Phase5Populator::BINDING_VERSION } }
      meta['individual_result_overwrite'] = overwrite if overwrite
      File.write(phase_path_for(src_path, 5), JSON.pretty_generate('name' => 'phase5', 'programs' => programs, '_meta' => meta))
    end

    def phase1_payload
      { 'id' => meeting.id, 'season_id' => fin_season.id, 'name' => meeting.description,
        'meeting_session' => [{ 'id' => meeting_session.id, 'session_order' => 1, 'description' => meeting_session.description,
                                'day_part_type_id' => meeting_session.day_part_type_id }] }
    end

    def phase2_payload
      { 'teams' => [{ 'key' => team_key, 'name' => new_team_name, 'editable_name' => new_team_name, 'team_id' => nil }],
        'team_affiliations' => [{ 'team_key' => team_key, 'season_id' => fin_season.id, 'team_id' => nil, 'team_affiliation_id' => nil,
                                  'name' => new_team_name }] }
    end

    def event_entry(event)
      { 'key' => event.event_type.code, 'session_order' => 1, 'meeting_event_id' => event.id, 'event_type_id' => event.event_type_id,
        'event_order' => event.event_order, 'heat_type_id' => event.heat_type_id }
    end

    def program_entry(category_code, event_code: '100SL')
      { 'session_order' => 1, 'event_key' => event_code, 'event_code' => event_code, 'category_code' => category_code, 'gender_code' => 'M',
        'relay' => false }
    end

    def new_team_id = committer.send(:team_committer).resolve_id(team_key)
    def new_affiliation_id = GogglesDb::TeamAffiliation.find_by(team_id: new_team_id, season_id: fin_season.id)&.id
    def lap_team_ids(mir) = GogglesDb::Lap.unscoped.where(meeting_individual_result_id: mir.id).order(:length_in_meters).pluck(:team_id)
    def season_badges = GogglesDb::Badge.unscoped.where(swimmer_id: swimmer.id, season_id: fin_season.id)

    it 'moves the old badge and its results to the new team: no new badge, results updated in place', :aggregate_failures do
      old_mir = old_result(program1, seconds: 31, laps: [50, 100])
      absent_mir = old_result(program2, seconds: 0, laps: [50])
      stage_result('1-100SL-M25-M', seconds: 29, bound_to: old_mir, meeting_program_id: program1.id, laps: [[50, 14]])
      write_phase_files!(programs: [program_entry('M25')])

      expect { committer.commit_all }.not_to change(season_badges, :count)

      expect(committer.stats[:errors]).to be_empty
      expect(new_team_id).to be_present
      expect(old_badge.reload).to have_attributes(team_id: new_team_id, team_affiliation_id: new_affiliation_id)
      expect(GogglesDb::MeetingIndividualResult.unscoped.where(swimmer_id: swimmer.id).count).to eq(2)
      expect(old_mir.reload).to have_attributes(team_id: new_team_id, team_affiliation_id: new_affiliation_id, badge_id: old_badge.id,
                                                meeting_program_id: program1.id, seconds: 29, rank: 1)
      expect(lap_team_ids(old_mir)).to eq([new_team_id, new_team_id])
      expect(absent_mir.reload).to have_attributes(team_id: new_team_id, team_affiliation_id: new_affiliation_id, badge_id: old_badge.id)
      expect(lap_team_ids(absent_mir)).to eq([new_team_id])
      expect(committer.stats).to include(teams_created: 1, affiliations_created: 1, badges_created: 0, badges_team_moved: 1,
                                         badge_team_change_creates: 0, mirs_created: 0, mirs_team_changed: 1, mirs_team_swept: 1,
                                         laps_team_realigned: 2)

      sql = committer.sql_log
      guard_index = sql.index { |line| line.start_with?('SET @badge_move_guard') }
      update_index = sql.index { |line| line.start_with?('UPDATE `badges`') && line.include?("WHERE `id`=#{old_badge.id};") }
      expect(guard_index).to be_present
      expect(update_index).to eq(guard_index + 1)
      expect(sql[guard_index - 1]).to start_with('-- Badge team change (move)')
      expect(sql.index { |line| line.start_with?('INSERT INTO `teams`') }).to be < guard_index
      expect(sql.last).to eq('COMMIT;')
    end

    it 'corrects a result in the wrong category in place with the team change (U20 -> M20 style reassignment)', :aggregate_failures do
      wrong_category_mir = old_result(program1, seconds: 31, laps: [50])
      absent_mir = old_result(program2, seconds: 0)
      staged = stage_result('1-100SL-M30-M', seconds: 31, laps: [[50, 15]])
      candidates = DataFix::IndividualResultOverwriteReconciler.new(meeting_id: meeting.id, import_rows: [staged]).discover
      snapshot = DataFix::IndividualResultOverwriteReconciler.snapshot(candidates)
      correction = snapshot['candidates'].find { |candidate| candidate['id'] == wrong_category_mir.id }
      expect(correction).to include('action' => 'correct', 'team_change' => true, 'merge_target_team_key' => team_key)
      write_phase_files!(programs: [program_entry('M30')],
                         overwrite: { 'correction_enabled' => true, 'purge_enabled' => false, 'snapshot' => snapshot })

      expect { committer.commit_all }.not_to change(GogglesDb::MeetingIndividualResult.unscoped, :count)

      expect(committer.stats[:errors]).to be_empty
      corrected_program = GogglesDb::MeetingProgram.find_by(meeting_event_id: event100.id, category_type_id: cat_m30.id, gender_type_id: GogglesDb::GenderType.male.id)
      expect(wrong_category_mir.reload).to have_attributes(meeting_program_id: corrected_program.id, team_id: new_team_id,
                                                           team_affiliation_id: new_affiliation_id, badge_id: old_badge.id)
      expect(GogglesDb::Lap.unscoped.where(meeting_individual_result_id: wrong_category_mir.id).pluck(:team_id, :meeting_program_id))
        .to eq([[new_team_id, corrected_program.id]])
      expect(old_badge.reload.team_id).to eq(new_team_id)
      expect(absent_mir.reload.team_id).to eq(new_team_id)
      expect(committer.stats).to include(badges_team_moved: 1, mirs_reassigned: 1, mirs_team_changed: 1, mirs_team_swept: 1, badges_created: 0)
    end

    it 'creates a new badge when the old one is used by another meeting, still updating the results of this meeting in place', :aggregate_failures do
      old_mir = old_result(program1, seconds: 31, laps: [50])
      absent_mir = old_result(program2, seconds: 0)
      health_add_mir(FactoryBot.create(:meeting, season: fin_season), badge: old_badge, swimmer:, team: old_team, team_affiliation: old_affiliation)
      stage_result('1-100SL-M25-M', seconds: 29, bound_to: old_mir, meeting_program_id: program1.id, laps: [[50, 14]])
      write_phase_files!(programs: [program_entry('M25')])

      expect { committer.commit_all }.to change(season_badges, :count).by(1)

      expect(committer.stats[:errors]).to be_empty
      new_badge = season_badges.find_by(team_id: new_team_id)
      expect(old_badge.reload).to have_attributes(team_id: old_team.id, team_affiliation_id: old_affiliation.id)
      expect(old_mir.reload).to have_attributes(team_id: new_team_id, team_affiliation_id: new_affiliation_id, badge_id: new_badge.id)
      expect(lap_team_ids(old_mir)).to eq([new_team_id])
      expect(absent_mir.reload).to have_attributes(team_id: old_team.id, badge_id: old_badge.id)
      expect(committer.stats).to include(badges_created: 1, badges_team_moved: 0, badge_team_change_creates: 1, mirs_team_changed: 1,
                                         mirs_team_swept: 0)
      expect(committer.sql_log.grep(/SET @badge_move_guard/)).to be_empty
      expect(committer.sql_log.grep(/\A-- Badge team change \(create\)/).size).to eq(1)
    end

    it 'refuses a stored move made stale by a relay swimmer row of the old badge: nothing is written', :aggregate_failures do
      old_mir = old_result(program1, seconds: 31, laps: [50])
      stage_result('1-100SL-M25-M', seconds: 29, bound_to: old_mir, meeting_program_id: program1.id)
      detection = DataFix::BadgeTeamChange.detect_all(badges: [badge_entry], team_id_by_key: { team_key => nil }, season_id: fin_season.id,
                                                      meeting_id: meeting.id, source_path: src_path).values.first
      entry = badge_entry.dup
      DataFix::BadgeTeamChange.store_choice!(entry, detection:, action: 'move', user_id: 1)
      write_phase_files!(programs: [program_entry('M25')], badges: [entry])
      FactoryBot.create(:meeting_relay_swimmer, badge: old_badge, swimmer:) # (appears after the operator's choice)

      expect { committer.commit_all }.to raise_error(StandardError, /stale/)
        .and(not_change { GogglesDb::Team.unscoped.count })
        .and(not_change { old_mir.reload.attributes })
        .and(not_change { old_badge.reload.attributes })
      expect(committer.sql_log.last).to eq('ROLLBACK;')
      expect(committer.stats[:errors].join).to include(swimmer_key)
    end

    it "refuses a stored 'create' made on other facts instead of applying the default move: nothing is written", :aggregate_failures do
      old_mir = old_result(program1, seconds: 31, laps: [50])
      stage_result('1-100SL-M25-M', seconds: 29, bound_to: old_mir, meeting_program_id: program1.id)
      detection = DataFix::BadgeTeamChange.detect_all(badges: [badge_entry], team_id_by_key: { team_key => nil }, season_id: fin_season.id,
                                                      meeting_id: meeting.id, source_path: src_path).values.first
      expect(detection['default_action']).to eq('move')
      entry = badge_entry.dup
      # (the operator chose 'create' while the swimmer held another old badge, since replaced)
      DataFix::BadgeTeamChange.store_choice!(entry, detection: detection.merge('from_badge_id' => old_badge.id + 1_000_000,
                                                                               'candidate_badge_ids' => [old_badge.id + 1_000_000]),
                                                    action: 'create', user_id: 1)
      write_phase_files!(programs: [program_entry('M25')], badges: [entry])

      expect { committer.commit_all }.to raise_error(StandardError, /stale/)
        .and(not_change { GogglesDb::Team.unscoped.count })
        .and(not_change { season_badges.count })
        .and(not_change { old_badge.reload.attributes })
        .and(not_change { old_mir.reload.attributes })
      expect(committer.sql_log.last).to eq('ROLLBACK;')
    end
  end
end

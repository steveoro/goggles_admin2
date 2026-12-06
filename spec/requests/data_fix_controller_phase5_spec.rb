# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFixController do
  include AdminSignInHelpers

  describe 'Phase 5 (Results) integration' do
    let(:admin_user) { prepare_admin_user }
    let(:temp_dir) { Dir.mktmpdir }
    let(:source_file_a) { File.join(temp_dir, 'source_a.json') }
    let(:source_file_b) { File.join(temp_dir, 'source_b.json') }
    let(:phase1_file_a) { source_file_a.sub('.json', '-phase1.json') }
    let(:phase5_file_a) { source_file_a.sub('.json', '-phase5.json') }

    before(:each) do
      sign_in_admin(admin_user)
      File.write(source_file_a, JSON.pretty_generate({ 'layoutType' => 4, 'events' => [] }))
      File.write(source_file_b, JSON.pretty_generate({ 'layoutType' => 4, 'events' => [] }))

      File.write(
        phase5_file_a,
        JSON.pretty_generate(
          {
            'name' => 'phase5',
            'source_file' => File.basename(source_file_a),
            'programs' => [
              {
                'session_order' => 1,
                'event_key' => '100SL',
                'event_code' => '100SL',
                'category_code' => 'M25',
                'gender_code' => 'M',
                'relay' => false,
                'result_count' => 1
              },
              {
                'session_order' => 1,
                'event_key' => '200RA',
                'event_code' => '200RA',
                'category_code' => 'M30',
                'gender_code' => nil,
                'relay' => false,
                'result_count' => 1
              },
              {
                'session_order' => 1,
                'event_key' => '4X50SL',
                'event_code' => '4X50SL',
                'category_code' => 'M120',
                'gender_code' => 'X',
                'relay' => true,
                'result_count' => 1
              }
            ]
          }
        )
      )
    end

    after(:each) do
      FileUtils.rm_rf(temp_dir) if File.directory?(temp_dir)
    end

    describe 'GET /data_fix/review_results with phase5_v2=1' do
      def rewrite_phase5_programs!(programs)
        File.write(
          phase5_file_a,
          JSON.pretty_generate(
            {
              'name' => 'phase5',
              'source_file' => File.basename(source_file_a),
              'programs' => programs
            }
          )
        )
      end

      def ensure_phase1_season!
        season = GogglesDb::Season.first ||
                 FactoryBot.create(
                   :season,
                   season_type_id: GogglesDb::SeasonType::MAS_FIN_ID,
                   edition_type_id: GogglesDb::EditionType::YEARLY_ID,
                   timing_type_id: GogglesDb::TimingType::AUTOMATIC_ID
                 )
        File.write(phase1_file_a, JSON.pretty_generate({ 'data' => { 'season_id' => season.id } }))
        season
      end

      def seed_team_swimmer_context!(season:, with_badge:)
        team = FactoryBot.create(:team)
        team_affiliation = FactoryBot.create(:team_affiliation, team: team, season: season)
        swimmer = FactoryBot.create(:swimmer)
        return { team: team, team_affiliation: team_affiliation, swimmer: swimmer, badge: nil } unless with_badge

        category_type = season.category_types.where(relay: false).first || FactoryBot.create(:category_type, season: season)
        badge = FactoryBot.create(
          :badge,
          swimmer: swimmer,
          team: team,
          team_affiliation: team_affiliation,
          season: season,
          category_type: category_type
        )

        { team: team, team_affiliation: team_affiliation, swimmer: swimmer, badge: badge }
      end

      def expect_no_phase5_issues!
        get review_results_path(file_path: source_file_a, phase5_v2: 1)
        expect(response).to be_successful
        expect(response.body).to include(I18n.t('data_fix.wizard.results.all_valid'))
        expect(response.body).to include(I18n.t('data_fix.wizard.results.all_valid_hint'))
      end

      before(:each) do
        GogglesDb::DataImportMeetingIndividualResult.create!(
          import_key: '1-100SL-M25-M/AAA|SOURCE|1980',
          phase_file_path: source_file_a,
          swimmer_key: 'AAA|SOURCE|1980',
          rank: 1
        )
        GogglesDb::DataImportMeetingIndividualResult.create!(
          import_key: '1-200RA-M30-/UNK|NO_GENDER|1981',
          meeting_program_key: '1-200RA-M30-',
          phase_file_path: source_file_a,
          swimmer_key: 'UNK|NO_GENDER|1981',
          rank: 2
        )
        GogglesDb::DataImportMeetingIndividualResult.create!(
          import_key: '1-100SL-M25-M/LEAK|SWIMMER|1977',
          phase_file_path: source_file_b,
          swimmer_key: 'LEAK|SWIMMER|1977',
          rank: 99
        )

        GogglesDb::DataImportMeetingRelayResult.create!(
          import_key: '1-4X50SL-M120-X/TEAM_A/02:00.00',
          phase_file_path: source_file_a,
          rank: 5
        )
        GogglesDb::DataImportMeetingRelayResult.create!(
          import_key: '1-4X50SL-M120-X/TEAM_LEAK/02:22.22',
          phase_file_path: source_file_b,
          rank: 77
        )
      end

      it 'scopes per-program rendering to current source path only' do
        get review_results_path(file_path: source_file_a, phase5_v2: 1)

        expect(response).to be_successful
        expect(response.body).to include('AAA|SOURCE|1980')
        expect(response.body).to include('UNK|NO_GENDER|1981')
        expect(response.body).not_to include('LEAK|SWIMMER|1977')
        expect(response.body).to include('1 relay results')
        expect(response.body).not_to include('2 relay results')
      end

      it 'shows retry warning and stores retry flag in phase5 metadata' do
        File.write(
          source_file_a,
          JSON.generate(
            {
              'layoutType' => 4,
              'sections' => [
                {
                  'retry' => { 'message' => 'temporary crawler error' }
                }
              ]
            }
          )
        )

        get review_results_path(file_path: source_file_a, phase5_v2: 1)

        expect(response).to be_successful
        expect(response.body).to include(ERB::Util.html_escape(I18n.t('data_import.data_fix.msg.warning_retry_needed')))

        phase5_payload = JSON.parse(File.read(phase5_file_a))
        expect(phase5_payload.dig('_meta', 'retry_needed')).to be true
      end

      it 'flags unresolved program gender as an issue' do
        get review_results_path(file_path: source_file_a, phase5_v2: 1)

        expect(response).to be_successful
        expect(response.body).to include(I18n.t('data_fix.wizard.results.issues_found', count: '').strip)
        expect(response.body).to include(ERB::Util.html_escape(I18n.t('data_fix.wizard.results.issues_help')))
      end

      it 'does not flag nil meeting_program_id as issue when links are coherent and key has gender' do
        GogglesDb::DataImportMeetingIndividualResult.delete_all
        GogglesDb::DataImportMeetingRelayResult.delete_all
        rewrite_phase5_programs!([
                                   {
                                     'session_order' => 1,
                                     'event_key' => '100SL',
                                     'event_code' => '100SL',
                                     'category_code' => 'M25',
                                     'gender_code' => 'M',
                                     'relay' => false,
                                     'result_count' => 1
                                   }
                                 ])
        season = ensure_phase1_season!
        seeded = seed_team_swimmer_context!(season: season, with_badge: true)

        GogglesDb::DataImportMeetingIndividualResult.create!(
          import_key: '1-100SL-M25-M/COHERENT|SWIMMER|1980',
          meeting_program_key: '1-100SL-M25-M',
          phase_file_path: source_file_a,
          swimmer_id: seeded[:swimmer].id,
          swimmer_key: 'COHERENT|SWIMMER|1980',
          team_id: seeded[:team].id,
          badge_id: seeded[:badge].id,
          rank: 1
        )
        expect_no_phase5_issues!
      end

      it 'does not flag missing badge_id when swimmer/team links are solvable' do
        GogglesDb::DataImportMeetingIndividualResult.delete_all
        GogglesDb::DataImportMeetingRelayResult.delete_all
        rewrite_phase5_programs!([
                                   {
                                     'session_order' => 1,
                                     'event_key' => '100SL',
                                     'event_code' => '100SL',
                                     'category_code' => 'M25',
                                     'gender_code' => 'M',
                                     'relay' => false,
                                     'result_count' => 1
                                   }
                                 ])
        season = ensure_phase1_season!
        seeded = seed_team_swimmer_context!(season: season, with_badge: false)

        GogglesDb::DataImportMeetingIndividualResult.create!(
          import_key: '1-100SL-M25-M/NEW|BADGE|1984',
          meeting_program_key: '1-100SL-M25-M',
          phase_file_path: source_file_a,
          swimmer_id: seeded[:swimmer].id,
          swimmer_key: 'NEW|BADGE|1984',
          team_id: seeded[:team].id,
          team_key: seeded[:team].editable_name,
          badge_id: nil,
          rank: 1
        )
        expect_no_phase5_issues!
      end

      it 'does not flag missing team_affiliation_id for relay when team link is solvable' do
        GogglesDb::DataImportMeetingIndividualResult.delete_all
        GogglesDb::DataImportMeetingRelayResult.delete_all
        GogglesDb::DataImportMeetingRelaySwimmer.delete_all
        rewrite_phase5_programs!([
                                   {
                                     'session_order' => 1,
                                     'event_key' => '4X50SL',
                                     'event_code' => '4X50SL',
                                     'category_code' => 'M120',
                                     'gender_code' => 'X',
                                     'relay' => true,
                                     'result_count' => 1
                                   }
                                 ])
        season = ensure_phase1_season!
        seeded = seed_team_swimmer_context!(season: season, with_badge: false)

        GogglesDb::DataImportMeetingRelayResult.create!(
          import_key: '1-4X50SL-M120-X/TEAM_SOLVABLE/02:01.11',
          meeting_program_key: '1-4X50SL-M120-X',
          phase_file_path: source_file_a,
          team_id: seeded[:team].id,
          team_key: seeded[:team].editable_name,
          team_affiliation_id: nil,
          rank: 1
        )
        GogglesDb::DataImportMeetingRelaySwimmer.create!(
          import_key: '1-4X50SL-M120-X/TEAM_SOLVABLE/02:01.11-swimmer1',
          parent_import_key: '1-4X50SL-M120-X/TEAM_SOLVABLE/02:01.11',
          phase_file_path: source_file_a,
          swimmer_id: seeded[:swimmer].id,
          swimmer_key: 'SOLVABLE|RELAY|1982',
          badge_id: nil,
          relay_order: 1
        )
        expect_no_phase5_issues!
      end
    end

    describe 'POST /data_fix/toggle_individual_result_overwrite' do
      # (a current snapshot: the JSON endpoints refuse an outdated one, see the example below; rows still carrying
      # the pre-v4 'selected' flag are normalized to an action)
      def write_overwrite_metadata!(candidates, version: DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION)
        payload = JSON.parse(File.read(phase5_file_a))
        payload['_meta'] = {
          'individual_result_overwrite' => {
            'enabled' => true,
            'snapshot' => { 'version' => version, 'candidates' => candidates }
          }
        }
        File.write(phase5_file_a, JSON.pretty_generate(payload))
      end

      it 'refuses an action change on an outdated snapshot, asking for the rebuild (0.10.121)' do
        write_overwrite_metadata!([{ 'id' => 900, 'meeting_program_id' => 200, 'swimmer_id' => 1, 'team_id' => 2,
                                     'minutes' => 0, 'seconds' => 36, 'hundredths' => 5, 'action' => 'keep' }], version: 4)
        before = File.binread(phase5_file_a)

        post update_individual_result_overwrite_candidate_path(file_path: source_file_a, candidate_id: 900, candidate_action: 'delete')

        expect(response).to be_unprocessable
        expect(response.parsed_body).to include('success' => false)
        expect(response.parsed_body['error']).to include('Outdated individual-result overwrite snapshot (v4')
        expect(File.binread(phase5_file_a)).to eq(before)
      end

      it 'persists enabled overwrite metadata and clears it when disabled' do
        season = GogglesDb::Season.first || FactoryBot.create(:season)
        File.write(phase1_file_a, JSON.pretty_generate({ 'data' => { 'season_id' => season.id } }))
        post toggle_individual_result_overwrite_path(file_path: source_file_a, enabled: '1')

        expect(response).to redirect_to(review_results_path(file_path: source_file_a, phase5_v2: 1))
        enabled_payload = JSON.parse(File.read(phase5_file_a))
        expect(enabled_payload.dig('_meta', 'individual_result_overwrite', 'correction_enabled')).to be true
        expect(enabled_payload.dig('_meta', 'individual_result_overwrite', 'purge_enabled')).to be false
        expect(enabled_payload.dig('_meta', 'individual_result_overwrite', 'snapshot', 'candidates')).to eq([])

        post toggle_individual_result_overwrite_path(file_path: source_file_a, enabled: '0')

        disabled_payload = JSON.parse(File.read(phase5_file_a))
        expect(disabled_payload.dig('_meta', 'individual_result_overwrite', 'correction_enabled')).to be false
        expect(disabled_payload.dig('_meta', 'individual_result_overwrite', 'snapshot', 'candidates')).to eq([])
      end

      it 'renders the overwrite mode as a switch posting the new state (0.10.101)' do
        season = GogglesDb::Season.first || FactoryBot.create(:season)
        File.write(phase1_file_a, JSON.pretty_generate({ 'data' => { 'season_id' => season.id } }))
        get review_results_path(file_path: source_file_a, phase5_v2: 1)
        form = response.parsed_body.at_css("form[action='#{toggle_individual_result_overwrite_path}']")
        expect(form.at_css('input#data-fix-correction-switch[role=switch][name=enabled]').to_h.slice('value',
                                                                                                     'checked')).to eq('value' => '1', 'checked' => 'checked')

        post toggle_individual_result_overwrite_path(file_path: source_file_a, enabled: '1')
        follow_redirect!
        form = response.parsed_body.at_css("form[action='#{toggle_individual_result_overwrite_path}']")
        expect(form.at_css('input#data-fix-correction-switch')['checked']).to be_present
        expect(form.at_css('input[type=hidden][name=file_path]')['value']).to be_present
      end

      it 'autosaves individual selection and applies bulk selection operations' do
        write_overwrite_metadata!([
                                    { 'id' => 900, 'meeting_program_id' => 200, 'swimmer_id' => 1, 'team_id' => 2,
                                      'minutes' => 0, 'seconds' => 36, 'hundredths' => 5, 'selected' => true },
                                    { 'id' => 901, 'meeting_program_id' => 201, 'swimmer_id' => 1, 'team_id' => 2,
                                      'minutes' => 0, 'seconds' => 0, 'hundredths' => 0, 'selected' => false }
                                  ])

        post update_individual_result_overwrite_candidate_path(
          file_path: source_file_a, candidate_id: 900, selected: '0'
        )

        expect(response).to be_successful
        expect(response.parsed_body).to include('success' => true, 'action' => 'keep', 'keep_count' => 2,
                                                'delete_count' => 0, 'total_count' => 2)

        post bulk_update_individual_result_overwrite_path(file_path: source_file_a, operation: 'select_all_deletions')
        expect(response.parsed_body).to include('success' => true, 'delete_count' => 2, 'total_count' => 2)

        post bulk_update_individual_result_overwrite_path(file_path: source_file_a, operation: 'clear_zero_timing_deletions')
        expect(response.parsed_body).to include('success' => true, 'delete_count' => 1, 'total_count' => 2)
      end

      it 'renders ignored candidates with full details' do
        payload = JSON.parse(File.read(phase5_file_a))
        payload['_meta'] = {
          'individual_result_overwrite' => {
            'enabled' => true,
            'snapshot' => {
              'version' => 2,
              'candidates' => [{
                'id' => 900,
                'meeting_program_id' => 200,
                'swimmer_id' => 39_198,
                'team_id' => 42,
                'session_order' => 1,
                'event_code' => '50SL',
                'category_code' => 'M55',
                'gender_code' => 'M',
                'rank' => 3,
                'timing' => '36.05',
                'lap_count' => 2,
                'swimmer_name' => 'Guerra Cristiano',
                'swimmer_year_of_birth' => 1970,
                'team_name' => 'SAN MARINO MASTER',
                'reason' => 'Not present in imported source',
                'selected' => false
              }]
            }
          }
        }
        File.write(phase5_file_a, JSON.pretty_generate(payload))

        get review_results_path(file_path: source_file_a, phase5_v2: 1)

        expect(response).to be_successful
        expect(response.body).to include('50SL')
        expect(response.body).to include('Guerra Cristiano')
        expect(response.body).to include('SAN MARINO MASTER')
        expect(response.body).to include('Not present in imported source')
        expect(response.body).to include('Mantieni esistente')
        expect(response.body).not_to include('>ELIMINA<')
      end

      it 'labels each candidate status with its action text and offers Delete only when the target is not conflicted' do
        reconciler_version = DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION
        base = { 'meeting_program_id' => 200, 'swimmer_id' => 1, 'team_id' => 2, 'session_order' => 1, 'event_code' => '50SL',
                 'category_code' => 'M55', 'gender_code' => 'M', 'minutes' => 0, 'seconds' => 36, 'hundredths' => 5 }
        candidates = [
          base.merge('id' => 900, 'target_state' => 'target_missing', 'action' => 'delete'),
          base.merge('id' => 901, 'target_state' => 'target_conflict', 'action' => 'keep', 'merge_ambiguous' => true),
          base.merge('id' => 902, 'target_state' => 'target_missing', 'action' => 'keep')
        ]
        payload = JSON.parse(File.read(phase5_file_a))
        payload['_meta'] = { 'individual_result_overwrite' => { 'enabled' => true, 'purge_enabled' => true,
                                                                'snapshot' => { 'version' => reconciler_version, 'candidates' => candidates } } }
        File.write(phase5_file_a, JSON.pretty_generate(payload))
        # (one staged row: a source without results renders no program card)
        GogglesDb::DataImportMeetingIndividualResult.create!(import_key: 'status-spec-row', phase_file_path: source_file_a,
                                                             meeting_program_key: '1-50SL-M55-M', swimmer_id: 3, team_id: 2,
                                                             minutes: 0, seconds: 37, hundredths: 0)

        get review_results_path(file_path: source_file_a, phase5_v2: 1, filter_issues: 0)

        expect(response).to be_successful
        page = response.parsed_body
        status = ->(id) { page.at_css("tr#overwrite-candidate-#{id} [data-data-fix-overwrite-status]") }
        delete_option = ->(id) { page.at_css("tr#overwrite-candidate-#{id} select option[value='delete']") }
        expect(status.call(900).text.strip).to eq(I18n.t('data_import.data_fix.individual_result_action_delete'))
        expect(status.call(900)['class']).to eq('badge text-bg-light text-danger')
        expect(status.call(902).text.strip).to eq(I18n.t('data_import.data_fix.individual_result_action_keep'))
        expect(status.call(902)['class']).to eq('badge text-bg-secondary')
        expect(delete_option.call(901)).to have_attribute('disabled')
        expect(delete_option.call(902)).not_to have_attribute('disabled')
      end

      it 'autosaves merge toggle state and updates the merge count' do
        write_overwrite_metadata!([
                                    { 'id' => 900, 'meeting_program_id' => 200, 'swimmer_id' => 1, 'team_id' => 2,
                                      'minutes' => 0, 'seconds' => 36, 'hundredths' => 5, 'selected' => true,
                                      'merge_available' => true, 'merge_target_import_key' => 'import-target',
                                      'merge' => true },
                                    { 'id' => 901, 'meeting_program_id' => 201, 'swimmer_id' => 1, 'team_id' => 2,
                                      'minutes' => 0, 'seconds' => 0, 'hundredths' => 0, 'selected' => true,
                                      'merge_available' => false, 'merge' => false }
                                  ])

        post update_individual_result_merge_candidate_path(
          file_path: source_file_a, candidate_id: 900, merge: '0'
        )

        expect(response).to be_successful
        expect(response.parsed_body).to include('success' => true, 'candidate_id' => 900, 'merge' => false,
                                                'delete_count' => 2, 'merge_count' => 0, 'total_count' => 2)
      end

      it 'rejects merge toggle when the candidate has no merge target' do
        write_overwrite_metadata!([
                                    { 'id' => 900, 'meeting_program_id' => 200, 'swimmer_id' => 1, 'team_id' => 2,
                                      'minutes' => 0, 'seconds' => 36, 'hundredths' => 5, 'selected' => true }
                                  ])

        post update_individual_result_merge_candidate_path(
          file_path: source_file_a, candidate_id: 900, merge: '1'
        )

        expect(response).to be_unprocessable
        expect(response.parsed_body).to include('success' => false)
      end

      it 'requires deletion confirmation before Phase 6 when candidates are stored' do
        payload = JSON.parse(File.read(phase5_file_a))
        payload['_meta'] = {
          'individual_result_overwrite' => {
            'enabled' => true,
            'purge_enabled' => true,
            'snapshot' => {
              'version' => 2,
              'candidates' => [{ 'id' => 123, 'meeting_program_id' => 1, 'swimmer_id' => 2, 'team_id' => 3, 'selected' => true }]
            }
          }
        }
        File.write(phase5_file_a, JSON.pretty_generate(payload))

        post commit_phase6_path(file_path: source_file_a)

        expect(response).to redirect_to(data_fix_commit_summary_path(file_path: source_file_a))
        expect(flash[:alert]).to include('conferma esplicita')
      end
    end

    describe 'individual-result overwrite block: refresh, single-block writes and the build lease (0.10.109)' do
      let(:reconciler) { DataFix::IndividualResultOverwriteReconciler }
      let(:programs) { JSON.parse(File.read(phase5_file_a))['programs'] }
      let(:base_candidate) do
        { 'meeting_program_id' => 200, 'swimmer_id' => 1, 'team_id' => 2, 'session_order' => 1, 'event_code' => '50SL',
          'category_code' => 'M55', 'gender_code' => 'M', 'minutes' => 0, 'seconds' => 36, 'hundredths' => 5,
          'review_required' => false, 'review_reasons' => [], 'merge' => false }
      end
      let(:discovered) do
        [base_candidate.merge('id' => 900, 'target_state' => 'target_unbound', 'merge_target_import_key' => 'refresh-spec-row',
                              'action' => 'correct'),
         base_candidate.merge('id' => 901, 'meeting_program_id' => 201, 'target_state' => 'target_missing', 'action' => 'keep')]
      end

      before(:each) do
        season = GogglesDb::Season.first || FactoryBot.create(:season)
        File.write(phase1_file_a, JSON.pretty_generate({ 'data' => { 'id' => 4242, 'season_id' => season.id } }))
        # (a staged row: the source carries results, so Step 5 keeps its overwrite block)
        GogglesDb::DataImportMeetingIndividualResult.create!(import_key: 'refresh-spec-row', phase_file_path: source_file_a,
                                                             meeting_program_key: '1-50SL-M55-M', swimmer_id: 1, team_id: 2,
                                                             minutes: 0, seconds: 36, hundredths: 5)
        allow(reconciler).to receive(:new).and_return(instance_double(reconciler, discover: discovered))
      end

      def store_block!(block)
        payload = JSON.parse(File.read(phase5_file_a))
        payload['_meta'] = { 'individual_result_overwrite' => block }
        File.write(phase5_file_a, JSON.pretty_generate(payload))
      end

      def stored_block
        JSON.parse(File.read(phase5_file_a)).dig('_meta', 'individual_result_overwrite')
      end

      def stored_actions
        stored_block.dig('snapshot', 'candidates').to_h { |row| [row['id'], row['action']] }
      end

      def current_block(candidates, correction: true, purge: false)
        { 'correction_enabled' => correction, 'purge_enabled' => purge,
          'snapshot' => { 'version' => reconciler::SNAPSHOT_VERSION, 'candidates' => candidates } }
      end

      def hold_lease_elsewhere!
        Ops::PipelineSource.for_path!(source_file_a).acquire_lease!('job:abc', ttl: 10.minutes)
      end

      describe 'GET review_results' do
        it 'builds a missing block from the discovery, writing only that block of the file' do
          original_programs = programs
          get review_results_path(file_path: source_file_a, phase5_v2: 1, filter_issues: 0)

          expect(response).to be_successful
          expect(stored_block).to include('correction_enabled' => true, 'purge_enabled' => false)
          expect(stored_actions).to eq(900 => 'correct', 901 => 'keep')
          expect(JSON.parse(File.read(phase5_file_a))['programs']).to eq(original_programs)
          expect(reconciler).to have_received(:new).with(meeting_id: 4242, import_rows: [an_object_having_attributes(import_key: 'refresh-spec-row')])
                                                   .at_least(:once)
        end

        it 'keeps a current block as stored' do
          block = current_block([discovered.first.merge('action' => 'keep')])
          store_block!(block)

          get review_results_path(file_path: source_file_a, phase5_v2: 1, filter_issues: 0)

          expect(response).to be_successful
          expect(stored_block).to eq(block)
        end

        it 'refreshes an outdated (pre-v4) block, carrying the operator choices' do
          legacy = base_candidate.merge('id' => 901, 'meeting_program_id' => 201, 'target_state' => 'target_missing', 'selected' => true)
          store_block!('enabled' => true, 'snapshot' => { 'version' => 3, 'candidates' => [legacy] })

          get review_results_path(file_path: source_file_a, phase5_v2: 1, filter_issues: 0)

          expect(response).to be_successful
          expect(stored_block['snapshot']['version']).to eq(reconciler::SNAPSHOT_VERSION)
          expect(stored_block).to include('correction_enabled' => true, 'purge_enabled' => false)
          expect(stored_actions).to eq(900 => 'correct', 901 => 'delete')
        end

        it 'repairs a malformed block (switches kept, choices reset) and tells the operator' do
          store_block!('correction_enabled' => false, 'purge_enabled' => true, 'snapshot' => { 'version' => 4 })

          get review_results_path(file_path: source_file_a, phase5_v2: 1, filter_issues: 0)

          expect(response).to be_successful
          expect(stored_block).to include('correction_enabled' => false, 'purge_enabled' => true)
          expect(stored_actions).to eq(900 => 'correct', 901 => 'keep')
          expect(response.body).to include(CGI.escapeHTML(I18n.t('data_import.data_fix.individual_result_overwrite_repaired')))
        end

        it 'writes nothing while another build holds the lease, rendering the refreshed block from memory' do
          hold_lease_elsewhere!

          get review_results_path(file_path: source_file_a, phase5_v2: 1, filter_issues: 0)

          expect(response).to be_successful
          expect(stored_block).to be_nil
          expect(response.parsed_body.at_css('tr#overwrite-candidate-900')).to be_present
        end

        it 'never writes back the program list it read earlier (a build finishing meanwhile wins)' do
          rebuilt_programs = [programs.first.merge('result_count' => 7)]
          allow(DataFix::StagingRows).to receive(:load_staging_rows).and_wrap_original do |original, *args|
            payload = JSON.parse(File.read(phase5_file_a))
            File.write(phase5_file_a, JSON.generate(payload.merge('programs' => rebuilt_programs))) if payload['programs'] != rebuilt_programs
            original.call(*args)
          end

          get review_results_path(file_path: source_file_a, phase5_v2: 1, filter_issues: 0)

          expect(response).to be_successful
          expect(JSON.parse(File.read(phase5_file_a))['programs']).to eq(rebuilt_programs)
          expect(stored_actions).to eq(900 => 'correct', 901 => 'keep')
        end

        it 'rebuilds a stale, unedited Phase 5 by itself even with correction actions (the build keeps the choices)' do
          store_block!(current_block(discovered))
          DataFix::Pipeline.for(source_file_a).send(:stamp_built!, 5)
          payload = JSON.parse(File.read(phase5_file_a))
          payload['_meta']['built']['inputs']['source'] = 'an older source'
          File.write(phase5_file_a, JSON.generate(payload))
          allow(DataFix::Pipeline::Recipes).to receive(:build).and_return({})

          get review_results_path(file_path: source_file_a, phase5_v2: 1)

          expect(response).to redirect_to(review_results_path(file_path: source_file_a, phase5_v2: 1))
          expect(flash[:notice]).to eq(I18n.t('data_fix.pipeline.phase5_auto_rebuilt'))
          expect(DataFix::Pipeline::Recipes).to have_received(:build).with(anything, 5)
        end
      end

      describe 'POST toggle_individual_result_overwrite' do
        it 'stores a full snapshot in either mode (purge switched on without any block)' do
          post toggle_individual_result_overwrite_path(file_path: source_file_a, mode: 'purge', enabled: '1')

          expect(response).to redirect_to(review_results_path(file_path: source_file_a, phase5_v2: 1))
          expect(stored_block).to include('correction_enabled' => true, 'purge_enabled' => true)
          expect(stored_actions).to eq(900 => 'correct', 901 => 'keep')
        end

        it 'refreshes the snapshot when correction is switched on, keeping the operator choices and the other switch' do
          store_block!(current_block([discovered.last.merge('action' => 'delete')], correction: false, purge: true))

          post toggle_individual_result_overwrite_path(file_path: source_file_a, enabled: '1')

          expect(stored_block).to include('correction_enabled' => true, 'purge_enabled' => true)
          expect(stored_actions).to eq(900 => 'correct', 901 => 'delete')
        end

        it 'rebuilds a malformed block instead of failing' do
          store_block!('correction_enabled' => true, 'snapshot' => { 'version' => 4, 'candidates' => 'x' })

          post toggle_individual_result_overwrite_path(file_path: source_file_a, mode: 'purge', enabled: '0')

          expect(flash[:alert]).to be_nil
          expect(stored_block).to include('correction_enabled' => true, 'purge_enabled' => false)
          expect(stored_actions).to eq(900 => 'correct', 901 => 'keep')
        end

        it 'answers an alert and writes nothing when a build takes the lease first' do
          allow_any_instance_of(Ops::PipelineSource).to receive(:acquire_lease!).and_return(false) # rubocop:disable RSpec/AnyInstance
          before = File.binread(phase5_file_a)

          post toggle_individual_result_overwrite_path(file_path: source_file_a, enabled: '1')

          expect(response).to redirect_to(review_results_path(file_path: source_file_a, phase5_v2: 1))
          expect(flash[:alert]).to eq(I18n.t('data_fix.pipeline.lease_busy'))
          expect(File.binread(phase5_file_a)).to eq(before)
        end
      end

      describe 'the JSON overwrite endpoints' do
        before(:each) { store_block!(current_block(discovered)) }

        it 'replace only the overwrite block of the file re-read before the write' do
          rebuilt_programs = [programs.first.merge('result_count' => 7)]
          allow(reconciler).to receive(:update_action).and_wrap_original do |original, **kwargs|
            payload = JSON.parse(File.read(phase5_file_a))
            File.write(phase5_file_a, JSON.generate(payload.merge('programs' => rebuilt_programs)))
            original.call(**kwargs)
          end

          post update_individual_result_overwrite_candidate_path(file_path: source_file_a, candidate_id: 900, candidate_action: 'keep')

          expect(response.parsed_body).to include('success' => true, 'action' => 'keep')
          expect(JSON.parse(File.read(phase5_file_a))['programs']).to eq(rebuilt_programs)
          expect(stored_actions).to eq(900 => 'keep', 901 => 'keep')
        end

        it 'answer 409 with a clear error and write nothing while a build holds the lease' do
          hold_lease_elsewhere!
          before = File.binread(phase5_file_a)

          post update_individual_result_overwrite_candidate_path(file_path: source_file_a, candidate_id: 900, candidate_action: 'keep')
          expect(response).to have_http_status(:conflict)
          expect(response.parsed_body).to include('success' => false, 'error' => I18n.t('data_fix.pipeline.lease_busy'))

          post update_individual_result_merge_candidate_path(file_path: source_file_a, candidate_id: 900, merge: '0')
          expect(response).to have_http_status(:conflict)

          post bulk_update_individual_result_overwrite_path(file_path: source_file_a, operation: 'select_all_deletions')
          expect(response).to have_http_status(:conflict)
          expect(File.binread(phase5_file_a)).to eq(before)
        end
      end

      describe 'commit pages' do
        it 'build a missing block on the summary (a Phase 5 built before 0.10.109), so that the commit carries the corrections' do
          get data_fix_commit_summary_path(file_path: source_file_a)

          expect(response).to be_successful
          expect(stored_actions).to eq(900 => 'correct', 901 => 'keep')
        end

        it 'refuse the commit of a malformed block without raising, and the summary repairs it' do
          store_block!('purge_enabled' => true, 'snapshot' => { 'version' => 9, 'candidates' => [] })

          post commit_phase6_path(file_path: source_file_a)
          expect(response).to have_http_status(:redirect).or have_http_status(:unprocessable_content)
          expect(stored_block['snapshot']['version']).to eq(9)

          get data_fix_commit_summary_path(file_path: source_file_a)
          expect(response).to be_successful
          expect(stored_block).to include('correction_enabled' => false, 'purge_enabled' => true)
          expect(stored_actions).to eq(900 => 'correct', 901 => 'keep')
        end
      end
    end

    describe 'DELETE /data_fix/sessions/purge (per source)' do
      before(:each) do
        GogglesDb::DataImportMeetingIndividualResult.create!(
          import_key: 'purge-mir',
          phase_file_path: source_file_a,
          swimmer_key: 'PURGE|MIR|1980'
        )
        GogglesDb::DataImportLap.create!(
          import_key: 'purge-lap',
          parent_import_key: 'purge-mir',
          phase_file_path: source_file_a,
          length_in_meters: 50
        )
        GogglesDb::DataImportMeetingRelayResult.create!(
          import_key: 'purge-mrr',
          phase_file_path: source_file_a
        )
        GogglesDb::DataImportMeetingRelaySwimmer.create!(
          import_key: 'purge-mrs',
          parent_import_key: 'purge-mrr',
          phase_file_path: source_file_a,
          relay_order: 1
        )
        GogglesDb::DataImportRelayLap.create!(
          import_key: 'purge-relay-lap',
          parent_import_key: 'purge-mrr',
          phase_file_path: source_file_a,
          length_in_meters: 50
        )
      end

      it "clears the source's rows from all five temp tables and redirects to the sessions list with a notice" do
        delete data_fix_sessions_purge_path, params: { source_path: source_file_a }

        expect(response).to redirect_to(data_fix_sessions_path)
        expect(flash[:notice]).to eq(I18n.t('data_import.data_fix.discard_source_done', total: 5, source: source_file_a))
        [
          GogglesDb::DataImportMeetingIndividualResult, GogglesDb::DataImportLap, GogglesDb::DataImportMeetingRelayResult,
          GogglesDb::DataImportMeetingRelaySwimmer, GogglesDb::DataImportRelayLap
        ].each { |table| expect(table.where(phase_file_path: source_file_a).count).to eq(0) }
      end
    end

    describe 'merge target verification guards' do
      def write_overwrite_metadata!(candidates, version:)
        payload = JSON.parse(File.read(phase5_file_a))
        payload['_meta'] = {
          'individual_result_overwrite' => {
            'enabled' => true,
            'purge_enabled' => true,
            'snapshot' => { 'version' => version, 'candidates' => candidates }
          }
        }
        File.write(phase5_file_a, JSON.pretty_generate(payload))
      end

      # A current snapshot: the Step 5 GET would refresh an outdated one from the discovery (the stored merge target is
      # not a discoverable one) and the JSON endpoints refuse it.
      def setup_merge_target!(version: DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION) # rubocop:disable Metrics/AbcSize
        season = GogglesDb::Season.first || FactoryBot.create(:season)
        File.write(phase1_file_a, JSON.pretty_generate({ 'data' => { 'season_id' => season.id } }))
        meeting = FactoryBot.create(:meeting, season: season)
        session = FactoryBot.create(:meeting_session, meeting: meeting)
        event_type = GogglesDb::EventType.where(code: '100SL').first || FactoryBot.create(:event_type, code: '100SL')
        event = FactoryBot.create(:meeting_event, meeting_session: session, event_type: event_type)
        category = season.category_types.where(relay: false).first || FactoryBot.create(:category_type, season: season)
        program_male = FactoryBot.create(:meeting_program_individual, meeting_event: event, category_type: category,
                                                                      gender_type: GogglesDb::GenderType.male)
        program_female = FactoryBot.create(:meeting_program_individual, meeting_event: event, category_type: category,
                                                                        gender_type: GogglesDb::GenderType.female)

        source_mir = FactoryBot.create(
          :meeting_individual_result,
          meeting_program: program_female,
          minutes: 0, seconds: 36, hundredths: 5
        )

        target_row = GogglesDb::DataImportMeetingIndividualResult.create!(
          import_key: 'target-1-100SL-M25-M',
          phase_file_path: source_file_a,
          meeting_program_id: program_male.id,
          meeting_program_key: '1-100SL-M25-M',
          swimmer_id: source_mir.swimmer_id,
          team_id: source_mir.team_id,
          minutes: 0, seconds: 36, hundredths: 5
        )

        write_overwrite_metadata!([
                                    { 'id' => source_mir.id, 'meeting_program_id' => program_female.id,
                                      'swimmer_id' => source_mir.swimmer_id, 'team_id' => source_mir.team_id,
                                      'minutes' => 0, 'seconds' => 36, 'hundredths' => 5, 'selected' => true,
                                      'merge' => true, 'merge_available' => true,
                                      'merge_target_import_key' => 'target-1-100SL-M25-M',
                                      'merge_target_program_key' => '1-100SL-M25-M' }
                                  ], version:)

        [source_mir, target_row]
      end

      it 'GET /data_fix/verify_result skips auto-fix and reports the merge target' do
        source_mir, target_row = setup_merge_target!

        get data_fix_verify_result_path(import_key: 'target-1-100SL-M25-M')

        expect(response).to be_successful
        result = response.parsed_body
        expect(result['merge_target']).to be true
        expect(result['merge_source_mir_id']).to eq(source_mir.id)
        expect(result['merge_message']).to include("MIR #{source_mir.id}")
        expect(result['auto_fixed']).to be_falsey
        target_row.reload
        expect(target_row.meeting_individual_result_id).to be_nil
      end

      it 'PATCH /data_fix/confirm_result_duplicate rejects manual fixes for a merge target' do
        source_mir, target_row = setup_merge_target!

        patch data_fix_confirm_result_duplicate_path(
          import_key: 'target-1-100SL-M25-M', existing_id: source_mir.id
        )

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body).to include('error')
        target_row.reload
        expect(target_row.meeting_individual_result_id).to be_nil
      end

      it 'renders the merge target detail line on review_results' do
        source_mir, _target_row = setup_merge_target!

        get review_results_path(file_path: source_file_a, phase5_v2: 1, filter_issues: 0)

        expect(response).to be_successful
        expect(response.body).to include("MIR #{source_mir.id}")
        expect(response.body).to include('100SL')
        expect(response.body).to include('M25')
        expect(response.body).to include('M')
        expect(response.body).to include('#program-card-0')
      end

      it 'auto-activates the issue filter on first render when issues are detected' do
        setup_merge_target!

        get review_results_path(file_path: source_file_a, phase5_v2: 1)

        expect(response).to be_successful
        expect(response.body).to include(I18n.t('data_fix.wizard.results.issues_found', count: '').strip)
        expect(response.body).to include(I18n.t('data_fix.wizard.buttons.show_all_programs'))
      end

      it 'keeps the issue filter off when explicitly disabled' do
        setup_merge_target!

        get review_results_path(file_path: source_file_a, phase5_v2: 1, filter_issues: 0)

        expect(response).to be_successful
        expect(response.body).to include(I18n.t('data_fix.wizard.buttons.show_only_issues'))
        expect(response.body).not_to include(I18n.t('data_fix.wizard.buttons.show_all_programs'))
      end
    end

    # 0.10.111: a staged row bound across teams (Import::Phase5Populator second pass) to an existing result, on a team
    # new to the DB (nil team id): the Step 5 card names the new team after Phase 2.
    describe 'a result changing team on review_results' do
      it 'shows the TEAM CHANGE pill and the old team → the Phase 2 name of the new team' do
        mir = FactoryBot.create(:meeting_individual_result, minutes: 0, seconds: 36, hundredths: 5)
        File.write(phase1_file_a, JSON.pretty_generate({ 'data' => { 'season_id' => mir.season.id, 'id' => mir.meeting.id } }))
        File.write(source_file_a.sub('.json', '-phase2.json'),
                   JSON.pretty_generate({ 'data' => { 'teams' => [{ 'key' => 'Ita 12001 ssd', 'team_id' => nil, 'name' => 'Ita 12001 ssd',
                                                                    'editable_name' => 'Italia 12001 SSD' }] } }))
        GogglesDb::DataImportMeetingIndividualResult.create!(
          import_key: '1-100SL-M25-M/ROSSI|MARIO|1980', phase_file_path: source_file_a, meeting_program_key: '1-100SL-M25-M',
          meeting_program_id: mir.meeting_program_id, meeting_individual_result_id: mir.id, swimmer_id: mir.swimmer_id,
          team_id: nil, team_key: 'Ita 12001 ssd', rank: mir.rank, minutes: 0, seconds: 36, hundredths: 5
        )

        get review_results_path(file_path: source_file_a, phase5_v2: 1, filter_issues: 0)

        expect(response).to be_successful
        team_cell = response.parsed_body.css('#program-card-0 tbody tr[id$="-row"] td')[3]
        new_team = "Italia 12001 SSD (#{I18n.t('data_import.data_fix.new_team_label')})"
        expect(team_cell.text.squish).to include(I18n.t('data_import.data_fix.outcome_team_change_badge'),
                                                 I18n.t('data_import.data_fix.outcome_team_change', from: mir.team.editable_name, to: new_team))
      end
    end

    describe 'Phase 5 without the phase5_v2 flag' do
      it 'renders the v2 review page (the phase5_v2 flag is optional)' do
        get review_results_path(file_path: source_file_a)

        expect(response).to be_successful
        expect(response.body).to include('Step 5: Results')
      end

      it 'resolves the canonical source path like the flagged request' do
        allow(DataFix::SourceResolver).to receive(:new).and_call_original

        get review_results_path(file_path: source_file_a)

        expect(response).to be_successful
        expect(DataFix::SourceResolver).to have_received(:new).at_least(:once)
      end
    end
  end
end

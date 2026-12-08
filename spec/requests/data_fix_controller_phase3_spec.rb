# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFixController do
  include AdminSignInHelpers

  describe 'Phase 3 (Swimmers) integration' do
    let(:admin_user) { prepare_admin_user }
    let(:temp_dir) { Dir.mktmpdir }
    let(:source_file) { File.join(temp_dir, 'test_source.json') }
    let(:phase2_file) { source_file.sub('.json', '-phase2.json') }
    let(:phase3_file) { source_file.sub('.json', '-phase3.json') }
    let(:season) { FactoryBot.create(:season) }
    let(:swimmer) { FactoryBot.create(:swimmer) }
    let(:team) { FactoryBot.create(:team) }

    before(:each) do
      sign_in_admin(admin_user)
      # Create a minimal source file
      File.write(source_file, JSON.generate({ 'layoutType' => 4, 'swimmers' => { 'John Doe' => 'John Doe' } }))
    end

    after(:each) do
      FileUtils.rm_rf(temp_dir) if File.directory?(temp_dir)
    end

    describe 'GET /data_fix/review_swimmers with phase3_v2=1' do
      before(:each) do
        # Create phase3 file with test data (including fuzzy_matches)
        phase3_data = {
          'season_id' => season.id,
          'swimmers' => [
            { 'key' => 'ALPHA|JOHN|1985', 'last_name' => 'Alpha', 'first_name' => 'John',
              'year_of_birth' => 1985, 'gender_type_code' => 'M', 'complete_name' => 'Alpha John',
              'swimmer_id' => nil, 'fuzzy_matches' => [] },
            { 'key' => 'BETA|JANE|1990', 'last_name' => 'Beta', 'first_name' => 'Jane',
              'year_of_birth' => 1990, 'gender_type_code' => 'F', 'complete_name' => 'Beta Jane',
              'swimmer_id' => swimmer.id, 'fuzzy_matches' => [{ 'id' => swimmer.id,
                                                                'display_label' => "#{swimmer.complete_name} (1990, ID: #{swimmer.id}, match: 95%)" }] },
            { 'key' => 'GAMMA|BOB|1988', 'last_name' => 'Gamma', 'first_name' => 'Bob',
              'year_of_birth' => 1988, 'gender_type_code' => 'M', 'complete_name' => 'Gamma Bob',
              'swimmer_id' => nil, 'fuzzy_matches' => [] }
          ],
          'badges' => [
            { 'swimmer_key' => 'BETA|JANE|1990', 'team_key' => 'Team A', 'season_id' => season.id }
          ]
        }
        pfm = PhaseFileManager.new(phase3_file)
        pfm.write!(data: phase3_data, meta: { 'generator' => 'test', 'generated_at' => Time.now.utc.iso8601 })
      end

      it 'loads the phase3 view successfully' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response).to be_successful
        expect(response.body).to include('Step 3: Swimmers')
      end

      it 'displays all swimmers from phase file' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response.body).to include('Alpha John')
        expect(response.body).to include('Beta Jane')
        expect(response.body).to include('Gamma Bob')
      end

      it 'flags a swimmer the solver left without the id of another swimmer of the source (0.20.6)' do
        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        data['swimmers'].first['shared_id_released'] = 'BETA|JANE|1990'
        pfm.write!(data:, meta: pfm.meta)

        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response.body).to include('data-fix-shared-id-badge', I18n.t('data_fix.wizard.badges.shared_id_released'))
      end

      it 'shows visual indicator for new swimmers (no DB ID)' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response.body).to include('bg-light-yellow') # New swimmer indicator
        expect(response.body).to include('text-bg-primary') # NEW badge
      end

      it 'shows visual indicator for matched swimmers (with DB ID)' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response.body).to include('bg-light') # Matched swimmer indicator
        expect(response.body).to include('text-bg-success') # ID badge
      end

      it 'displays empty swimmers message when no swimmers exist' do
        pfm = PhaseFileManager.new(phase3_file)
        pfm.write!(data: { 'swimmers' => [] }, meta: { 'generator' => 'test' })

        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response.body).to include(I18n.t('data_fix.wizard.swimmers.none').split('.').first)
      end

      it 'paginates swimmers correctly (default 100 per page)' do
        # Add more swimmers to test pagination
        swimmers = (1..120).map do |i|
          { 'key' => "SWIMMER#{i}|TEST|1990", 'last_name' => "Swimmer#{i}", 'first_name' => 'Test',
            'year_of_birth' => 1990, 'gender_type_code' => 'M', 'complete_name' => "Swimmer#{i} Test",
            'swimmer_id' => nil, 'fuzzy_matches' => [] }
        end
        pfm = PhaseFileManager.new(phase3_file)
        pfm.write!(data: { 'swimmers' => swimmers }, meta: { 'generator' => 'test' })

        get review_swimmers_path(file_path: source_file, phase3_v2: 1, swimmers_per_page: 100, swimmers_page: 1)
        expect(response).to be_successful
        expect(response.body).to include('Swimmer1 Test')
        expect(response.body).to include('Swimmer100 Test') # Last on page 1
        expect(response.body).not_to include('Swimmer101 Test') # First on page 2
      end

      it 'restores filter and pagination state from cookies when params are omitted' do # rubocop:disable RSpec/MultipleExpectations
        swimmers = (1..120).map do |i|
          {
            'key' => format('PERSISTSWIM%03d|TEST|1990', i),
            'last_name' => format('PersistSwimmer%03d', i),
            'first_name' => 'Test',
            'year_of_birth' => 1990,
            'gender_type_code' => 'M',
            'complete_name' => format('PersistSwimmer%03d Test', i),
            'swimmer_id' => nil,
            'fuzzy_matches' => []
          }
        end
        pfm = PhaseFileManager.new(phase3_file)
        pfm.write!(data: { 'season_id' => season.id, 'swimmers' => swimmers, 'badges' => [] },
                   meta: { 'generator' => 'test' })

        get review_swimmers_path(
          file_path: source_file,
          phase3_v2: 1,
          filter_state: 'none',
          q: 'PersistSwimmer',
          swimmers_per_page: 50,
          swimmers_page: 2
        )
        expect(response).to be_successful
        set_cookie_header = Array(response.headers['Set-Cookie']).join("\n")
        scope = "#{File.basename(File.dirname(source_file))}-test_source"
        expect(set_cookie_header).to include("data_fix_swimmers_#{scope}_filter_state=none")
        expect(set_cookie_header).to include("data_fix_swimmers_#{scope}_q=PersistSwimmer")
        expect(set_cookie_header).to include("data_fix_swimmers_#{scope}_swimmers_page=2")
        expect(set_cookie_header).to include("data_fix_swimmers_#{scope}_swimmers_per_page=50")
        expect(response.body).to include('PersistSwimmer051 Test')
        expect(response.body).not_to include('PersistSwimmer001 Test')

        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response).to be_successful
        expect(response.body).to include('PersistSwimmer051 Test')
        expect(response.body).not_to include('PersistSwimmer001 Test')
        expect(response.body).to include('value="PersistSwimmer"')
      end

      it 'filters swimmers by name' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1, filter_state: 'review', q: 'Beta')
        expect(response.body).to include('Beta Jane')
        expect(response.body).not_to include('Alpha John')
        expect(response.body).not_to include('Gamma Bob')
      end

      it 'flags duplicate badges and keeps them in review filter_state' do
        duplicate_team_ids = [team.id, FactoryBot.create(:team).id]
        duplicate_swimmer = {
          'key' => 'DELTA|LUCY|1989',
          'last_name' => 'Delta',
          'first_name' => 'Lucy',
          'year_of_birth' => 1989,
          'gender_type_code' => 'F',
          'complete_name' => 'Delta Lucy',
          'swimmer_id' => swimmer.id,
          'match_percentage' => 100.0,
          'fuzzy_matches' => [
            {
              'id' => swimmer.id,
              'display_label' => swimmer.complete_name,
              'badges' => [
                { 'team_id' => duplicate_team_ids[0], 'team_name' => 'Team One', 'season_id' => season.id, 'badge_id' => 111 },
                { 'team_id' => duplicate_team_ids[1], 'team_name' => 'Team Two', 'season_id' => season.id, 'badge_id' => 222 }
              ]
            }
          ]
        }

        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        data['swimmers'] << duplicate_swimmer
        pfm.write!(data:, meta: { 'generator' => 'test' })

        get review_swimmers_path(file_path: source_file, phase3_v2: 1, filter_state: 'review')

        expect(response).to be_successful
        expect(response.body).to include('Delta Lucy')
        expect(response.body).to include('DUPLICATE BADGES')
        expect(response.body).to include("duplicate badges found in season #{season.id}")
        expect(response.body).to include('bg-light-red')
      end

      it 'ignores q shorter than 3 characters' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1, q: 'Be')

        expect(response).to be_successful
        expect(response.body).to include('Alpha John')
        expect(response.body).to include('Beta Jane')
        expect(response.body).to include('Gamma Bob')
      end

      it 'displays phase metadata' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response.body).to include(I18n.t('data_fix.wizard.metadata', number: 3)) # Metadata header in collapsed card
      end

      it 'shows LegacyAutoComplete component for swimmer lookup' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response.body).to include('legacy-autocomplete') # LegacyAutoComplete component present
      end

      it 'displays fuzzy matches dropdown when matches exist' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response.body).to include(I18n.t('data_fix.wizard.swimmers.quick_match'))
        expect(response.body).to include('fuzzy_select')
      end

      it 'shows Add Swimmer button' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response.body).to include(I18n.t('data_fix.wizard.buttons.add_swimmer'))
      end

      it 'displays delete button for each swimmer' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response.body).to include('fa-trash') # Delete icon
      end

      it 'shows phase navigation' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
        expect(response.body).to include('Step 3') # Phase header
      end

      it 'shows retry warning and stores retry flag in metadata' do
        File.write(
          source_file,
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

        get review_swimmers_path(file_path: source_file, phase3_v2: 1)

        expect(response.body).to include(ERB::Util.html_escape(I18n.t('data_import.data_fix.msg.warning_retry_needed')))
        expect(PhaseFileManager.new(phase3_file).meta['retry_needed']).to be true
      end

      it 'adds phase2 conflict hint without rewriting selected IDs and shows sticky operator flash' do # rubocop:disable RSpec/ExampleLength
        selected_team = FactoryBot.create(:team)
        candidate_team = FactoryBot.create(:team)

        PhaseFileManager.new(phase2_file).write!(
          data: {
            'season_id' => season.id,
            'teams' => [{
              'key' => 'Team A',
              'name' => 'Team A',
              'editable_name' => 'Team A',
              'team_id' => selected_team.id,
              'fuzzy_matches' => []
            }],
            'team_affiliations' => [{
              'team_key' => 'Team A',
              'season_id' => season.id,
              'team_id' => selected_team.id,
              'team_affiliation_id' => nil
            }]
          },
          meta: { 'generator' => 'test' }
        )

        pfm3 = PhaseFileManager.new(phase3_file)
        phase3_data = pfm3.data
        phase3_data['badges'] = [{
          'swimmer_key' => 'BETA|JANE|1990',
          'team_key' => 'Team A',
          'team_id' => candidate_team.id,
          'season_id' => season.id
        }]
        pfm3.write!(data: phase3_data, meta: pfm3.meta)

        get review_swimmers_path(file_path: source_file, phase3_v2: 1)

        expect(response).to be_successful
        expect(response.body).to include(I18n.t('data_fix.flash.cross_phase_review', summary: '').split(':').first)
        expect(response.body).to include('flash-sticky')

        phase2_team = PhaseFileManager.new(phase2_file).data.fetch('teams').first
        expect(phase2_team['team_id']).to eq(selected_team.id)

        hint_match = Array(phase2_team['fuzzy_matches']).find { |m| m['id'] == candidate_team.id }
        expect(hint_match).to be_present
        expect(hint_match['from_phase3_conflict_hint']).to be(true)

        phase3_badge = PhaseFileManager.new(phase3_file).data.fetch('badges').first
        expect(phase3_badge['team_id']).to eq(candidate_team.id)
      end

      it 'uses LT4 working phase file when opened from LT2 source' do
        lt2_payload = {
          'layoutType' => 2,
          'name' => 'LT2 meeting',
          'sections' => [
            {
              'title' => '50 SL M25',
              'rows' => [
                { 'name' => 'Alpha John', 'year' => 1985, 'team' => 'Team A', 'timing' => '00:31.00' }
              ]
            }
          ]
        }
        File.write(source_file, JSON.pretty_generate(lt2_payload))

        lt4_source = source_file.sub('.json', '-lt4.json')
        File.write(lt4_source, JSON.pretty_generate({ 'layoutType' => 4, 'events' => [], 'swimmers' => {} }))

        lt4_phase3_file = lt4_source.sub('.json', '-phase3.json')
        lt4_phase3_data = {
          'season_id' => season.id,
          'swimmers' => [
            {
              'key' => 'ALPHA|JOHN|1985',
              'last_name' => 'Alpha',
              'first_name' => 'John',
              'year_of_birth' => 1985,
              'gender_type_code' => 'M',
              'complete_name' => 'Alpha John',
              'swimmer_id' => nil,
              'fuzzy_matches' => []
            }
          ],
          'badges' => []
        }
        PhaseFileManager.new(lt4_phase3_file).write!(
          data: lt4_phase3_data,
          meta: { 'generator' => 'test', 'source_path' => lt4_source }
        )

        get review_swimmers_path(file_path: source_file, phase3_v2: 1)

        expect(response).to be_successful
        expect(response.body).to include('Alpha John')
        expect(response.body).to include(CGI.escape(lt4_source))
      end

      describe 'Phase 3 without the phase3_v2 flag' do
        it 'renders the v2 review page (the phase3_v2 flag is optional)' do
          get review_swimmers_path(file_path: source_file)

          expect(response).to be_successful
          expect(response.body).to include('Step 3: Swimmers')
        end

        it 'resolves the canonical source path like the flagged request' do
          allow(DataFix::SourceResolver).to receive(:new).and_call_original

          get review_swimmers_path(file_path: source_file)

          expect(response).to be_successful
          expect(DataFix::SourceResolver).to have_received(:new).at_least(:once)
        end
      end
    end

    describe 'PATCH /data_fix/update_phase3_swimmer' do
      before(:each) do
        phase3_data = {
          'season_id' => season.id,
          'swimmers' => [
            { 'key' => 'DOE|JOHN|1985', 'last_name' => 'Doe', 'first_name' => 'John',
              'year_of_birth' => 1985, 'gender_type_code' => 'M', 'complete_name' => 'Doe John',
              'swimmer_id' => nil, 'fuzzy_matches' => [] }
          ]
        }
        pfm = PhaseFileManager.new(phase3_file)
        pfm.write!(data: phase3_data, meta: { 'generator' => 'test' })
      end

      it 'updates swimmer attributes successfully' do
        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key: 'DOE|JOHN|1985',
                        swimmer: { complete_name: 'Smith John', first_name: 'John', last_name: 'Smith',
                                   year_of_birth: 1986, gender_type_code: 'M' } }

        expect(response).to redirect_to(review_swimmers_path(file_path: source_file, phase3_v2: 1))
        expect(flash[:notice]).to be_present

        # Verify data was updated
        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        expect(data['swimmers'][0]['complete_name']).to eq('Smith John')
        expect(data['swimmers'][0]['last_name']).to eq('Smith')
        expect(data['swimmers'][0]['year_of_birth']).to eq(1986)
      end

      it 'updates swimmer_id when provided' do
        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key: 'DOE|JOHN|1985',
                        swimmer: { id: swimmer.id, complete_name: swimmer.complete_name } }

        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        expect(data['swimmers'][0]['swimmer_id']).to eq(swimmer.id)
      end

      it 'resolves badge_id when swimmer and team links are coherent' do
        existing_badge = FactoryBot.create(:badge, season: season, swimmer: swimmer, team: team)

        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        data['badges'] = [{
          'swimmer_key' => 'DOE|JOHN|1985',
          'team_key' => team.editable_name,
          'team_id' => team.id,
          'swimmer_id' => nil,
          'badge_id' => nil
        }]
        pfm.write!(data: data, meta: pfm.meta)

        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key: 'DOE|JOHN|1985',
                        swimmer: { id: swimmer.id, complete_name: swimmer.complete_name } }

        pfm = PhaseFileManager.new(phase3_file)
        badge_row = pfm.data.fetch('badges').find { |b| b['swimmer_key'] == 'DOE|JOHN|1985' }
        expect(badge_row['swimmer_id']).to eq(swimmer.id)
        expect(badge_row['badge_id']).to eq(existing_badge.id)
      end

      context 'with a new swimmer printed without a gender (no category yet)' do
        let(:phase1_file) { source_file.sub('.json', '-phase1.json') }

        before(:each) do
          PhaseFileManager.new(phase1_file).write!(data: { 'header_date' => '2025-11-08' }, meta: { 'generator' => 'test' })
          pfm = PhaseFileManager.new(phase3_file)
          data = pfm.data
          data['swimmers'][0].merge!('gender_type_code' => nil, 'category_type_id' => nil, 'category_type_code' => nil)
          data['badges'] = [{ 'swimmer_key' => 'DOE|JOHN|1985', 'team_key' => team.editable_name, 'team_id' => team.id,
                              'swimmer_id' => nil, 'badge_id' => nil, 'category_type_id' => nil, 'category_type_code' => nil }]
          pfm.write!(data: data, meta: pfm.meta)
          allow(Import::CategoryComputer).to receive(:compute_category).and_return([4321, 'M40'])
        end

        it 'assigns the category to the swimmer and to its badge once the gender is set' do
          patch update_phase3_swimmer_path,
                params: { file_path: source_file, swimmer_key: 'DOE|JOHN|1985', swimmer: { gender_type_code: 'M' } }

          data = PhaseFileManager.new(phase3_file).data
          expect(Import::CategoryComputer).to have_received(:compute_category)
            .with(hash_including(year_of_birth: 1985, gender_code: 'M', meeting_date: '2025-11-08'))
          expect(data['swimmers'][0]).to include('gender_type_code' => 'M', 'category_type_id' => 4321, 'category_type_code' => 'M40')
          expect(data['badges'][0]).to include('category_type_id' => 4321, 'category_type_code' => 'M40')
          expect(DataFix::ReviewRules.incomplete_new_swimmer?(data['swimmers'][0])).to be(false)
        end

        it 'leaves the category empty while the gender is still missing' do
          patch update_phase3_swimmer_path,
                params: { file_path: source_file, swimmer_key: 'DOE|JOHN|1985', swimmer: { complete_name: 'Doe John' } }

          expect(Import::CategoryComputer).not_to have_received(:compute_category)
          expect(PhaseFileManager.new(phase3_file).data['swimmers'][0]['category_type_id']).to be_nil
        end

        # The save restamps a built Step 5 after the swimmer cascade, which carries ids, keys and badges only: the gender
        # and the category decide the program of the swimmer's results, so Step 5 is left stale, to be rebuilt.
        context 'with Step 5 already built' do
          let(:pipeline) { DataFix::Pipeline.for(source_file, progress: Import::Progress::Null.new) }

          before(:each) do
            PhaseFileManager.new(source_file.sub('.json', '-phase5.json')).write_payload!('name' => 'phase5', 'programs' => [])
            pipeline.send(:stamp_built!, 5)
          end

          it 'leaves Step 5 stale once the gender is set (the results change program)' do
            patch update_phase3_swimmer_path,
                  params: { file_path: source_file, swimmer_key: 'DOE|JOHN|1985', swimmer: { gender_type_code: 'M' } }

            expect(pipeline.reload!.stale?(5)).to contain_exactly(include('key' => 'p3_programs', 'upstream' => 3))
          end

          it 'keeps Step 5 fresh when the save changes neither the gender nor the category' do
            patch update_phase3_swimmer_path,
                  params: { file_path: source_file, swimmer_key: 'DOE|JOHN|1985', swimmer: { complete_name: 'Doe John' } }

            expect(pipeline.reload!.stale?(5)).to be_empty
          end
        end
      end

      it 'keeps a category already assigned when the year of birth is not edited' do
        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        data['swimmers'][0].merge!('category_type_id' => 99, 'category_type_code' => 'M35')
        pfm.write!(data: data, meta: pfm.meta)
        allow(Import::CategoryComputer).to receive(:compute_category).and_return([4321, 'M40'])

        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key: 'DOE|JOHN|1985', swimmer: { complete_name: 'Doe Johnny', year_of_birth: 1985 } }

        expect(Import::CategoryComputer).not_to have_received(:compute_category)
        expect(PhaseFileManager.new(phase3_file).data['swimmers'][0]).to include('category_type_id' => 99, 'category_type_code' => 'M35')
      end

      it 'clears stale badge_id when swimmer_id is cleared' do
        stale_badge = FactoryBot.create(:badge, season: season, team: team)

        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        data['swimmers'][0]['swimmer_id'] = swimmer.id
        data['badges'] = [{
          'swimmer_key' => 'DOE|JOHN|1985',
          'team_key' => team.editable_name,
          'team_id' => team.id,
          'swimmer_id' => swimmer.id,
          'badge_id' => stale_badge.id
        }]
        pfm.write!(data: data, meta: pfm.meta)

        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key: 'DOE|JOHN|1985',
                        swimmer: { id: '', complete_name: 'Doe John' } }

        pfm = PhaseFileManager.new(phase3_file)
        updated_swimmer = pfm.data.fetch('swimmers').find { |s| s['key'] == 'DOE|JOHN|1985' }
        badge_row = pfm.data.fetch('badges').find { |b| b['swimmer_key'] == 'DOE|JOHN|1985' }
        expect(updated_swimmer['swimmer_id']).to be_nil
        expect(badge_row['swimmer_id']).to be_nil
        expect(badge_row['badge_id']).to be_nil
      end

      it 'clears badge_id when swimmer is set but no coherent badge exists' do
        stale_badge = FactoryBot.create(:badge, season: season, team: team)

        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        data['badges'] = [{
          'swimmer_key' => 'DOE|JOHN|1985',
          'team_key' => team.editable_name,
          'team_id' => team.id,
          'swimmer_id' => nil,
          'badge_id' => stale_badge.id
        }]
        pfm.write!(data: data, meta: pfm.meta)

        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key: 'DOE|JOHN|1985',
                        swimmer: { id: swimmer.id, complete_name: swimmer.complete_name } }

        pfm = PhaseFileManager.new(phase3_file)
        badge_row = pfm.data.fetch('badges').find { |b| b['swimmer_key'] == 'DOE|JOHN|1985' }
        expect(badge_row['swimmer_id']).to eq(swimmer.id)
        expect(badge_row['badge_id']).to be_nil
      end

      it 'returns error for invalid swimmer key' do
        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key: 'UNKNOWN|KEY|999',
                        swimmer: { complete_name: 'Test' } }

        expect(response).to redirect_to(review_swimmers_path(file_path: source_file, phase3_v2: 1))
        expect(flash[:warning]).to include(I18n.t('data_import.data_fix.swimmer_not_found', key: 'UNKNOWN|KEY|999'))
      end

      it 'returns error for missing file_path' do
        patch update_phase3_swimmer_path,
              params: { swimmer_index: 0, swimmer: { complete_name: 'Test' } }

        expect(response).to redirect_to(sources_results_path)
        expect(flash[:warning]).to be_present
      end

      it 'updates metadata timestamp' do
        original_time = Time.now.utc - 1.hour
        pfm = PhaseFileManager.new(phase3_file)
        pfm.write!(data: pfm.data, meta: { 'generated_at' => original_time.iso8601 })

        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key: 'DOE|JOHN|1985',
                        swimmer: { complete_name: 'Updated' } }

        pfm = PhaseFileManager.new(phase3_file)
        meta = pfm.meta
        updated_time = Time.zone.parse(meta['generated_at'])
        expect(updated_time).to be > original_time
      end

      it 'cascades swimmer update to phase5 data_import rows with canonical key and lap links' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
        db_swimmer = FactoryBot.create(:swimmer)
        db_team = FactoryBot.create(:team)
        db_badge = FactoryBot.create(:badge, season: season, swimmer: db_swimmer, team: db_team)

        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        data['swimmers'] = [{
          'key' => 'M|DOE|JOHN|1985',
          'last_name' => 'Doe',
          'first_name' => 'John',
          'year_of_birth' => 1985,
          'gender_type_code' => 'M',
          'complete_name' => 'Doe John',
          'swimmer_id' => nil,
          'fuzzy_matches' => []
        }]
        data['badges'] = [{
          'swimmer_key' => 'M|DOE|JOHN|1985',
          'team_key' => db_team.editable_name,
          'season_id' => season.id,
          'team_id' => db_team.id,
          'swimmer_id' => db_swimmer.id,
          'badge_id' => db_badge.id
        }]
        pfm.write!(data: data, meta: pfm.meta)

        mir = GogglesDb::DataImportMeetingIndividualResult.create!(
          import_key: '1-100SL-M25-M/DOE|JOHN|1985',
          meeting_program_key: '1-100SL-M25-M',
          phase_file_path: source_file,
          swimmer_id: nil,
          swimmer_key: 'DOE|JOHN|1985',
          team_id: db_team.id,
          team_key: db_team.editable_name,
          badge_id: nil
        )
        lap = GogglesDb::DataImportLap.create!(
          import_key: '1-100SL-M25-M/DOE|JOHN|1985-50',
          parent_import_key: mir.import_key,
          meeting_individual_result_key: mir.import_key,
          phase_file_path: source_file,
          length_in_meters: 50
        )
        mrr = GogglesDb::DataImportMeetingRelayResult.create!(
          import_key: '1-S4X50SL-M120-M/Relay Team/02:00.00',
          meeting_program_key: '1-S4X50SL-M120-M',
          phase_file_path: source_file,
          team_id: db_team.id,
          team_key: db_team.editable_name
        )
        mrs = GogglesDb::DataImportMeetingRelaySwimmer.create!(
          import_key: "#{mrr.import_key}-swimmer1",
          parent_import_key: mrr.import_key,
          phase_file_path: source_file,
          swimmer_id: nil,
          swimmer_key: 'DOE|JOHN|1985',
          badge_id: nil,
          relay_order: 1
        )

        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key: 'M|DOE|JOHN|1985',
                        swimmer: { id: db_swimmer.id, complete_name: db_swimmer.complete_name } }

        mir.reload
        lap.reload
        mrs.reload

        expect(mir.swimmer_id).to eq(db_swimmer.id)
        expect(mir.badge_id).to eq(db_badge.id)
        expect(mir.swimmer_key).to eq('M|DOE|JOHN|1985')
        expect(mir.import_key).to eq('1-100SL-M25-M/M|DOE|JOHN|1985')
        expect(lap.parent_import_key).to eq(mir.import_key)
        expect(lap.meeting_individual_result_key).to eq(mir.import_key)
        expect(mrs.swimmer_id).to eq(db_swimmer.id)
        expect(mrs.badge_id).to eq(db_badge.id)
        expect(mrs.swimmer_key).to eq('M|DOE|JOHN|1985')
      end

      # Meeting 20158: twins both bound to the existing twin's id; saving the other twin as new must not move the
      # existing twin's staged results to it.
      it "keeps another swimmer's staged results when both Phase 3 keys held the same swimmer id" do
        db_swimmer = FactoryBot.create(:swimmer)
        andrea_key = 'M|DODARO|ANDREA|2002|asd Anzianotti Nuoto'
        matteo_key = 'M|DODARO|MATTEO|2002|asd Anzianotti Nuoto'
        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        data['swimmers'] = [andrea_key, matteo_key].map do |key|
          _gender, last, first, year = key.split('|')
          { 'key' => key, 'last_name' => last, 'first_name' => first, 'year_of_birth' => year.to_i, 'gender_type_code' => 'M',
            'complete_name' => "#{last} #{first}", 'swimmer_id' => db_swimmer.id, 'fuzzy_matches' => [] }
        end
        data['swimmers'].last['shared_id_released'] = andrea_key # (the card's flag, cleared by the save)
        pfm.write!(data: data, meta: pfm.meta)
        rows = { andrea_key => nil, matteo_key => nil }.to_h do |key, _|
          [key, GogglesDb::DataImportMeetingIndividualResult.create!(import_key: "1-50SL-M25-M/#{key}", meeting_program_key: '1-50SL-M25-M',
                                                                     phase_file_path: source_file, swimmer_id: db_swimmer.id, swimmer_key: key)]
        end

        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key: matteo_key,
                        swimmer: { id: '', complete_name: 'DODARO MATTEO', last_name: 'DODARO', first_name: 'MATTEO',
                                   year_of_birth: 2002, gender_type_code: 'M' } }

        expect(rows[matteo_key].reload.swimmer_id).to be_nil
        expect(PhaseFileManager.new(phase3_file).data['swimmers'].find { |row| row['key'] == matteo_key }).not_to have_key('shared_id_released')
        andrea_row = rows[andrea_key].reload
        expect([andrea_row.swimmer_key, andrea_row.swimmer_id, andrea_row.import_key]).to eq([andrea_key, db_swimmer.id, "1-50SL-M25-M/#{andrea_key}"])
      end

      it 'does not cross-match badges when two swimmers share name+YOB on different teams' do
        team_a = FactoryBot.create(:team, editable_name: 'Asd Caserta Nuoto')
        team_b = FactoryBot.create(:team, editable_name: 'Swimprove ssd')
        swimmer_a = FactoryBot.create(:swimmer)
        swimmer_b = FactoryBot.create(:swimmer)
        badge_a = FactoryBot.create(:badge, season: season, swimmer: swimmer_a, team: team_a)

        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        data['swimmers'] = [
          { 'key' => "M|ROSSI|Marco|1998|#{team_a.editable_name}", 'last_name' => 'Rossi', 'first_name' => 'Marco',
            'year_of_birth' => 1998, 'gender_type_code' => 'M', 'complete_name' => 'Rossi Marco',
            'swimmer_id' => swimmer_a.id, 'fuzzy_matches' => [] },
          { 'key' => "|ROSSI|Marco|1998|#{team_b.editable_name}", 'last_name' => 'Rossi', 'first_name' => 'Marco',
            'year_of_birth' => 1998, 'gender_type_code' => nil, 'complete_name' => 'Rossi Marco',
            'swimmer_id' => nil, 'fuzzy_matches' => [] }
        ]
        data['badges'] = [
          { 'swimmer_key' => "M|ROSSI|Marco|1998|#{team_a.editable_name}", 'team_key' => team_a.editable_name,
            'team_id' => team_a.id, 'season_id' => season.id, 'swimmer_id' => swimmer_a.id, 'badge_id' => badge_a.id },
          { 'swimmer_key' => "|ROSSI|Marco|1998|#{team_b.editable_name}", 'team_key' => team_b.editable_name,
            'team_id' => team_b.id, 'season_id' => season.id, 'swimmer_id' => nil, 'badge_id' => nil }
        ]
        pfm.write!(data: data, meta: pfm.meta)

        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key: "|ROSSI|Marco|1998|#{team_b.editable_name}",
                        swimmer: { id: swimmer_b.id, complete_name: swimmer_b.complete_name } }

        pfm = PhaseFileManager.new(phase3_file)
        badges = pfm.data.fetch('badges')
        badge_a_row = badges.find { |b| b['team_key'] == team_a.editable_name }
        badge_b_row = badges.find { |b| b['team_key'] == team_b.editable_name }

        # Badge A (team_a) must be untouched — no cross-team overwrite
        expect(badge_a_row['swimmer_id']).to eq(swimmer_a.id)
        expect(badge_a_row['swimmer_key']).to eq("M|ROSSI|Marco|1998|#{team_a.editable_name}")
        expect(badge_a_row['badge_id']).to eq(badge_a.id)

        # Badge B (team_b) should be updated with the new swimmer_id
        expect(badge_b_row['swimmer_id']).to eq(swimmer_b.id)
        expect(badge_b_row['swimmer_key']).to eq("|ROSSI|Marco|1998|#{team_b.editable_name}")
      end
    end

    # The badge team change of meeting 20144 (DataFix::BadgeTeamChange): the swimmer already holds a badge of the
    # import season on another team; Step 3 flags the swimmer (even when confirmed) and stores the operator's choice.
    describe 'badge team change' do
      let(:tc_season) do
        FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_UISP_ID, begin_date: Date.current - 2.years,
                                   end_date: Date.current - 1.year)
      end
      let(:category) { FactoryBot.create(:category_type, season: tc_season, code: 'M30', age_begin: 30, age_end: 34) }
      let(:meeting) { FactoryBot.create(:meeting, season: tc_season) }
      let(:old_team) { FactoryBot.create(:team, name: 'Vita ssd', editable_name: 'Vita ssd') }
      let(:old_badge) do
        FactoryBot.create(:badge, swimmer:, season: tc_season, category_type: category, team: old_team,
                                  team_affiliation: FactoryBot.create(:team_affiliation, team: old_team, season: tc_season))
      end
      let(:phase1_file) { source_file.sub('.json', '-phase1.json') }
      let(:swimmer_key) { "M|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|Ita 12001 ssd" }
      let(:badge_entry) do
        { 'swimmer_key' => swimmer_key, 'team_key' => 'Ita 12001 ssd', 'season_id' => tc_season.id, 'swimmer_id' => swimmer.id,
          'team_id' => nil, 'category_type_code' => 'M30', 'badge_id' => nil }
      end
      let(:stream_headers) { { 'Accept' => 'text/vnd.turbo-stream.html, text/html, application/xhtml+xml' } }
      let(:card_frame_id) { "swimmer-card-k-#{Digest::SHA1.hexdigest(swimmer_key)[0, 10]}" }

      before(:each) do
        2.times { health_add_mir(meeting, badge: old_badge) }
        PhaseFileManager.new(phase1_file).write!(data: { 'id' => meeting.id, 'season_id' => tc_season.id }, meta: { 'generator' => 'test' })
        PhaseFileManager.new(phase2_file).write!(
          data: { 'season_id' => tc_season.id,
                  'teams' => [{ 'key' => 'Ita 12001 ssd', 'name' => 'ITA 12001 SSD', 'editable_name' => 'Ita 12001 ssd', 'team_id' => nil }] },
          meta: { 'generator' => 'test' }
        )
        PhaseFileManager.new(phase3_file).write!(
          data: { 'season_id' => tc_season.id, 'badges' => [badge_entry],
                  'swimmers' => [{ 'key' => swimmer_key, 'last_name' => swimmer.last_name, 'first_name' => swimmer.first_name,
                                   'year_of_birth' => swimmer.year_of_birth, 'gender_type_code' => 'M', 'complete_name' => swimmer.complete_name,
                                   'swimmer_id' => swimmer.id, 'match_percentage' => 100.0, 'confirmed' => true, 'category_type_id' => category.id,
                                   'fuzzy_matches' => [{ 'id' => swimmer.id, 'display_label' => swimmer.complete_name, 'percentage' => 100.0 }] }] },
          meta: { 'generator' => 'test' }
        )
      end

      def phase3_badge = PhaseFileManager.new(phase3_file).data['badges'].first
      def phase3_edit_actions = Array(PhaseFileManager.new(phase3_file).meta.dig('operator_edit', 'actions'))

      def save_choice(action, from_badge_id: old_badge.id, headers: {})
        patch update_phase3_badge_team_change_path,
              params: { file_path: source_file, swimmer_key:, team_key: 'Ita 12001 ssd', card_index: 0,
                        team_change_action: action, from_badge_id: }, headers:
      end

      # (Turbo stream bodies: parsed as plain HTML, so that the <template> contents can be queried)
      def stream_doc = Nokogiri::HTML4(response.body) # rubocop:disable Rails/ResponseParsedBody

      it 'flags the confirmed swimmer in the review filter: red card, pill, panel with move preselected, sticky warning' do # rubocop:disable RSpec/MultipleExpectations
        get review_swimmers_path(file_path: source_file, phase3_v2: 1, filter_state: 'review')

        expect(response).to be_successful
        page = response.parsed_body
        card = page.at_css('#swimmer-card-0')
        expect(card['class']).to include('bg-light-red')
        expect(card['data-issue']).to be_present
        expect(card.text).to include(I18n.t('data_fix.wizard.badges.team_change'))
        panel = card.at_css('.data-fix-badge-team-change')
        expect(panel.text).to include("##{old_badge.id}", 'Vita ssd', 'M30', 'Ita 12001 ssd',
                                      I18n.t('data_fix.wizard.swimmers.team_change.meeting_results', count: 2))
        expect(panel.at_css('input[type=radio][name=badge_team_change_action][value=move][checked]')).to be_present
        expect(panel.at_css('input[type=radio][name=badge_team_change_action][value=move][disabled]')).to be_nil
        expect(panel.at_css("input[type=hidden][name=badge_team_change_from_badge_id][value='#{old_badge.id}']")).to be_present
        expect(panel.at_css("button[formaction='#{update_phase3_badge_team_change_path}']")).to be_present
        expect(page.text).to include(I18n.t('data_fix.flash.badge_team_changes', count: 1, pending: 1, moves: 1, creates: 0))
      end

      it 'disables the move and explains why when the old badge is used elsewhere' do
        FactoryBot.create(:meeting_entry, badge: old_badge)
        get review_swimmers_path(file_path: source_file, phase3_v2: 1)

        panel = response.parsed_body.at_css('.data-fix-badge-team-change')
        expect(panel.at_css('input[type=radio][value=move][disabled]')).to be_present
        expect(panel.at_css('input[type=radio][value=create][checked]')).to be_present
        expect(panel.text).to include(I18n.t('data_fix.wizard.swimmers.team_change.used_elsewhere', list: 'Meeting entries: 1'))
      end

      it 'stores the choice (HTML), records the edit and resolves the review without confirming anything else' do
        save_choice('create')

        expect(response).to redirect_to(review_swimmers_path(file_path: source_file, phase3_v2: 1))
        expect(flash[:notice]).to eq(I18n.t('data_fix.flash.badge_team_change_saved'))
        expect(phase3_badge['team_change_choice']).to include('action' => 'create', 'from_badge_id' => old_badge.id, 'from_team_id' => old_team.id,
                                                              'candidate_badge_ids' => [old_badge.id], 'to_team_key' => 'Ita 12001 ssd',
                                                              'user_id' => admin_user.id)
        expect(phase3_badge['badge_id']).to be_nil
        expect(phase3_edit_actions).to eq(['update_badge_team_change'])

        get review_swimmers_path(file_path: source_file, phase3_v2: 1, filter_state: 'review')
        expect(response.parsed_body.at_css('#swimmer-card-0')).to be_nil
      end

      it 'stores the choice (Turbo), replacing the card, the stepper and the toasts' do
        save_choice('move', headers: stream_headers)

        expect(response.media_type).to eq('text/vnd.turbo-stream.html')
        streams = stream_doc.css('turbo-stream')
        expect(streams.pluck('target')).to include(card_frame_id, 'data-fix-stepper', 'flash-messages-container')
        card = streams.find { |node| node['target'] == card_frame_id }
        expect(card.at_css('#swimmer-card-0')['class']).not_to include('bg-light-red')
        expect(card.text).to include(I18n.t('data_fix.wizard.swimmers.team_change.resolved_move'))
        expect(stream_doc.at_css('turbo-stream[target="flash-messages-container"]').text).to include(I18n.t('data_fix.flash.badge_team_change_saved'))
        expect(phase3_badge['team_change_choice']['action']).to eq('move')
        expect(phase3_edit_actions).to eq(['update_badge_team_change'])
      end

      it 'writes nothing when the situation changed meanwhile (other old badge), with a warning' do
        before_html = File.binread(phase3_file)
        save_choice('create', from_badge_id: old_badge.id + 1)
        expect(flash[:warning]).to eq(I18n.t('data_fix.flash.badge_team_change_stale'))
        expect(File.binread(phase3_file)).to eq(before_html)

        save_choice('create', from_badge_id: old_badge.id + 1, headers: stream_headers)
        expect(response).to have_http_status(:conflict)
        expect(stream_doc.at_css('turbo-stream[target="flash-messages-container"]').text).to include(I18n.t('data_fix.flash.badge_team_change_stale'))
        expect(File.binread(phase3_file)).to eq(before_html)
        expect(phase3_edit_actions).to be_empty
      end

      it 'refuses a move of a badge that can no longer move, writing nothing' do
        FactoryBot.create(:meeting_relay_swimmer, badge: old_badge)
        before_html = File.binread(phase3_file)
        save_choice('move')
        expect(flash[:warning]).to eq(I18n.t('data_fix.flash.badge_team_change_not_movable'))
        expect(File.binread(phase3_file)).to eq(before_html)
        expect(phase3_edit_actions).to be_empty
      end

      it 'is refused while the source is being built (lease)' do
        Ops::PipelineSource.for_path!(source_file).acquire_lease!('job:abc', ttl: 10.minutes)
        before_html = File.binread(phase3_file)
        save_choice('create', headers: stream_headers)
        expect(response).to have_http_status(:conflict)
        expect(stream_doc.text).to include(I18n.t('pipeline_automation.review.edit_refused'))
        expect(File.binread(phase3_file)).to eq(before_html)
      end

      it "stores the choice carried by the card's own save" do
        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key:, swimmer: { id: swimmer.id, complete_name: swimmer.complete_name },
                        badge_team_change_action: 'create', badge_team_change_from_badge_id: old_badge.id,
                        badge_team_change_team_key: 'Ita 12001 ssd' }

        expect(flash[:notice]).to be_present
        expect(phase3_badge['team_change_choice']['action']).to eq('create')
        expect(phase3_edit_actions).to eq(['update_phase3_swimmer'])
      end

      it 'keeps the stored choice through the badge re-resolution of a card save' do
        save_choice('create')
        choice = phase3_badge['team_change_choice']

        patch update_phase3_swimmer_path,
              params: { file_path: source_file, swimmer_key:, swimmer: { id: swimmer.id, complete_name: 'Renamed Swimmer' } }

        expect(phase3_badge['team_change_choice']).to eq(choice)
        expect(phase3_badge['badge_id']).to be_nil
        expect(PhaseFileManager.new(phase3_file).data['swimmers'].first['complete_name']).to eq('Renamed Swimmer')
      end
    end

    describe 'POST /data_fix/add_swimmer' do
      before(:each) do
        phase3_data = {
          'season_id' => season.id,
          'swimmers' => [
            { 'key' => 'EXISTING|SWIMMER|1985', 'last_name' => 'Existing', 'first_name' => 'Swimmer',
              'year_of_birth' => 1985, 'gender_type_code' => 'M', 'complete_name' => 'Existing Swimmer',
              'swimmer_id' => nil, 'fuzzy_matches' => [] }
          ]
        }
        pfm = PhaseFileManager.new(phase3_file)
        pfm.write!(data: phase3_data, meta: { 'generator' => 'test' })
      end

      it 'adds a new blank swimmer successfully' do
        post data_fix_add_swimmer_path, params: { file_path: source_file }

        expect(response).to redirect_to(review_swimmers_path(file_path: source_file, phase3_v2: 1))
        expect(flash[:notice]).to eq(I18n.t('data_fix.flash.swimmer_added'))

        # Verify swimmer was added
        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        expect(data['swimmers'].size).to eq(2)
        new_swimmer = data['swimmers'].last
        expect(new_swimmer['last_name']).to eq('NEW')
        expect(new_swimmer['first_name']).to eq('SWIMMER')
        expect(new_swimmer['complete_name']).to include('NEW SWIMMER')
        expect(new_swimmer['swimmer_id']).to be_nil
      end

      it 'creates unique keys for multiple new swimmers' do
        post data_fix_add_swimmer_path, params: { file_path: source_file }
        post data_fix_add_swimmer_path, params: { file_path: source_file }

        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        expect(data['swimmers'].size).to eq(3)
        expect(data['swimmers'][1]['key']).to include('NEW|SWIMMER|2')
        expect(data['swimmers'][2]['key']).to include('NEW|SWIMMER|3')
      end

      it 'sets default values for new swimmer' do
        post data_fix_add_swimmer_path, params: { file_path: source_file }

        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        new_swimmer = data['swimmers'].last
        expect(new_swimmer['gender_type_code']).to eq('M')
        expect(new_swimmer['year_of_birth']).to be > 1900
        expect(new_swimmer['fuzzy_matches']).to eq([])
      end

      it 'returns error for missing file_path' do
        post data_fix_add_swimmer_path

        expect(response).to redirect_to(sources_results_path)
        expect(flash[:warning]).to be_present
      end

      it 'updates metadata timestamp' do
        post data_fix_add_swimmer_path, params: { file_path: source_file }

        pfm = PhaseFileManager.new(phase3_file)
        meta = pfm.meta
        expect(meta['generated_at']).to be_present
      end
    end

    describe 'DELETE /data_fix/delete_swimmer' do
      before(:each) do
        phase3_data = {
          'season_id' => season.id,
          'swimmers' => [
            { 'key' => 'ALPHA|JOHN|1985', 'last_name' => 'Alpha', 'first_name' => 'John',
              'year_of_birth' => 1985, 'gender_type_code' => 'M', 'complete_name' => 'Alpha John',
              'swimmer_id' => nil, 'fuzzy_matches' => [] },
            { 'key' => 'BETA|JANE|1990', 'last_name' => 'Beta', 'first_name' => 'Jane',
              'year_of_birth' => 1990, 'gender_type_code' => 'F', 'complete_name' => 'Beta Jane',
              'swimmer_id' => swimmer.id, 'fuzzy_matches' => [] }
          ]
        }
        pfm = PhaseFileManager.new(phase3_file)
        pfm.write!(data: phase3_data, meta: { 'generator' => 'test' })
      end

      it 'deletes swimmer successfully' do
        delete data_fix_delete_swimmer_path, params: { file_path: source_file, swimmer_key: 'ALPHA|JOHN|1985' }

        expect(response).to redirect_to(review_swimmers_path(file_path: source_file, phase3_v2: 1))
        expect(flash[:notice]).to be_present

        # Verify swimmer was deleted
        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        expect(data['swimmers'].size).to eq(1)
        expect(data['swimmers'][0]['complete_name']).to eq('Beta Jane')
      end

      it 'returns error for invalid swimmer key' do
        delete data_fix_delete_swimmer_path, params: { file_path: source_file, swimmer_key: 'UNKNOWN|KEY|999' }

        expect(response).to redirect_to(review_swimmers_path(file_path: source_file, phase3_v2: 1))
        expect(flash[:warning]).to include(I18n.t('data_import.data_fix.swimmer_not_found', key: 'UNKNOWN|KEY|999'))
      end

      it 'returns error for missing file_path' do
        delete data_fix_delete_swimmer_path, params: { swimmer_index: 0 }

        expect(response).to redirect_to(sources_results_path)
        expect(flash[:warning]).to be_present
      end

      it 'updates metadata timestamp' do
        delete data_fix_delete_swimmer_path, params: { file_path: source_file, swimmer_key: 'ALPHA|JOHN|1985' }

        pfm = PhaseFileManager.new(phase3_file)
        meta = pfm.meta
        expect(meta['generated_at']).to be_present
      end
    end

    describe 'Relay enrichment workflow' do
      let(:relay_payload) do
        {
          'layoutType' => 4,
          'sections' => [
            {
              'title' => '4x50 Mixed Medley',
              'fin_sigla_categoria' => 'M200',
              'rows' => [
                {
                  'relay' => true,
                  'team' => 'Sharks Masters',
                  'swimmer1' => 'Alpha John',
                  'laps' => []
                }
              ]
            }
          ]
        }
      end

      let(:incomplete_swimmer) do
        {
          'key' => 'ALPHA|JOHN|0',
          'last_name' => 'Alpha',
          'first_name' => 'John',
          'complete_name' => 'Alpha John',
          'year_of_birth' => 0,
          'gender_type_code' => nil,
          'swimmer_id' => nil,
          'fuzzy_matches' => []
        }
      end

      let(:aux_phase3_file) { File.join(temp_dir, 'auxiliary-phase3.json') }

      it 'renders relay enrichment panel when incomplete relay swimmers are detected' do
        File.write(source_file, JSON.pretty_generate(relay_payload))

        PhaseFileManager.new(phase3_file).write!(
          data: { 'swimmers' => [incomplete_swimmer], 'badges' => [] },
          meta: { 'generator' => 'test' }
        )

        get review_swimmers_path(file_path: source_file, phase3_v2: 1)

        expect(response).to be_successful
        expect(response.body).to include('Phase 3: Missing Swimmer Data')
        expect(response.body).to include('Alpha John')
        # Without auxiliary files, shows warning instead of button
        expect(response.body).to include(I18n.t('data_import.relay_enrichment.no_auxiliary_files'))
      end

      it 'passes the Phase 1 header date to the relay enrichment detector' do
        File.write(source_file, JSON.pretty_generate(relay_payload))
        PhaseFileManager.new(source_file.sub('.json', '-phase1.json')).write!(
          data: { 'name' => 'Test meeting', 'header_date' => '2025-03-01' },
          meta: { 'generator' => 'test' }
        )
        PhaseFileManager.new(phase3_file).write!(
          data: { 'swimmers' => [incomplete_swimmer], 'badges' => [] },
          meta: { 'generator' => 'test' }
        )

        expect(Phase3::RelayEnrichmentDetector).to receive(:new)
          .with(hash_including(meeting_date: '2025-03-01')).and_call_original

        get review_swimmers_path(file_path: source_file, phase3_v2: 1)

        expect(response).to be_successful
      end

      it 'does not render relay enrichment panel when no relay issues are found' do
        complete_payload = JSON.parse(relay_payload.to_json)
        complete_payload['sections'][0]['rows'][0]['year_of_birth1'] = 1985
        complete_payload['sections'][0]['rows'][0]['gender_type1'] = 'M'
        File.write(source_file, JSON.pretty_generate(complete_payload))

        complete_swimmer = incomplete_swimmer.merge(
          'key' => 'ALPHA|JOHN|1985',
          'year_of_birth' => 1985,
          'gender_type_code' => 'M',
          'swimmer_id' => swimmer.id
        )

        PhaseFileManager.new(phase3_file).write!(
          data: { 'swimmers' => [complete_swimmer], 'badges' => [] },
          meta: { 'generator' => 'test' }
        )

        get review_swimmers_path(file_path: source_file, phase3_v2: 1)

        expect(response.body).not_to include('Phase 3: Missing Swimmer Data')
      end

      it 'merges swimmers and badges from auxiliary phase3 files' do # rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength
        File.write(source_file, JSON.pretty_generate(relay_payload))

        main_data = {
          'swimmers' => [incomplete_swimmer],
          'badges' => [],
          'meeting_event' => [{ 'existing' => 'value' }],
          'meeting_program' => [{ 'existing' => 'value' }],
          'meeting_individual_result' => [{ 'existing' => 'value' }],
          'meeting_relay_result' => [{ 'existing' => 'value' }]
        }
        PhaseFileManager.new(phase3_file).write!(data: main_data, meta: { 'generator' => 'test' })

        aux_data = {
          'swimmers' => [
            incomplete_swimmer.merge(
              'year_of_birth' => 1980,
              'gender_type_code' => 'M',
              'swimmer_id' => swimmer.id,
              'fuzzy_matches' => [{ 'id' => swimmer.id, 'label' => swimmer.complete_name }]
            )
          ],
          'badges' => [
            { 'swimmer_key' => 'ALPHA|JOHN|0', 'team_key' => 'Sharks Masters', 'season_id' => season.id }
          ]
        }
        PhaseFileManager.new(aux_phase3_file).write!(data: aux_data, meta: { 'generator' => 'auxiliary' })

        post merge_phase3_swimmers_path,
             params: { file_path: source_file, auxiliary_paths: [aux_phase3_file] }

        expect(response).to redirect_to(review_swimmers_path(file_path: source_file, phase3_v2: 1))
        expect(flash[:notice]).to eq(
          I18n.t(
            'data_import.relay_enrichment.merge_success',
            swimmers_added: 0,
            swimmers_updated: 1,
            badges_added: 1
          )
        )
        expect(flash[:warning]).to be_nil

        pfm = PhaseFileManager.new(phase3_file)
        data = pfm.data
        meta = pfm.meta

        File.write('/tmp/relay_merge_data.json', JSON.pretty_generate(data))
        File.write('/tmp/relay_merge_meta.json', JSON.pretty_generate(meta))

        merged_swimmer = data['swimmers'].find { |s| s['key'] == 'ALPHA|JOHN|0' }
        expect(merged_swimmer['year_of_birth']).to eq(1980)
        expect(merged_swimmer['gender_type_code']).to eq('M')
        expect(merged_swimmer['swimmer_id']).to eq(swimmer.id)

        %w[meeting_event meeting_program meeting_individual_result meeting_relay_result].each do |key|
          expect(data[key]).to eq([])
        end

        expect(meta['auxiliary_phase3_paths']).to include(File.basename(aux_phase3_file))
        expect(meta['generated_at']).to be_present
      end
    end

    describe 'Rescan functionality' do
      it 'triggers rescan when rescan parameter is present' do
        allow(Import::Solvers::SwimmerSolver).to receive(:new).and_call_original

        get review_swimmers_path(file_path: source_file, phase3_v2: 1, rescan: 1)

        expect(Import::Solvers::SwimmerSolver).to have_received(:new)
      end

      it 'redirects without rescan parameter after rescan completes' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1, rescan: 1)

        expect(response).to redirect_to(review_swimmers_path(file_path: source_file, phase3_v2: 1))
        expect(flash[:notice]).to be_present # Flash message in Italian: "Fase 3 ricostruita dall'origine."
      end

      it 'does not trigger rescan when phase file exists and no rescan param' do
        # Create phase3 file first
        pfm = PhaseFileManager.new(phase3_file)
        pfm.write!(data: { 'swimmers' => [] }, meta: { 'generator' => 'test' })

        allow(Import::Solvers::SwimmerSolver).to receive(:new)

        get review_swimmers_path(file_path: source_file, phase3_v2: 1)

        expect(Import::Solvers::SwimmerSolver).not_to have_received(:new)
      end
    end

    describe 'Integration with SwimmerSolver' do
      it 'uses SwimmerSolver to build phase3 file when missing' do
        FileUtils.rm_f(phase3_file)

        expect(Import::Solvers::SwimmerSolver).to receive(:new).and_call_original

        get review_swimmers_path(file_path: source_file, phase3_v2: 1)
      end
    end

    describe 'pagination and filter state interaction' do
      before(:each) do
        swimmers = (1..120).map do |i|
          { 'key' => "SWIMMER#{i}|TEST|1990", 'last_name' => "Swimmer#{i}", 'first_name' => 'Test',
            'year_of_birth' => 1990, 'gender_type_code' => 'M', 'complete_name' => "Swimmer#{i} Test",
            'swimmer_id' => nil, 'fuzzy_matches' => [] }
        end
        pfm = PhaseFileManager.new(phase3_file)
        pfm.write!(data: { 'season_id' => season.id, 'swimmers' => swimmers, 'badges' => [] },
                   meta: { 'generator' => 'test' })
      end

      it 'resets page to 1 when filter_state changes without explicit swimmers_page' do
        # First, navigate to page 2 to store it in cookie
        get review_swimmers_path(file_path: source_file, phase3_v2: 1, swimmers_per_page: 50, swimmers_page: 2)
        expect(response.body).to include('Swimmer51 Test')

        # Now submit filter form (filter_state=none) without swimmers_page — should reset to page 1
        get review_swimmers_path(file_path: source_file, phase3_v2: 1, filter_state: 'none', swimmers_per_page: 50)
        expect(response.body).to include('Swimmer1 Test')
        expect(response.body).to include('Swimmer50 Test')
        expect(response.body).not_to include('Swimmer51 Test')
      end

      it 'resets page to 1 when swimmers_per_page changes without explicit swimmers_page' do
        # Navigate to page 2 with per_page=50
        get review_swimmers_path(file_path: source_file, phase3_v2: 1, swimmers_per_page: 50, swimmers_page: 2)
        expect(response.body).to include('Swimmer51 Test')

        # Change per_page to 100 without swimmers_page — should reset to page 1
        get review_swimmers_path(file_path: source_file, phase3_v2: 1, swimmers_per_page: 100)
        expect(response.body).to include('Swimmer1 Test')
        expect(response.body).to include('Swimmer100 Test')
        expect(response.body).not_to include('Swimmer101 Test')
      end

      it 'clamps stale page cookie to total_pages instead of showing empty results' do
        # Store page 3 in cookie (with per_page=50, 120 swimmers = 3 pages)
        get review_swimmers_path(file_path: source_file, phase3_v2: 1, swimmers_per_page: 50, swimmers_page: 3)
        expect(response.body).to include('Swimmer101 Test')

        # Request page 3 with per_page=100 (120 swimmers / 100 = 2 pages) — should clamp to page 2
        get review_swimmers_path(file_path: source_file, phase3_v2: 1, filter_state: 'none',
                                 swimmers_per_page: 100, swimmers_page: 3)
        expect(response.body).not_to include(I18n.t('data_fix.wizard.swimmers.none').split('.').first)
        expect(response.body).to include('Swimmer101 Test')
      end

      it 'includes filter_state and swimmers_per_page in pagination link URLs' do
        get review_swimmers_path(file_path: source_file, phase3_v2: 1, filter_state: 'review', swimmers_per_page: 50)

        expect(response.body).to include('filter_state=review')
        pagination_links = response.body.scan(/href="[^"]*swimmers_page=2[^"]*"/)
        expect(pagination_links).to be_present
        expect(pagination_links.first).to include('filter_state=review')
        expect(pagination_links.first).to include('swimmers_per_page=50')
      end
    end
  end
end

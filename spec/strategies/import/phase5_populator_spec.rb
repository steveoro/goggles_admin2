# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Phase5Populator, type: :strategy do
  subject do
    described_class.new(
      source_path: source_path,
      phase1_path: phase1_path,
      phase2_path: phase2_path,
      phase3_path: phase3_path,
      phase4_path: phase4_path
    )
  end

  let(:phase4_path) { 'spec/fixtures/results_sample-phase4.json' }
  let(:phase3_path) { 'spec/fixtures/results_sample-phase3.json' }
  let(:phase2_path) { 'spec/fixtures/results_sample-phase2.json' }
  let(:phase1_path) { 'spec/fixtures/results_sample-phase1.json' }
  let(:source_path) { 'spec/fixtures/results_sample.json' }

  describe 'phase-only FK lookup behavior' do
    let(:season) { FactoryBot.create(:season) }
    let(:team) { FactoryBot.create(:team) }
    let(:team_affiliation) { FactoryBot.create(:team_affiliation, team: team, season: season) }
    let(:swimmer) { FactoryBot.create(:swimmer) }
    let(:badge) { FactoryBot.create(:badge, season: season, team: team, swimmer: swimmer) }

    before(:each) do
      subject.instance_variable_set(:@phase1_data, { 'data' => { 'season_id' => season.id } })
      subject.instance_variable_set(:@phase2_data, {
                                      'data' => {
                                        'team_affiliations' => [
                                          {
                                            'team_key' => team.editable_name,
                                            'season_id' => season.id,
                                            'team_id' => team.id,
                                            'team_affiliation_id' => team_affiliation.id
                                          }
                                        ]
                                      }
                                    })
      subject.instance_variable_set(:@phase3_data, {
                                      'data' => {
                                        'swimmers' => [
                                          {
                                            'key' => "M|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}",
                                            'swimmer_id' => swimmer.id
                                          }
                                        ],
                                        'badges' => []
                                      }
                                    })
    end

    it 'does not fallback to DB when phase3 badge_id is missing' do
      found_badge_id = subject.send(
        :find_badge_id,
        swimmer_key: "M|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}",
        team_key: team.editable_name,
        team_id: team.id
      )
      expect(found_badge_id).to be_nil
      expect(badge).to be_present
    end

    it 'resolves team_affiliation_id from phase2 team_affiliations' do
      found_affiliation_id = subject.send(:find_team_affiliation_id, team.id, team_key: team.editable_name)
      expect(found_affiliation_id).to eq(team_affiliation.id)
    end
  end

  describe '#parse_timing_string' do
    it 'parses timing with minutes and seconds' do
      result = subject.send(:parse_timing_string, "5'05.84")
      expect(result).to eq({ minutes: 5, seconds: 5, hundredths: 84 })
    end

    it 'parses timing with only seconds' do
      result = subject.send(:parse_timing_string, '58.45')
      expect(result).to eq({ minutes: 0, seconds: 58, hundredths: 45 })
    end

    it 'treats two-token dotted timings as seconds and hundredths' do
      result = subject.send(:parse_timing_string, '1.03')
      expect(result).to eq({ minutes: 0, seconds: 1, hundredths: 3 })
    end

    it 'parses timing with apostrophe variants' do
      result = subject.send(:parse_timing_string, "1'30.50") # curly apostrophe
      expect(result).to eq({ minutes: 1, seconds: 30, hundredths: 50 })
    end

    it 'parses lt2 three-token format' do
      result = subject.send(:parse_timing_string, '1:03:50')
      expect(result).to eq({ minutes: 1, seconds: 3, hundredths: 50 })
    end

    it 'returns zero timing for blank input' do
      result = subject.send(:parse_timing_string, '')
      expect(result).to eq({ minutes: 0, seconds: 0, hundredths: 0 })
    end

    it 'handles M\'SS timing by appending .00 hundredths' do
      result = subject.send(:parse_timing_string, "2'15")
      expect(result).to eq({ minutes: 2, seconds: 15, hundredths: 0 })
    end

    it 'returns zero timing for unparseable min:sec format' do
      result = subject.send(:parse_timing_string, '1:03')
      expect(result).to eq({ minutes: 0, seconds: 0, hundredths: 0 })
    end
  end

  describe '#result_disqualified?' do
    it 'does not mark an explicitly false source flag as disqualified' do
      expect(subject.send(:result_disqualified?, { 'disqualified' => false }, rank_non_numeric: false, timing_zero: false)).to be(false)
    end

    it 'keeps explicit true and invalid timing/rank flags' do
      expect(subject.send(:result_disqualified?, { 'disqualified' => true }, rank_non_numeric: false, timing_zero: false)).to be(true)
      expect(subject.send(:result_disqualified?, { 'disqualified' => false }, rank_non_numeric: true, timing_zero: false)).to be(true)
      expect(subject.send(:result_disqualified?, { 'disqualified' => false }, rank_non_numeric: false, timing_zero: true)).to be(true)
    end
  end

  describe '#compute_timing_delta' do
    it 'computes delta between two timings' do
      current = { minutes: 1, seconds: 18, hundredths: 56 }
      previous = { minutes: 0, seconds: 37, hundredths: 23 }

      result = subject.send(:compute_timing_delta, current, previous)
      expect(result[:minutes]).to eq(0)
      expect(result[:seconds]).to eq(41)
      expect(result[:hundredths]).to eq(33)
    end

    it 'handles first lap (previous is zero)' do
      current = { minutes: 0, seconds: 37, hundredths: 23 }
      previous = { minutes: 0, seconds: 0, hundredths: 0 }

      result = subject.send(:compute_timing_delta, current, previous)
      expect(result).to eq(current)
    end

    it 'handles timing crossing minute boundary' do
      current = { minutes: 2, seconds: 5, hundredths: 12 }
      previous = { minutes: 1, seconds: 55, hundredths: 89 }

      result = subject.send(:compute_timing_delta, current, previous)
      expect(result[:minutes]).to eq(0)
      expect(result[:seconds]).to eq(9)
      expect(result[:hundredths]).to eq(23)
    end
  end

  describe '#build_swimmer_key' do
    it 'extracts swimmer key from source format' do
      result = {
        'swimmer' => 'F|ROSSI|Mario|1980|CSI Ober Ferrari'
      }

      key = subject.send(:build_swimmer_key, result)
      expect(key).to eq('ROSSI|Mario|1980')
    end

    it 'handles swimmer with different field name' do
      result = {
        'swimmer_name' => 'M|BIANCHI|Luca|1975|Team Name'
      }

      key = subject.send(:build_swimmer_key, result)
      expect(key).to eq('BIANCHI|Luca|1975')
    end

    it 'returns original string if format is unexpected' do
      result = {
        'swimmer' => 'SimpleString'
      }

      key = subject.send(:build_swimmer_key, result)
      expect(key).to eq('SimpleString')
    end
  end

  describe '#find_swimmer_data' do
    let(:phase3_swimmers) do
      [{ 'key' => 'F|ROSSI|ANNA||TEAM ONE', 'swimmer_id' => 42 }]
    end

    before(:each) do
      subject.instance_variable_set(:@phase3_data, { 'data' => { 'swimmers' => phase3_swimmers, 'badges' => [] } })
    end

    context 'with a gender-less, year-less relay member key whose gender was inferred in Phase 3' do
      it 'finds the swimmer through the gender-prefixed Phase 3 key' do
        data = subject.send(:find_swimmer_data, { 'swimmer' => '|ROSSI|ANNA||TEAM ONE' })
        expect(data).to eq(swimmer_id: 42, swimmer_key: 'F|ROSSI|ANNA||TEAM ONE')
      end
    end

    context 'when both the M and F prefixed keys exist in Phase 3' do
      let(:phase3_swimmers) do
        [
          { 'key' => 'F|ROSSI|ANDREA||TEAM ONE', 'swimmer_id' => 42 },
          { 'key' => 'M|ROSSI|ANDREA||TEAM ONE', 'swimmer_id' => 43 }
        ]
      end

      it 'does not pick either of them' do
        data = subject.send(:find_swimmer_data, { 'swimmer' => '|ROSSI|ANDREA||TEAM ONE' })
        expect(data).to eq(swimmer_id: nil, swimmer_key: '|ROSSI|ANDREA||TEAM ONE')
      end
    end
  end

  describe '#parse_event_type' do
    it 'parses 200m breaststroke event code' do
      event_type = subject.send(:parse_event_type, '200RA')
      expect(event_type).to be_a(GogglesDb::EventType)
      expect(event_type.length_in_meters).to eq(200)
      expect(event_type.stroke_type.code).to eq('RA') # Rana = Breaststroke
    end

    it 'parses 100m freestyle event code' do
      event_type = subject.send(:parse_event_type, '100SL')
      expect(event_type).to be_a(GogglesDb::EventType)
      expect(event_type.length_in_meters).to eq(100)
      expect(event_type.stroke_type.code).to eq('SL') # Stile Libero = Freestyle
    end

    it 'parses 50m butterfly event code' do
      event_type = subject.send(:parse_event_type, '50FA')
      expect(event_type).to be_a(GogglesDb::EventType)
      expect(event_type.length_in_meters).to eq(50)
      expect(event_type.stroke_type.code).to eq('FA') # Farfalla = Butterfly
    end

    it 'parses 200m individual medley event code' do
      event_type = subject.send(:parse_event_type, '200MI')
      expect(event_type).to be_a(GogglesDb::EventType)
      expect(event_type.length_in_meters).to eq(200)
      expect(event_type.stroke_type.code).to eq('MI') # Misti = Individual Medley
    end

    it 'returns nil for invalid event code' do
      event_type = subject.send(:parse_event_type, 'INVALID')
      expect(event_type).to be_nil
    end

    it 'returns nil for blank event code' do
      event_type = subject.send(:parse_event_type, '')
      expect(event_type).to be_nil
    end
  end

  describe '#parse_category_type' do
    it 'finds category by code' do
      category_type = subject.send(:parse_category_type, 'M75')
      expect(category_type).to be_a(GogglesDb::CategoryType)
      expect(category_type.code).to eq('M75')
    end

    it 'returns nil for unknown category' do
      category_type = subject.send(:parse_category_type, 'UNKNOWN')
      expect(category_type).to be_nil
    end

    it 'returns nil for blank category' do
      category_type = subject.send(:parse_category_type, '')
      expect(category_type).to be_nil
    end
  end

  describe '#parse_gender_type' do
    it 'finds female gender type' do
      gender_type = subject.send(:parse_gender_type, 'F')
      expect(gender_type).to be_a(GogglesDb::GenderType)
      expect(gender_type.code).to eq('F')
    end

    it 'finds male gender type' do
      gender_type = subject.send(:parse_gender_type, 'M')
      expect(gender_type).to be_a(GogglesDb::GenderType)
      expect(gender_type.code).to eq('M')
    end

    it 'handles lowercase gender code' do
      gender_type = subject.send(:parse_gender_type, 'f')
      expect(gender_type).to be_a(GogglesDb::GenderType)
      expect(gender_type.code).to eq('F')
    end

    it 'returns nil for blank gender' do
      gender_type = subject.send(:parse_gender_type, '')
      expect(gender_type).to be_nil
    end
  end

  describe '#detect_source_format' do
    context 'with LT2 format file (Molinella sample)' do
      let(:source_path) { 'spec/fixtures/results/season-182_Molinella_sample.json' }

      it 'detects LT2 format from original file' do
        raw_data = JSON.parse(File.read(source_path))
        expect(raw_data['layoutType']).to eq(2)
      end

      it 'normalizes LT2 to LT4 format during load' do
        subject.send(:load_phase_files!)
        # After normalization, source_data should be in LT4 format
        expect(subject.source_data['layoutType']).to eq(4)
        expect(subject.source_data['events']).to be_an(Array)
      end
    end

    context 'with LT2 format file (Saronno sample)' do
      let(:source_path) { 'spec/fixtures/results/season-192_Saronno_sample.json' }

      it 'detects LT2 format from original file' do
        raw_data = JSON.parse(File.read(source_path))
        expect(raw_data['layoutType']).to eq(2)
      end

      it 'normalizes LT2 to LT4 format during load' do
        subject.send(:load_phase_files!)
        # After normalization, source_data should be in LT4 format
        expect(subject.source_data['layoutType']).to eq(4)
        expect(subject.source_data['events']).to be_an(Array)
      end
    end

    context 'with LT4 format file' do
      let(:source_path) { 'spec/fixtures/import/sample-200RA-l4.json' }

      before(:each) do
        subject.send(:load_phase_files!)
      end

      it 'detects LT4 format based on layoutType field' do
        format = subject.send(:source_format)
        expect(format).to eq(:lt4)
      end

      it 'reads layoutType field from source' do
        layout_type = subject.source_data['layoutType']
        expect(layout_type).to eq(4)
      end
    end

    context 'with missing layoutType field' do
      let(:temp_dir) { Dir.mktmpdir }
      let(:source_path) { File.join(temp_dir, 'no_layout_type.json') }

      before(:each) do
        File.write(source_path, JSON.generate({ 'name' => 'Test Meeting' }))
      end

      after(:each) do
        FileUtils.rm_rf(temp_dir) if File.directory?(temp_dir)
      end

      it 'raises an error during load' do
        expect { subject.send(:load_phase_files!) }.to raise_error(/layoutType.*missing/)
      end
    end

    context 'with unknown layoutType value' do
      let(:temp_dir) { Dir.mktmpdir }
      let(:source_path) { File.join(temp_dir, 'unknown_layout_type.json') }

      before(:each) do
        File.write(source_path, JSON.generate({ 'layoutType' => 99, 'name' => 'Test Meeting' }))
      end

      after(:each) do
        FileUtils.rm_rf(temp_dir) if File.directory?(temp_dir)
      end

      it 'raises an error during load' do
        expect { subject.send(:load_phase_files!) }.to raise_error(/Unknown layoutType 99/)
      end
    end
  end

  # NOTE: Full integration tests (#populate!) require fixture files
  # These should be added once we have sample JSON files in spec/fixtures/

  describe 'binding the staged rows to the existing results' do
    let(:source_path) { '/tmp/phase5-binding-spec/262/binding-lt4.json' }
    let(:existing) { FactoryBot.create(:meeting_individual_result, minutes: 0, seconds: 31, hundredths: 0) }
    let(:program) { existing.meeting_program }
    let(:other_team) { FactoryBot.create(:team) }

    # A MIR of the same swimmer in +meeting_program+ on +team+ (another existing row next to +existing+).
    def add_existing_mir(team:, meeting_program: program)
      FactoryBot.create(:meeting_individual_result, meeting_program:, swimmer: existing.swimmer, badge: existing.badge,
                                                    team:, team_affiliation: existing.team_affiliation)
    end

    def stage_row!(key, team_id:, swimmer_id: existing.swimmer_id, meeting_program_id: program.id, mir_id: nil)
      GogglesDb::DataImportMeetingIndividualResult.create!(
        import_key: "binding-spec/#{key}", phase_file_path: source_path, swimmer_id:, team_id:, team_key: "Team #{key}",
        swimmer_key: "M|SWIMMER|#{key}|1980", meeting_program_id:, meeting_program_key: "1-50SL-M45-M-#{key}",
        meeting_individual_result_id: mir_id, rank: 1, minutes: 0, seconds: 31, hundredths: 0
      )
    end

    def bind!
      subject.send(:bind_remaining_rows_by_swimmer!)
    end

    it 'states the binding rules version in the stats' do
      # (3 since the relay binding of Import::Phase5Steps::RelayBinder, 0.10.128; 4 since the relay overwrite block)
      expect(described_class::BINDING_VERSION).to eq(4)
      expect(subject.stats).to include(binding_version: 4, cross_team_bindings: 0, ambiguous_bindings: [], ambiguous_bindings_count: 0,
                                       ambiguous_relay_bindings: [], ambiguous_relay_bindings_count: 0)
    end

    it 'runs the second binding pass right after staging the individual results (inside the populate transaction)' do
      allow(subject).to receive(:populate_lt4_individual_results!)
      allow(subject).to receive(:populate_lt4_relay_results!)
      allow(subject).to receive(:bind_remaining_rows_by_swimmer!)

      subject.send(:populate_lt4_results!)

      expect(subject).to have_received(:populate_lt4_individual_results!).ordered
      expect(subject).to have_received(:bind_remaining_rows_by_swimmer!).ordered
    end

    describe 'the exact pass (#find_existing_mir)' do
      it 'still prefers the result of the same swimmer and team, and finds nothing without a team' do
        add_existing_mir(team: other_team)

        expect(subject.send(:find_existing_mir, program.id, existing.swimmer_id, existing.team_id)).to eq(existing.id)
        expect(subject.send(:find_existing_mir, program.id, existing.swimmer_id, nil)).to be_nil
        expect(subject.send(:find_existing_mir, program.id, existing.swimmer_id, FactoryBot.create(:team).id)).to be_nil
      end

      it 'indexes the existing results of a program by swimmer, ordered by id (one query per program)' do
        other = add_existing_mir(team: other_team)

        index = subject.send(:existing_mirs_for_program, program.id)
        expect(index).to eq(existing.swimmer_id => [[existing.team_id, existing.id], [other_team.id, other.id]])
      end
    end

    describe '#bind_remaining_rows_by_swimmer!' do
      it 'binds a row staged on another team to the single unclaimed result of the swimmer in the program' do
        row = stage_row!('a', team_id: other_team.id)

        bind!

        expect(row.reload.meeting_individual_result_id).to eq(existing.id)
        expect(row.team_id).to eq(other_team.id) # (the authoritative team of the import is kept)
        expect(subject.stats).to include(cross_team_bindings: 1, mirs_matched: 1, ambiguous_bindings_count: 0)
      end

      it 'binds a row staged on a new team (nil team id)' do
        row = stage_row!('a', team_id: nil)

        bind!

        expect(row.reload.meeting_individual_result_id).to eq(existing.id)
        expect(subject.stats).to include(cross_team_bindings: 1, mirs_matched: 1)
      end

      it 'never binds again a result already claimed by another row of this source' do
        stage_row!('exact', team_id: existing.team_id, mir_id: existing.id)
        row = stage_row!('b', team_id: nil)

        bind!

        expect(row.reload.meeting_individual_result_id).to be_nil
        expect(subject.stats).to include(cross_team_bindings: 0, ambiguous_bindings_count: 0, ambiguous_bindings: [])
      end

      it 'records two unclaimed candidates as an ambiguous binding and binds nothing' do
        second = add_existing_mir(team: FactoryBot.create(:team))
        row = stage_row!('a', team_id: nil)

        bind!

        expect(row.reload.meeting_individual_result_id).to be_nil
        expect(subject.stats).to include(cross_team_bindings: 0, mirs_matched: 0, ambiguous_bindings_count: 1)
        expect(subject.stats[:ambiguous_bindings]).to eq([{ meeting_program_id: program.id, swimmer_id: existing.swimmer_id,
                                                            import_keys: [row.import_key], mir_ids: [existing.id, second.id] }])
      end

      it 'records two unbound rows of the swimmer for one candidate as an ambiguous binding' do
        rows = [stage_row!('a', team_id: nil), stage_row!('b', team_id: other_team.id)]

        bind!

        expect(rows.map { |row| row.reload.meeting_individual_result_id }).to eq([nil, nil])
        expect(subject.stats[:ambiguous_bindings].first).to include(import_keys: rows.map(&:import_key), mir_ids: [existing.id])
        expect(subject.stats[:ambiguous_bindings_count]).to eq(1)
      end

      it 'keeps only the first 50 ambiguous bindings, counting them all' do
        stub_const("#{described_class}::AMBIGUOUS_BINDINGS_LIMIT", 1)
        second_program = FactoryBot.create(:meeting_program_individual, meeting_event: program.meeting_event,
                                                                        gender_type: program.gender_type)
        add_existing_mir(team: other_team)
        2.times { add_existing_mir(team: FactoryBot.create(:team), meeting_program: second_program) }
        stage_row!('a', team_id: nil)
        stage_row!('b', team_id: nil, meeting_program_id: second_program.id)

        bind!

        expect(subject.stats[:ambiguous_bindings].size).to eq(1)
        expect(subject.stats[:ambiguous_bindings_count]).to eq(2)
      end

      it 'leaves alone a row without a program or without a swimmer, and a swimmer without any result in the program' do
        rows = [stage_row!('a', team_id: nil, meeting_program_id: nil), stage_row!('b', team_id: nil, swimmer_id: nil),
                stage_row!('c', team_id: nil, swimmer_id: FactoryBot.create(:swimmer).id)]

        bind!

        expect(rows.map { |row| row.reload.meeting_individual_result_id }).to eq([nil, nil, nil])
        expect(subject.stats).to include(cross_team_bindings: 0, ambiguous_bindings_count: 0)
      end

      it 'never touches the rows of another source' do
        other = GogglesDb::DataImportMeetingIndividualResult.create!(
          import_key: 'binding-spec/other-source', phase_file_path: '/tmp/phase5-binding-spec/262/other-lt4.json',
          swimmer_id: existing.swimmer_id, team_id: nil, meeting_program_id: program.id, rank: 1, minutes: 0, seconds: 31, hundredths: 0
        )

        bind!

        expect(other.reload.meeting_individual_result_id).to be_nil
      end
    end
  end

  describe 'incomplete program routing for unknown gender' do
    before(:each) do
      subject.instance_variable_set(:@event_session_map, {})
    end

    it 'keeps individual results with unresolved gender in an incomplete program bucket' do
      subject.instance_variable_set(
        :@source_data,
        {
          'events' => [
            {
              'relay' => false,
              'eventCode' => '50SL',
              'eventLength' => '50',
              'eventStroke' => 'SL',
              'results' => [
                { 'swimmer' => 'UNKNOWN|SWIMMER|1980|Team A', 'team' => 'Team A', 'timing' => '30.00' }
              ]
            }
          ]
        }
      )

      integrator = instance_double(Phase5::DataIntegrator)
      allow(integrator).to receive(:integrate_individual_result).and_return({ gender: nil, category: 'M25', missing_data: ['individual_gender'] })
      subject.instance_variable_set(:@data_integrator, integrator)

      allow(subject).to receive_messages(
        find_swimmer_data: { swimmer_id: nil, swimmer_key: 'UNKNOWN|SWIMMER|1980' },
        build_team_key_from_result: 'Team A',
        find_team_id: nil,
        find_existing_mir: nil,
        parse_timing_string: { minutes: 0, seconds: 30, hundredths: 0 },
        create_mir_record: instance_double(GogglesDb::DataImportMeetingIndividualResult)
      )
      allow(subject).to receive(:create_lap_records)
      allow(subject).to receive(:find_meeting_program_id)
      allow(subject).to receive(:add_to_programs)

      subject.send(:populate_lt4_individual_results!)

      expect(subject).to have_received(:add_to_programs).with(hash_including(gender: nil, event_code: '50SL', category: 'M25'))
      expect(subject).not_to have_received(:find_meeting_program_id)
    end

    it 'keeps relay results with unresolved gender in an incomplete program bucket' do
      subject.instance_variable_set(
        :@source_data,
        {
          'events' => [
            {
              'relay' => true,
              'eventCode' => '4x50SL',
              'eventGender' => 'X',
              'eventLength' => '4x50',
              'eventStroke' => 'SL',
              'results' => [
                { 'team' => 'Relay Team', 'timing' => '2\'00.00' }
              ]
            }
          ]
        }
      )

      integrator = instance_double(Phase5::DataIntegrator)
      allow(integrator).to receive(:integrate_relay_result).and_return({ gender: nil, category: 'M120', missing_data: ['relay_gender'] })
      subject.instance_variable_set(:@data_integrator, integrator)

      allow(subject).to receive_messages(
        build_team_key_from_result: 'Relay Team',
        find_team_id: nil,
        parse_timing_string: { minutes: 2, seconds: 0, hundredths: 0 },
        create_mrr_record: instance_double(GogglesDb::DataImportMeetingRelayResult)
      )
      allow(subject).to receive(:create_relay_swimmers)
      allow(subject).to receive(:create_relay_laps)
      allow(subject).to receive(:find_meeting_program_id)
      allow(subject).to receive(:add_to_programs)

      subject.send(:populate_lt4_relay_results!)

      expect(subject).to have_received(:add_to_programs).with(hash_including(gender: nil, relay: true, category: 'M120'))
      expect(subject).not_to have_received(:find_meeting_program_id)
    end
  end

  describe 'staging the out-of-race flag of the source' do
    def stage_mir(result)
      subject.send(:create_mir_record, import_key: "zz-oor-mir-#{result.to_a.flatten.join('-')}", result:, timing: { minutes: 0, seconds: 30, hundredths: 0 },
                                       swimmer_id: nil, swimmer_key: 'M|ZZOOR|ADA|1980|ZZ Team', team_id: nil, badge_id: nil, team_key: 'ZZ Team',
                                       meeting_program_id: nil, meeting_program_key: '1-50SL-M45-M', meeting_individual_result_id: nil)
    end

    def stage_mrr(result)
      subject.send(:create_mrr_record, import_key: "zz-oor-mrr-#{result.to_a.flatten.join('-')}", result:,
                                       timing_hash: { minutes: 2, seconds: 0, hundredths: 0 }, team_id: nil, team_affiliation_id: nil,
                                       team_key: 'ZZ Team', meeting_program_id: nil, meeting_program_key: '1-S4X50SL-M120-X', meeting_relay_result_id: nil)
    end

    it 'copies the LT4 out_of_race into the staged individual result, when the key is present' do
      expect([stage_mir({ 'out_of_race' => true }), stage_mir({ 'out_of_race' => 'false' }), stage_mir({ 'out_of_race' => nil }), stage_mir({})]
               .map { |mir| [mir.out_of_race, mir.disqualified] }).to eq([[true, false], [false, false], [false, false], [false, false]])
    end

    it 'copies the LT4 out_of_race into the staged relay result, when the key is present' do
      expect([stage_mrr({ 'out_of_race' => true }), stage_mrr({ 'out_of_race' => '0' }), stage_mrr({})].map(&:out_of_race)).to eq([true, false, false])
    end
  end

  describe 'relay population' do
    let(:relay_fixture_path) { 'spec/fixtures/import/sample-relay-4x50sl-l4.json' }
    let(:source_path) { relay_fixture_path }
    let(:phase1_path) { 'spec/fixtures/import/sample-relay-phase1.json' }
    let(:phase2_path) { 'spec/fixtures/import/sample-relay-phase2.json' }
    let(:phase3_path) { 'spec/fixtures/import/sample-relay-phase3.json' }
    let(:phase4_path) { 'spec/fixtures/import/sample-relay-phase4.json' }

    before(:each) do
      # Clear relay tables
      GogglesDb::DataImportMeetingRelayResult.delete_all
      GogglesDb::DataImportMeetingRelaySwimmer.delete_all
      GogglesDb::DataImportRelayLap.delete_all
    end

    context 'with relay fixture file' do
      it 'detects LT4 format' do
        raw_data = JSON.parse(File.read(relay_fixture_path))
        expect(raw_data['layoutType']).to eq(4)
        expect(raw_data['events']).to be_an(Array)
      end

      it 'has relay events' do
        raw_data = JSON.parse(File.read(relay_fixture_path))
        relay_events = raw_data['events'].select { |e| e['relay'] == true }
        expect(relay_events.size).to be > 0
      end
    end

    describe '#populate_lt4_relay_results!' do
      before(:each) do
        subject.send(:load_phase_files!)
      end

      it 'processes relay events only' do
        expect(subject).to receive(:create_mrr_record).at_least(:once) # rubocop:disable RSpec/MessageSpies
        subject.send(:populate_lt4_relay_results!)
      end

      it 'creates DataImportMeetingRelayResult records' do
        expect do
          subject.send(:populate_lt4_relay_results!)
        end.to change(GogglesDb::DataImportMeetingRelayResult, :count)
      end

      it 'creates DataImportMeetingRelaySwimmer records' do
        expect do
          subject.send(:populate_lt4_relay_results!)
        end.to change(GogglesDb::DataImportMeetingRelaySwimmer, :count)
      end

      it 'creates DataImportRelayLap records' do
        expect do
          subject.send(:populate_lt4_relay_results!)
        end.to change(GogglesDb::DataImportRelayLap, :count)
      end

      it 'creates correct number of relay results' do
        subject.send(:populate_lt4_relay_results!)
        # Fixture has 2 events with 3 total results (2 + 1)
        expect(GogglesDb::DataImportMeetingRelayResult.count).to eq(3)
      end

      it 'creates correct number of relay swimmers' do
        subject.send(:populate_lt4_relay_results!)
        # Each relay result has 4 swimmers = 3 results × 4 = 12
        expect(GogglesDb::DataImportMeetingRelaySwimmer.count).to eq(12)
      end

      it 'creates correct number of relay laps' do
        subject.send(:populate_lt4_relay_results!)
        # Each relay result has 4 laps = 3 results × 4 = 12
        expect(GogglesDb::DataImportRelayLap.count).to eq(12)
      end

      it 'stores timing correctly in MRR' do
        subject.send(:populate_lt4_relay_results!)
        mrr = GogglesDb::DataImportMeetingRelayResult.first

        expect(mrr.minutes).to eq(1)
        expect(mrr.seconds).to be_between(0, 59)
        expect(mrr.hundredths).to be_between(0, 99)
      end

      it 'stores relay order correctly in swimmers' do
        subject.send(:populate_lt4_relay_results!)
        mrr = GogglesDb::DataImportMeetingRelayResult.first
        swimmers = GogglesDb::DataImportMeetingRelaySwimmer.where(parent_import_key: mrr.import_key)
                                                           .order(:relay_order)

        expect(swimmers.map(&:relay_order)).to eq([1, 2, 3, 4])
      end

      it 'stages all six swimmers and laps of a non-standard relay' do
        event = subject.source_data['events'].first
        event['eventCode'] = '6X50SL'
        event['eventLength'] = '6X50'
        event['results'] = [event['results'].first]
        subject.source_data['events'] = [event]

        extra_keys = ['M|TONNI|MARCO|1980|Sample Team A', 'F|MANERBA|FRANCESCA|1976|Sample Team A']
        event['results'].first['laps'].concat(extra_keys.each_with_index.map do |key, index|
          { 'distance' => "#{250 + (index * 50)}m", 'delta' => '25.00', 'swimmer' => key }
        end)
        subject.phase3_data['data']['swimmers'].concat(extra_keys.each_with_index.map do |key, index|
          { 'key' => key, 'swimmer_id' => 213 + index }
        end)

        subject.send(:populate_lt4_relay_results!)

        mrr = GogglesDb::DataImportMeetingRelayResult.find_by!(phase_file_path: source_path)
        swimmers = GogglesDb::DataImportMeetingRelaySwimmer.where(parent_import_key: mrr.import_key).order(:relay_order)
        laps = GogglesDb::DataImportRelayLap.where(parent_import_key: mrr.import_key).order(:length_in_meters)
        expect(swimmers.map(&:relay_order)).to eq((1..6).to_a)
        expect(swimmers.last(2).map(&:swimmer_key)).to eq(extra_keys)
        expect(swimmers.last(2).map(&:swimmer_id)).to eq([213, 214])
        expect(laps.map(&:meeting_relay_swimmer_key)).to eq((1..6).map { |order| "#{mrr.import_key}-swimmer#{order}" })
        expect(subject.stats[:errors]).to be_empty
      end

      it 'stores lap distances correctly' do
        subject.send(:populate_lt4_relay_results!)
        mrr = GogglesDb::DataImportMeetingRelayResult.first
        laps = GogglesDb::DataImportRelayLap.where(parent_import_key: mrr.import_key)
                                            .order(:length_in_meters)

        expect(laps.map(&:length_in_meters)).to eq([50, 100, 150, 200])
      end

      it 'computes delta timing for laps' do
        subject.send(:populate_lt4_relay_results!)
        laps = GogglesDb::DataImportRelayLap.order(:length_in_meters).limit(2)

        # First lap should have delta timing
        expect(laps.first.minutes).to be >= 0
        expect(laps.first.seconds).to be_between(0, 59)
      end

      it 'computes from_start timing for laps' do
        subject.send(:populate_lt4_relay_results!)
        mrrs = GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: source_path).to_a
        expect(mrrs.size).to eq(3)

        # One relay at a time: every relay has a 50m lap, a 100m lap, etc., so a sort by length
        # across relays has ties, which SQL returns in no guaranteed order.
        mrrs.each do |mrr|
          laps = GogglesDb::DataImportRelayLap.where(parent_import_key: mrr.import_key).order(:length_in_meters)
          from_start = laps.map { |lap| (lap.minutes_from_start * 6000) + (lap.seconds_from_start * 100) + lap.hundredths_from_start }

          # from_start should increase with each lap
          expect(laps.map(&:length_in_meters)).to eq([50, 100, 150, 200])
          expect(from_start.each_cons(2).to_a).to all(satisfy { |previous, current| current > previous })
        end
      end

      it 'updates statistics' do
        subject.send(:populate_lt4_relay_results!)
        stats = subject.stats

        expect(stats[:relay_results_created]).to eq(3)
        expect(stats[:relay_swimmers_created]).to eq(12)
        expect(stats[:relay_laps_created]).to eq(12)
      end

      it 'generates valid import_keys' do
        subject.send(:populate_lt4_relay_results!)
        mrr = GogglesDb::DataImportMeetingRelayResult.first

        expect(mrr.import_key).to be_present
        # Relay import keys include the relay code with gender prefix (M or S) e.g., M4X50SL
        expect(mrr.import_key).to match(/[MS]?4X50/i)
      end
    end

    describe 'existing relay child matching' do
      let(:mrr) { instance_double(GogglesDb::DataImportMeetingRelayResult, meeting_relay_result_id: 321) }
      let(:result) do
        {
          'laps' => [
            {
              'distance' => '100m',
              'delta' => "1'08.84",
              'swimmer' => 'F|SESENA|Barbara|1971|Coopernuoto'
            }
          ]
        }
      end

      before(:each) do
        GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).delete_all
        GogglesDb::DataImportRelayLap.where(phase_file_path: source_path).delete_all
        allow(subject).to receive_messages(
          find_swimmer_data: {
            swimmer_id: 98,
            swimmer_key: 'F|SESENA|Barbara|1971|Coopernuoto'
          },
          find_badge_id: 211_318,
          parse_timing_string: { minutes: 1, seconds: 8, hundredths: 84 },
          find_existing_mrs: 456,
          find_existing_relay_lap: 789
        )
      end

      it 'matches MRS by parent and relay order (0.10.128: the swimmer of a leg may be corrected)' do
        allow(subject).to receive(:find_existing_mrs).and_call_original
        relation = instance_double(ActiveRecord::Relation)
        allow(relation).to receive_messages(where: relation, order: relation, pluck: [[455, 2, 98], [456, 1, 77]])
        allow(GogglesDb::MeetingRelaySwimmer).to receive(:unscoped).and_return(relation)

        expect(subject.send(:find_existing_mrs, 321, 98, 1)).to eq(456)
        expect(relation).to have_received(:where).with(meeting_relay_result_id: 321)
      end

      it 'matches RelayLap by MRS and lap distance' do
        allow(subject).to receive(:find_existing_relay_lap).and_call_original
        relation = instance_double(ActiveRecord::Relation, pick: 789)
        allow(GogglesDb::RelayLap).to receive(:where).with(
          meeting_relay_swimmer_id: 456,
          length_in_meters: 50
        ).and_return(relation)

        expect(subject.send(:find_existing_relay_lap, 456, 50)).to eq(789)
        expect(GogglesDb::RelayLap).to have_received(:where).with(
          meeting_relay_swimmer_id: 456,
          length_in_meters: 50
        )
      end

      it 'stores the existing MRS ID in the temporary row' do
        subject.send(:create_relay_swimmers, mrr, result, 'mrr-key', team_key: 'Coopernuoto')

        row = GogglesDb::DataImportMeetingRelaySwimmer.find_by!(import_key: 'mrr-key-swimmer1')
        expect(row.meeting_relay_result_id).to eq(321)
        expect(row.meeting_relay_swimmer_id).to eq(456)
      end

      it 'stores the existing RelayLap ID after the MRS is matched' do
        subject.send(:create_relay_swimmers, mrr, result, 'mrr-key', team_key: 'Coopernuoto')
        subject.send(:create_relay_laps, mrr, result, 'mrr-key')

        row = GogglesDb::DataImportRelayLap.find_by!(import_key: 'mrr-key-lap1')
        expect(row.meeting_relay_result_id).to eq(321)
        expect(row.relay_lap_id).to eq(789)
      end
    end
  end
end

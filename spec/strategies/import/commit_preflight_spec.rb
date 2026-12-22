# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::CommitPreflight do
  let(:tmp_dir) { Dir.mktmpdir('preflight-') }
  let(:pipeline) { pipeline_from_fixture('clean_fin', dir: tmp_dir) }
  let(:category_code) { GogglesDb::CategoryType.where(season_id: 242, relay: false).pick(:code) }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def write_later_phases(programs:, events: [{ 'key' => '50SL', 'session_order' => 1 }])
    PhaseFileManager.new(pipeline.phase_path(4)).write!(data: { 'sessions' => [{ 'session_order' => 1, 'events' => events }] }, meta: {})
    PhaseFileManager.new(pipeline.phase_path(5)).write_payload!('name' => 'phase5', 'programs' => programs)
    pipeline.reload!
  end

  def program(event_key: '50SL', category: category_code, gender: 'M', relay: false)
    { 'session_order' => 1, 'event_key' => event_key, 'event_code' => event_key, 'category_code' => category, 'gender_code' => gender,
      'relay' => relay }
  end

  def codes(rows) = rows.pluck(:code)

  it 'passes a consistent source' do
    write_later_phases(programs: [program])
    result = described_class.new(pipeline:).call
    expect(result).to be_ok
    expect(result.warnings).to be_empty
  end

  it 'reports the programs whose event is missing from phase 4 (Main would skip them)' do
    write_later_phases(programs: [program, program(event_key: '100RA')])
    result = described_class.new(pipeline:).call
    expect(codes(result.errors)).to eq(['program_event_missing'])
    expect(result.errors.first).to include(count: 1, phase: 4, details: ['1-100RA'])
  end

  # (0.10.124: a relay category is no longer computed at commit, Import::Committers::RelayPrograms refuses the program)
  it 'reports the unresolvable categories and genders, relays included (an error: the commit refuses them)', :aggregate_failures do
    write_later_phases(programs: [program(category: 'ZZZ'), program(gender: '?'), program(category: 'WHAT', relay: true)],
                       events: [{ 'key' => '50SL', 'session_order' => 1 }])
    result = described_class.new(pipeline:).call
    expect(codes(result.errors)).to contain_exactly('category_unresolved', 'gender_unresolved', 'relay_category_unresolved')
    expect(result.warnings).to be_empty
    relay = result.errors.find { |row| row[:code] == 'relay_category_unresolved' }
    expect(relay).to include(count: 1, phase: 5, details: ['WHAT'])
    expect(relay[:message]).to start_with('1 relay program(s) without a relay category or gender of season 242: 1-50SL-WHAT-M')
  end

  describe 'the relay programs, read as the commit reads them (Import::Committers::RelayPrograms)' do
    let(:relay_code) { GogglesDb::CategoryType.where(season_id: 242, relay: true, undivided: false).order(:age_begin).pick(:code) }

    it 'accepts a relay category code of the season and a printed shorthand the commit reads the same way' do
      shorthand = "M#{relay_code.to_i}"
      write_later_phases(programs: [program(category: relay_code, relay: true), program(category: shorthand, gender: 'F', relay: true)])
      expect(described_class.new(pipeline:).call).to be_ok
    end

    it 'refuses a code with digits that names no relay category of the season (accepted before as computable later)' do
      write_later_phases(programs: [program(category: '9999', relay: true)])
      expect(codes(described_class.new(pipeline:).call.errors)).to eq(['relay_category_unresolved'])
    end
  end

  describe 'the relays left out of the staging (_meta.populate.relay_categories)' do
    def write_relay_report!(report)
      write_later_phases(programs: [program])
      payload = JSON.parse(File.read(pipeline.phase_path(5)))
      payload['_meta'] = { 'populate' => { 'relay_categories' => report } }
      File.write(pipeline.phase_path(5), JSON.generate(payload))
      pipeline.reload!
    end

    it 'is an error naming each relay and the reason (the commit would miss them without a word)', :aggregate_failures do
      write_relay_report!('not_staged' => 2, 'unresolved_relays' => [
                            { 'program_key' => '1-S4X50SL-?-M', 'team' => 'NUOTO BETA', 'timing' => "1'59.00", 'reason' => 'category' },
                            { 'program_key' => '1-S4X50SL-160-199-?', 'team' => 'NUOTO GAMMA', 'timing' => "2'10.00", 'reason' => 'gender' }
                          ])
      error = described_class.new(pipeline:).call.errors.sole

      expect(error).to include(code: 'relays_not_staged', count: 2, phase: 5,
                               details: ["1-S4X50SL-?-M NUOTO BETA 1'59.00 (category unknown)", "1-S4X50SL-160-199-? NUOTO GAMMA 2'10.00 (gender unknown)"])
      expect(error[:message]).to include('2 relay(s) left out of Step 5', 'rebuild Step 5')
    end

    it 'is a warning, naming the same relays, once the operator confirmed the commit without them (relays_ack, 0.20.56)', :aggregate_failures do
      write_relay_report!('not_staged' => 1, 'unresolved_relays' => [{ 'program_key' => '1-M4X50MI-?-X', 'team' => 'NUOTO BETA', 'timing' => "1'59.00",
                                                                       'reason' => 'category' }])
      result = described_class.new(pipeline:, relays_ack: true).call

      expect(result).to be_ok
      expect(result.warnings.sole).to include(code: 'relays_not_staged', count: 1, phase: 5,
                                              details: ["1-M4X50MI-?-X NUOTO BETA 1'59.00 (category unknown)"])
    end

    it 'does not relax any other error' do
      write_relay_report!('not_staged' => 1)
      payload = JSON.parse(File.read(pipeline.phase_path(5)))
      payload['programs'] << program(category: 'WHAT', relay: true)
      File.write(pipeline.phase_path(5), JSON.generate(payload))
      expect(codes(described_class.new(pipeline: pipeline.reload!, relays_ack: true).call.errors)).to eq(['relay_category_unresolved'])
    end

    it 'says nothing when every relay was staged' do
      write_relay_report!('not_staged' => 0, 'inconsistent' => 3)
      expect(described_class.new(pipeline:).call).to be_ok
    end
  end

  it 'reports a FIN event already linked to another meeting' do
    write_later_phases(programs: [program])
    calendar = FactoryBot.create(:calendar, season_id: 242)
    calendar.update_columns(results_code: '990001', meeting_id: 1) # rubocop:disable Rails/SkipsModelValidations
    expect(codes(described_class.new(pipeline:).call.errors)).to eq(['fin_link_conflict'])
  end

  it 'reports the FIN event of a linked provider crawl (Phase 1 fin_event_id, 0.20.30) already linked to another meeting' do
    write_later_phases(programs: [program])
    phase1 = JSON.parse(File.read(pipeline.phase_path(1)))
    phase1['data'] = phase1['data'].merge('meetingURL' => 'https://nuoto.ficr.it/#/NUO/x', 'results_link' => nil, 'manifestURL' => nil,
                                          'manifest_link' => nil, 'fin_event_id' => '990003')
    File.write(pipeline.phase_path(1), JSON.generate(phase1))
    calendar = FactoryBot.create(:calendar, season_id: 242)
    calendar.update_columns(results_code: '990003', meeting_id: 1) # rubocop:disable Rails/SkipsModelValidations
    expect(codes(described_class.new(pipeline: pipeline.reload!).call.errors)).to include('fin_link_conflict')
  end

  describe 'the exact-name check' do
    before(:each) { write_later_phases(programs: [program]) }

    it 'is an error when a new team or swimmer would duplicate an existing row, a warning with create_anyway' do
      team = FactoryBot.create(:team, name: 'Fixture Team 009', editable_name: 'Fixture Team 009')
      FactoryBot.create(:swimmer, complete_name: 'FIXTUREZQ064 PIPELINE', last_name: 'FIXTUREZQ064', first_name: 'PIPELINE',
                                  year_of_birth: 1980, gender_type: GogglesDb::GenderType.male)

      result = described_class.new(pipeline:).call
      expect(codes(result.errors)).to contain_exactly('existing_team_name', 'existing_swimmer_name')
      expect(result.errors.find { |row| row[:code] == 'existing_team_name' }[:message]).to include("team #{team.id}")

      relaxed = described_class.new(pipeline:, create_anyway: true).call
      expect(relaxed).to be_ok
      expect(codes(relaxed.warnings)).to contain_exactly('existing_team_name', 'existing_swimmer_name')
    end

    # (0.20.42) the commit creates the canonical team only (DataFix::TeamAliases)
    context 'with a key the commit joins to another one' do
      let(:whole) { 'ZZ Gamma Nuoto Master Club' }
      let(:cut) { 'ZZ Gamma Nuoto Master Clu' }
      let!(:cut_named_team) { FactoryBot.create(:team, name: cut, editable_name: cut) }

      def preflight_with(whole_team_id, **cut_extra)
        teams = [{ 'key' => whole, 'name' => whole, 'editable_name' => whole, 'team_id' => whole_team_id },
                 { 'key' => cut, 'name' => cut, 'editable_name' => cut, 'team_id' => nil }.merge(cut_extra)]
        PhaseFileManager.new(pipeline.phase_path(2)).write!(data: pipeline.phase_data(2).merge('teams' => teams), meta: {})
        described_class.new(pipeline: pipeline.reload!).call
      end

      it 'does not look up its name when its group is bound to a DB team (nothing is created)' do
        result = preflight_with(FactoryBot.create(:team).id, 'alias_of' => whole)
        expect(codes(result.errors)).not_to include('existing_team_name')
      end

      it 'still looks up its name when its group is new: the DB may hold the team under that name' do
        hit = preflight_with(nil).errors.find { |row| row[:code] == 'existing_team_name' }
        expect(hit[:message]).to include("#{cut} (team #{cut_named_team.id})")
      end
    end
  end

  it 'warns about a team score without a Phase 2 team' do
    write_later_phases(programs: [program])
    data = pipeline.phase_data(2).merge('team_scores' => [{ 'team_key' => 'Gone Team', 'rank' => 1 }])
    PhaseFileManager.new(pipeline.phase_path(2)).write!(data:, meta: {})
    result = described_class.new(pipeline: pipeline.reload!).call
    expect(codes(result.warnings)).to eq(['team_score_without_team'])
  end

  describe 'the badge team changes (DataFix::BadgeTeamChange)' do
    let(:season) { GogglesDb::Season.find(242) }
    let(:old_team) { FactoryBot.create(:team) }
    let(:swimmer) { FactoryBot.create(:swimmer) }
    let(:team_key) { 'Preflight New Team QZX' }
    let(:swimmer_key) { "M|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}" }
    let!(:old_badge) do
      FactoryBot.create(:badge, swimmer:, season:, team: old_team, team_affiliation: FactoryBot.create(:team_affiliation, team: old_team, season:),
                                category_type: GogglesDb::CategoryType.where(season_id: season.id, relay: false).first)
    end
    let(:badge_entry) do
      { 'swimmer_key' => swimmer_key, 'team_key' => team_key, 'season_id' => season.id, 'swimmer_id' => swimmer.id, 'team_id' => nil,
        'badge_id' => nil }
    end

    before(:each) { write_later_phases(programs: [program]) }

    def write_badges!(badges)
      phase2 = pipeline.phase_data(2)
      phase2 = phase2.merge('teams' => Array(phase2['teams']) + [{ 'key' => team_key, 'name' => team_key, 'team_id' => nil }])
      PhaseFileManager.new(pipeline.phase_path(2)).write!(data: phase2, meta: {})
      PhaseFileManager.new(pipeline.phase_path(3)).write!(data: pipeline.phase_data(3).merge('badges' => badges), meta: {})
      pipeline.reload!
    end

    it 'warns about the unconfirmed team changes (the default action applies at commit)' do
      write_badges!([badge_entry])
      result = described_class.new(pipeline:).call
      expect(result).to be_ok
      warning = result.warnings.find { |row| row[:code] == 'badge_team_changes_unconfirmed' }
      expect(warning).to include(count: 1, phase: 3)
    end

    it 'says nothing about a confirmed team change' do
      detection = DataFix::BadgeTeamChange.detect_all(badges: [badge_entry], team_id_by_key: { team_key => nil }, season_id: season.id,
                                                      meeting_id: nil, source_path: pipeline.source_path).values.first
      DataFix::BadgeTeamChange.store_choice!(badge_entry, detection:, action: 'create')
      write_badges!([badge_entry])
      result = described_class.new(pipeline:).call
      expect(codes(result.errors + result.warnings)).not_to include('badge_team_changes_unconfirmed', 'badge_team_choice_stale')
    end

    def store_choice!(action)
      detection = DataFix::BadgeTeamChange.detect_all(badges: [badge_entry], team_id_by_key: { team_key => nil }, season_id: season.id,
                                                      meeting_id: nil, source_path: pipeline.source_path).values.first
      DataFix::BadgeTeamChange.store_choice!(badge_entry, detection:, action:)
      write_badges!([badge_entry])
    end

    def expect_stale_choice_error
      result = described_class.new(pipeline:).call
      error = result.errors.find { |row| row[:code] == 'badge_team_choice_stale' }
      expect(error).to include(count: 1, phase: 3, details: [swimmer_key])
      expect(codes(result.warnings)).not_to include('badge_team_changes_unconfirmed')
    end

    it "reports a stored 'move' made stale (the old badge is no longer movable)" do
      store_choice!('move')
      FactoryBot.create(:meeting_relay_swimmer, badge: old_badge, swimmer:)
      expect_stale_choice_error
    end

    it "reports a stored 'create' made stale (another season badge appeared): never the default instead" do
      store_choice!('create')
      other_team = FactoryBot.create(:team)
      FactoryBot.create(:badge, swimmer:, season:, team: other_team, team_affiliation: FactoryBot.create(:team_affiliation, team: other_team, season:),
                                category_type: old_badge.category_type)
      expect_stale_choice_error
    end
  end

  describe 'the staging rules version' do
    def write_phase5_meta!(populate)
      payload = JSON.parse(File.read(pipeline.phase_path(5)))
      payload['_meta'] = { 'populate' => populate }
      File.write(pipeline.phase_path(5), JSON.generate(payload))
      pipeline.reload!
    end

    before(:each) do
      write_later_phases(programs: [program])
      FactoryBot.create(:data_import_meeting_individual_result, phase_file_path: pipeline.source_path)
    end

    it 'reports individual results staged by older binding rules (phase 5 to rebuild)' do
      write_phase5_meta!('binding_version' => 1)
      error = described_class.new(pipeline:).call.errors.find { |row| row[:code] == 'staging_outdated' }
      expect(error).to include(phase: 5)
      expect(error[:message]).to include("v#{Import::Phase5Populator::BINDING_VERSION}")
    end

    it 'accepts results staged by the current rules' do
      write_phase5_meta!('binding_version' => Import::Phase5Populator::BINDING_VERSION)
      expect(codes(described_class.new(pipeline:).call.errors)).not_to include('staging_outdated')
    end
  end

  # (F5, review of 0.20.36) Phases 3 and 5 built with other team groups than Phase 2 gives now: the commit would put a
  # club's results on another team, or roll back on swimmer keys Phase 3 no longer has
  describe 'the team groups (DataFix::TeamAliases)' do
    before(:each) do
      write_later_phases(programs: [program])
      [3, 5].each { |phase| pipeline.restamp!(phase, keys: DataFix::Pipeline::Digests::INPUT_KEYS_BY_PHASE.fetch(phase)) }
    end

    def join_two_new_keys!
      data = pipeline.phase_data(2).deep_dup
      data['teams'] += [{ 'key' => 'ZZ Polisportiva Fantasia Acquatica', 'team_id' => nil },
                        { 'key' => 'ZZ Polisportiva Fantasia Acquat', 'team_id' => nil }]
      PhaseFileManager.new(pipeline.phase_path(2)).write!(data:, meta: { 'generator' => 'spec' })
      pipeline.reload!
    end

    it 'is an error when Phase 3 or 5 was built with other team groups' do
      join_two_new_keys!
      error = described_class.new(pipeline:).call.errors.find { |row| row[:code] == 'team_groups_outdated' }
      expect(error).to include(phase: 3)
      expect(error[:message]).to include('3', '5')
    end

    it 'is no error with the groups the phases were built with' do
      expect(codes(described_class.new(pipeline:).call.errors)).not_to include('team_groups_outdated')
    end
  end

  describe 'PDF-extracted sources' do
    def write_source_meta!(meta)
      source = JSON.parse(File.read(pipeline.source_path))
      File.write(pipeline.source_path, JSON.generate(source.merge('_meta' => meta)))
      pipeline.reload!
    end

    before(:each) { write_later_phases(programs: [program]) }

    it 'refuses a PDF extraction written before the outcome markers (extract the PDF again)' do
      write_source_meta!('source' => 'pdf_profile', 'profile' => 'fin')
      error = described_class.new(pipeline:).call.errors.find { |row| row[:code] == 'pdf_extraction_outdated' }
      expect(error).to include(phase: 5)
      expect(error[:message]).to include("current v#{PdfResults::Lt4Writer::WRITER_VERSION}")
    end

    it 'accepts a PDF extraction of the current writer, and any source that is not a PDF extraction' do
      write_source_meta!('source' => 'pdf_profile', 'writer_version' => PdfResults::Lt4Writer::WRITER_VERSION)
      expect(codes(described_class.new(pipeline:).call.errors)).not_to include('pdf_extraction_outdated')
      write_source_meta!('source' => 'crawler')
      expect(codes(described_class.new(pipeline:).call.errors)).not_to include('pdf_extraction_outdated')
    end
  end

  # (0.10.124: a snapshot older than the current version is refused as outdated before its plan is built, as
  # Import::Committers::Main refuses it)
  it 'reports an outdated overwrite selection (saved by an older version)' do
    write_later_phases(programs: [program])
    payload = JSON.parse(File.read(pipeline.phase_path(5)))
    snapshot = { 'version' => 2, 'candidates' => [{ 'id' => 1, 'selected' => true }] }
    payload['_meta'] = { 'individual_result_overwrite' => { 'enabled' => true, 'snapshot' => snapshot } }
    File.write(pipeline.phase_path(5), JSON.generate(payload))
    errors = described_class.new(pipeline: pipeline.reload!).call.errors
    expect(codes(errors)).to eq(['overwrite_snapshot_outdated'])
    expect(errors.first[:message]).to include("(v2, current v#{DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION})")
  end

  it 'reports a stale overwrite selection of the current version' do
    write_later_phases(programs: [program])
    payload = JSON.parse(File.read(pipeline.phase_path(5)))
    snapshot = { 'version' => DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION,
                 'candidates' => [{ 'id' => 1, 'action' => 'correct', 'target_state' => 'target_unbound', 'meeting_program_id' => 1,
                                    'swimmer_id' => 1, 'team_id' => 1, 'minutes' => 0, 'seconds' => 30, 'hundredths' => 0 }] }
    payload['_meta'] = { 'individual_result_overwrite' => { 'correction_enabled' => true, 'snapshot' => snapshot } }
    File.write(pipeline.phase_path(5), JSON.generate(payload))
    expect(codes(described_class.new(pipeline: pipeline.reload!).call.errors)).to eq(['overwrite_snapshot_invalid'])
  end

  describe 'the re-import gates (0.10.124): outdated snapshot, referenced deletions, stale ranks' do
    def store_overwrite!(block)
      payload = JSON.parse(File.read(pipeline.phase_path(5)))
      payload['_meta'] = { 'individual_result_overwrite' => block }
      File.write(pipeline.phase_path(5), JSON.generate(payload))
      pipeline.reload!
    end

    def add_season_score!(result)
      GogglesDb::MeetingIndividualResult.connection.execute(
        'INSERT INTO `swimmer_season_scores` (`meeting_individual_result_id`, `badge_id`, `event_type_id`, `score`, `created_at`, `updated_at`) ' \
        "VALUES (#{result.id}, #{result.badge_id}, #{result.meeting_program.meeting_event.event_type_id}, 800, NOW(), NOW())"
      )
    end

    def stage!(name, seconds, rank:)
      GogglesDb::DataImportMeetingIndividualResult.create!(
        import_key: "1-50SL-#{category_code}-M/M|#{name}|Ugo|1980|ZZ Team", phase_file_path: pipeline.source_path,
        swimmer_key: "M|#{name}|Ugo|1980|ZZ Team", meeting_program_key: "1-50SL-#{category_code}-M", minutes: 0, seconds:, hundredths: 0, rank:
      )
    end

    before(:each) { write_later_phases(programs: [program]) }

    it 'says nothing about an outdated snapshot with both modes off (the commit ignores the block, as Main does)' do
      store_overwrite!('correction_enabled' => false, 'purge_enabled' => false, 'snapshot' => { 'version' => 4, 'candidates' => [] })
      expect(codes(described_class.new(pipeline:).call.errors)).to be_empty
    end

    it 'reports the deletions and merge sources still referenced by a season score or a record (Main would roll back)' do
      deleted, merged, free = FactoryBot.create_list(:meeting_individual_result, 3)
      add_season_score!(deleted)
      FactoryBot.create(:individual_record, meeting_individual_result: merged)
      store_overwrite!('correction_enabled' => true, 'purge_enabled' => true,
                       'snapshot' => { 'version' => DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION, 'candidates' => [] })
      allow(DataFix::IndividualResultOverwriteReconciler).to receive(:commit_plan_for)
        .and_return('delete_ids' => [deleted.id, free.id], 'merge_targets' => { merged.id.to_s => { 'import_key' => 'k' } }, 'reassign_targets' => {})

      error = described_class.new(pipeline:).call.errors.find { |row| row[:code] == 'overwrite_deletions_referenced' }

      expect(error).to include(count: 2, phase: 5, details: [deleted.id, merged.id].sort)
      expect(error[:message]).to include("result #{deleted.id}: swimmer_season_scores 1", "result #{merged.id}: individual_records 1")
      expect(error[:message]).not_to include("result #{free.id}:")
    end

    it 'accepts deletions nothing references' do
      free = FactoryBot.create(:meeting_individual_result)
      store_overwrite!('correction_enabled' => true, 'purge_enabled' => true,
                       'snapshot' => { 'version' => DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION, 'candidates' => [] })
      allow(DataFix::IndividualResultOverwriteReconciler).to receive(:commit_plan_for)
        .and_return('delete_ids' => [free.id], 'merge_targets' => {}, 'reassign_targets' => {})
      expect(codes(described_class.new(pipeline:).call.errors)).to be_empty
    end

    it 'reports staged ranks out of date with the times (rebuild Step 5), and accepts them once the rank step ran', :aggregate_failures do
      stage!('AAA', 31, rank: 1)
      stage!('BBB', 30, rank: 2)
      error = described_class.new(pipeline:).call.errors.find { |row| row[:code] == 'ranks_stale' }
      expect(error).to include(phase: 5)
      expect(error[:message]).to include('rebuild Step 5')

      Import::Phase5Steps::ProgramRanks.refresh!(pipeline)
      expect(codes(described_class.new(pipeline: pipeline.reload!).call.errors)).not_to include('ranks_stale')
    end
  end
end

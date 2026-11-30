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

  it 'reports the unresolvable individual categories and genders (relays only warned)' do
    write_later_phases(programs: [program(category: 'ZZZ'), program(gender: '?'), program(category: 'WHAT', relay: true)],
                       events: [{ 'key' => '50SL', 'session_order' => 1 }])
    result = described_class.new(pipeline:).call
    expect(codes(result.errors)).to contain_exactly('category_unresolved', 'gender_unresolved')
    expect(codes(result.warnings)).to eq(['relay_category_unresolved'])
  end

  it 'reports a FIN event already linked to another meeting' do
    write_later_phases(programs: [program])
    calendar = FactoryBot.create(:calendar, season_id: 242)
    calendar.update_columns(results_code: '990001', meeting_id: 1) # rubocop:disable Rails/SkipsModelValidations
    expect(codes(described_class.new(pipeline:).call.errors)).to eq(['fin_link_conflict'])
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

  it 'reports a stale overwrite selection' do
    write_later_phases(programs: [program])
    payload = JSON.parse(File.read(pipeline.phase_path(5)))
    snapshot = { 'version' => 2, 'candidates' => [{ 'id' => 1, 'selected' => true }] }
    payload['_meta'] = { 'individual_result_overwrite' => { 'enabled' => true, 'snapshot' => snapshot } }
    File.write(pipeline.phase_path(5), JSON.generate(payload))
    expect(codes(described_class.new(pipeline: pipeline.reload!).call.errors)).to eq(['overwrite_snapshot_invalid'])
  end
end

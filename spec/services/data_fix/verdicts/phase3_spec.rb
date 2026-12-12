# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::Verdicts::Phase3 do
  let(:tmp_dir) { Dir.mktmpdir('verdict3-') }
  let(:season) do
    FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_UISP_ID, begin_date: Date.current - 2.years,
                               end_date: Date.current - 1.year)
  end
  let(:category) { FactoryBot.create(:category_type, season:, code: 'M30', age_begin: 30, age_end: 34) }
  let(:meeting) { FactoryBot.create(:meeting, season:) }
  let(:old_team) { FactoryBot.create(:team) }
  let(:swimmer) { FactoryBot.create(:swimmer) }
  let(:source) { File.join(FileUtils.mkdir_p(File.join(tmp_dir, season.id.to_s)).first, 'verdict3-lt4.json') }
  let(:swimmer_key) { "M|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|Ita 12001 ssd" }
  let(:badge_entry) do
    { 'swimmer_key' => swimmer_key, 'team_key' => 'Ita 12001 ssd', 'season_id' => season.id, 'swimmer_id' => swimmer.id,
      'team_id' => nil, 'badge_id' => nil }
  end
  let(:swimmer_row) do
    { 'key' => swimmer_key, 'swimmer_id' => swimmer.id, 'match_percentage' => 100.0, 'confirmed' => true, 'gender_type_code' => 'M',
      'year_of_birth' => swimmer.year_of_birth, 'category_type_id' => category.id, 'fuzzy_matches' => [] }
  end

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  before(:each) do
    affiliation = FactoryBot.create(:team_affiliation, team: old_team, season:)
    old_badge = FactoryBot.create(:badge, swimmer:, season:, category_type: category, team: old_team, team_affiliation: affiliation)
    health_add_mir(meeting, badge: old_badge)
    File.write(source, JSON.generate('layoutType' => 4))
    write_phase(1, { 'id' => meeting.id, 'season_id' => season.id })
    write_phase(2, { 'teams' => [{ 'key' => 'Ita 12001 ssd', 'name' => 'Ita 12001 ssd', 'team_id' => nil, 'fuzzy_matches' => [] }] })
  end

  def write_phase(phase, data)
    PhaseFileManager.new(source.sub('.json', "-phase#{phase}.json")).write!(data:, meta: { 'generator' => 'spec' })
  end

  def verdict_for(badge)
    write_phase(3, { 'season_id' => season.id, 'swimmers' => [swimmer_row], 'badges' => [badge] })
    pipeline = DataFix::Pipeline.for(source, progress: Import::Progress::Null.new)
    pipeline.relay_enrichment_count = 0
    described_class.new(pipeline).call
  end

  it 'sends a pending badge team change to review, even for a confirmed swimmer' do
    verdict = verdict_for(badge_entry)
    expect(verdict).to be_review
    expect(verdict.issues).to include(include('code' => 'badge_team_changes', 'level' => 'review', 'count' => 1, 'details' => [swimmer_key]))
    expect(verdict.issues).to include(include('code' => 'swimmers_review', 'count' => 1))
    expect(verdict.counts).to include('badge_team_changes' => 1, 'badge_moves' => 1, 'review' => 1)
  end

  it "is clean once the operator's choice is stored, counting the moves" do
    detection = DataFix::BadgeTeamChange.detect_all(badges: [badge_entry], team_id_by_key: { 'Ita 12001 ssd' => nil }, season_id: season.id,
                                                    meeting_id: meeting.id, source_path: source).values.first
    DataFix::BadgeTeamChange.store_choice!(badge_entry, detection:, action: 'create')
    verdict = verdict_for(badge_entry)
    expect(verdict).to be_clean
    expect(verdict.counts).to include('badge_team_changes' => 1, 'badge_moves' => 0)

    DataFix::BadgeTeamChange.store_choice!(badge_entry, detection:, action: 'move')
    expect(verdict_for(badge_entry).counts).to include('badge_team_changes' => 1, 'badge_moves' => 1)
  end

  it 'counts no team change when the swimmer has no other season badge' do
    verdict = verdict_for(badge_entry.merge('swimmer_id' => FactoryBot.create(:swimmer).id))
    expect(verdict).to be_clean
    expect(verdict.counts).to include('badge_team_changes' => 0, 'badge_moves' => 0)
  end

  # Meeting 20158: twins of one team both bound to the existing twin's id.
  describe 'an existing swimmer id held by two different swimmers of the source (0.20.6)' do
    let(:twin) { FactoryBot.create(:swimmer) }
    let(:andrea_key) { "M|#{twin.last_name}|ANDREA|2002|Ita 12001 ssd" }
    let(:matteo_key) { "M|#{twin.last_name}|MATTEO|2002|Ita 12001 ssd" }

    def twin_row(key, percentage, confirmed)
      { 'key' => key, 'swimmer_id' => twin.id, 'match_percentage' => percentage, 'confirmed' => confirmed, 'gender_type_code' => 'M',
        'year_of_birth' => 2002, 'category_type_id' => category.id, 'fuzzy_matches' => [] }
    end

    def verdict_with(*rows)
      write_phase(3, { 'season_id' => season.id, 'swimmers' => rows, 'badges' => [] })
      pipeline = DataFix::Pipeline.for(source, progress: Import::Progress::Null.new)
      pipeline.relay_enrichment_count = 0
      described_class.new(pipeline).call
    end

    it 'asks for a review naming the keys while one of them is not confirmed' do
      verdict = verdict_with(twin_row(andrea_key, 100.0, nil), twin_row(matteo_key, 100.0, nil))

      expect(verdict).to be_review
      expect(verdict.issues).to include(include('code' => 'shared_swimmer_ids', 'level' => 'review', 'count' => 1,
                                                'details' => ["#{twin.id}: #{andrea_key} + #{matteo_key}"]))
    end

    it 'is clean once the operator confirmed every card of the group (one swimmer printed under two names)' do
      expect(verdict_with(twin_row(andrea_key, 100.0, true), twin_row(matteo_key, 100.0, true))).to be_clean
    end

    it 'does not count two keys of the same swimmer' do
      verdict = verdict_with(twin_row(andrea_key, 100.0, nil), twin_row("|#{twin.last_name}|ANDREA|2002|Ita 12001 ssd", 100.0, nil))
      expect(verdict.issues.pluck('code')).not_to include('shared_swimmer_ids')
    end
  end

  # Meeting 20186: a team name cut at two widths ('All Round Sport & Wellne' on the relay rows, '... Wellnes' on the
  # individual ones), both bound to one team in Step 2: two keys of one swimmer.
  describe 'one swimmer under two spellings of the same Phase 2 team (0.20.12)' do
    let(:team) { FactoryBot.create(:team) }
    let(:last_name) { FFaker::NameIT.last_name.upcase }
    let(:first_name) { FFaker::NameIT.first_name }
    let(:short_key) { "F|#{last_name}|#{first_name}|2006|All Round Sport & Wellne" }
    let(:long_key) { "F|#{last_name}|#{first_name}|2006|All Round Sport & Wellnes" }

    before(:each) do
      teams = ['All Round Sport & Wellne', 'All Round Sport & Wellnes'].map do |key|
        { 'key' => key, 'name' => 'All Round Sport & Wellnes', 'team_id' => team.id, 'fuzzy_matches' => [] }
      end
      write_phase(2, { 'teams' => teams })
    end

    def row(key, swimmer_id)
      { 'key' => key, 'swimmer_id' => swimmer_id, 'match_percentage' => swimmer_id ? 100.0 : 0.0, 'confirmed' => nil, 'gender_type_code' => 'F',
        'year_of_birth' => 2006, 'category_type_id' => category.id, 'complete_name' => "#{last_name} #{first_name}", 'last_name' => last_name,
        'first_name' => first_name, 'fuzzy_matches' => [] }
    end

    def verdict_with(*rows)
      write_phase(3, { 'season_id' => season.id, 'swimmers' => rows, 'badges' => [] })
      pipeline = DataFix::Pipeline.for(source, progress: Import::Progress::Null.new)
      pipeline.relay_enrichment_count = 0
      described_class.new(pipeline).call
    end

    it 'counts and lists a new swimmer once' do
      verdict = verdict_with(row(short_key, nil), row(long_key, nil))

      expect(verdict.counts).to include('swimmers' => 2, 'new' => 1)
      expect(verdict.new_entities['swimmers'].size).to eq(1)
    end

    it 'does not ask to review an existing id held by both keys' do
      bound = FactoryBot.create(:swimmer).id
      verdict = verdict_with(row(short_key, bound), row(long_key, bound))

      expect(verdict.issues.pluck('code')).not_to include('shared_swimmer_ids')
    end

    it 'still asks when the two spellings are bound to two different teams' do
      write_phase(2, { 'teams' => [{ 'key' => 'All Round Sport & Wellne', 'team_id' => team.id, 'fuzzy_matches' => [] },
                                   { 'key' => 'All Round Sport & Wellnes', 'team_id' => FactoryBot.create(:team).id, 'fuzzy_matches' => [] }] })
      bound = FactoryBot.create(:swimmer).id

      expect(verdict_with(row(short_key, bound), row(long_key, bound)).issues.pluck('code')).to include('shared_swimmer_ids')
    end
  end
end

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
end

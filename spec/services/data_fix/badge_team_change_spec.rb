# frozen_string_literal: true

require 'rails_helper'

# The badge team change of a Data-Fix import (the meeting 20144 incident): a swimmer whose Phase 3 badge targets a
# team (often a new one) while the swimmer already holds a badge of the import season on another team.
RSpec.describe DataFix::BadgeTeamChange do
  # A season no GoggleCup can provision (not MASFIN), as in the BadgeReferences spec.
  let(:season) do
    FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_UISP_ID, begin_date: Date.current - 2.years,
                               end_date: Date.current - 1.year)
  end
  let(:category) { FactoryBot.create(:category_type, season:, code: 'M30', age_begin: 30, age_end: 34) }
  let(:meeting) { FactoryBot.create(:meeting, season:) }
  let(:old_team) { FactoryBot.create(:team, name: 'Vita ssd', editable_name: 'Vita ssd') }
  let(:swimmer) { FactoryBot.create(:swimmer) }
  let(:source_path) { '/data/results.new/262/2026-11-08-trofeo-lt4.json' }
  let(:team_key) { 'Ita 12001 ssd' }
  let(:swimmer_key) { "M|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|#{team_key}" }
  let(:entry) do
    { 'swimmer_key' => swimmer_key, 'team_key' => team_key, 'season_id' => season.id, 'swimmer_id' => swimmer.id,
      'team_id' => nil, 'category_type_code' => 'M30', 'badge_id' => nil }
  end
  let(:key) { "#{swimmer_key}|#{team_key}" }

  def badge_on(team, swimmer: self.swimmer, season: self.season, category: self.category)
    affiliation = GogglesDb::TeamAffiliation.find_by(team_id: team.id, season_id: season.id) ||
                  FactoryBot.create(:team_affiliation, team:, season:)
    FactoryBot.create(:badge, swimmer:, season:, category_type: category, team:, team_affiliation: affiliation)
  end

  def detect(badges: [entry], team_ids: { team_key => nil }, meeting_id: meeting.id, **options)
    described_class.detect_all(badges:, team_id_by_key: team_ids, season_id: season.id, meeting_id:, source_path:, **options)
  end

  describe '.key_for / .team_id_by_key' do
    it 'keys a badge entry by swimmer key and team key, and maps the Phase 2 team keys to their ids (nil = new)' do
      expect(described_class.key_for(entry)).to eq(key)
      phase2 = { 'teams' => [{ 'key' => 'A', 'team_id' => 12 }, { 'key' => 'B', 'team_id' => nil }, { 'key' => 'A', 'team_id' => 99 }] }
      expect(described_class.team_id_by_key(phase2)).to eq('A' => 12, 'B' => nil)
      expect(described_class.team_id_by_key(nil)).to eq({})
    end
  end

  describe '.detect_all' do
    it 'finds no change without a badge in the import season, with only a previous-season badge or with the exact badge' do
      expect(detect).to eq({})

      previous = FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_UISP_ID, begin_date: Date.current - 4.years,
                                            end_date: Date.current - 3.years)
      badge_on(old_team, season: previous, category: FactoryBot.create(:category_type, season: previous, code: 'M30'))
      expect(detect).to eq({})

      target = FactoryBot.create(:team)
      badge_on(old_team)
      badge_on(target)
      expect(detect(team_ids: { team_key => target.id })).to eq({})
    end

    it 'finds a movable badge used only by this meeting: default move' do
      old_badge = badge_on(old_team)
      2.times { health_add_mir(meeting, badge: old_badge) }

      detection = detect(team_name_by_key: { team_key => 'Ita 12001 ssd' })[key]
      expect(detection).to include(
        'swimmer_key' => swimmer_key, 'team_key' => team_key, 'swimmer_id' => swimmer.id, 'season_id' => season.id,
        'to_team_id' => nil, 'to_team_name' => 'Ita 12001 ssd', 'candidate_badge_ids' => [old_badge.id],
        'from_badge_id' => old_badge.id, 'from_team_id' => old_team.id, 'from_team_name' => 'Vita ssd',
        'from_team_affiliation_id' => old_badge.team_affiliation_id, 'from_category_type_id' => category.id,
        'meeting_results' => 2, 'references' => {}, 'goggle_cups' => [], 'blockers' => [], 'movable' => true,
        'default_action' => 'move', 'choice' => nil, 'choice_stale' => false, 'action' => 'move', 'resolved' => false
      )
      expect(detection['candidates']).to eq([{ 'badge_id' => old_badge.id, 'team_id' => old_team.id, 'team_name' => 'Vita ssd', 'category_code' => 'M30' }])
    end

    describe 'a badge used elsewhere (not movable, default create)' do
      let!(:old_badge) { badge_on(old_team).tap { |badge| health_add_mir(meeting, badge:) } }

      it 'is blocked by a result of another meeting' do
        health_add_mir(FactoryBot.create(:meeting, season:), badge: old_badge)
        expect(detect[key]).to include('blockers' => ['used_elsewhere'], 'movable' => false, 'default_action' => 'create',
                                       'action' => 'create', 'meeting_results' => 1, 'references' => { 'meeting_individual_results' => 1 })
      end

      it 'is blocked by a relay swimmer (even of this meeting) and by an entry' do
        FactoryBot.create(:meeting_relay_swimmer, badge: old_badge)
        FactoryBot.create(:meeting_entry, badge: old_badge)
        expect(detect[key]).to include('blockers' => ['used_elsewhere'], 'movable' => false,
                                       'references' => { 'meeting_relay_swimmers' => 1, 'meeting_entries' => 1 })
      end
    end

    it "ignores this meeting's results and this source's staged results, not another source's" do
      old_badge = badge_on(old_team)
      health_add_mir(meeting, badge: old_badge)
      FactoryBot.create(:data_import_meeting_individual_result, badge_id: old_badge.id, phase_file_path: source_path,
                                                                swimmer_key:, team_key:)
      expect(detect[key]).to include('blockers' => [], 'movable' => true)

      FactoryBot.create(:data_import_meeting_individual_result, badge_id: old_badge.id, phase_file_path: '/data/other-lt4.json')
      expect(detect[key]).to include('blockers' => ['used_elsewhere'],
                                     'references' => { 'data_import_meeting_individual_results' => 1 })
    end

    it 'blocks the move when a GoggleCup of the old team enlists the swimmer for the MASFIN season' do
      masfin_season = GogglesDb::Season.for_season_type(GogglesDb::SeasonType.mas_fin).order(:id).detect do |candidate|
        year = candidate.championship_year
        year && GogglesDb::GogglesCup::BadgeProvisioner.target_season(year)&.id == candidate.id
      end
      masfin_category = GogglesDb::CategoryType.where(season_id: masfin_season.id, relay: false).first
      old_badge = badge_on(old_team, season: masfin_season, category: masfin_category)
      cup = FactoryBot.create(:goggle_cup, team: old_team, season_year: masfin_season.championship_year,
                                           description: "Spec cup #{SecureRandom.hex(4)}", swimmers_ids: "1,#{swimmer.id}")
      masfin_meeting = FactoryBot.create(:meeting, season: masfin_season)
      health_add_mir(masfin_meeting, badge: old_badge)

      detection = described_class.detect_all(badges: [entry.merge('season_id' => masfin_season.id)], team_id_by_key: { team_key => nil },
                                             season_id: masfin_season.id, meeting_id: masfin_meeting.id, source_path:)[key]
      expect(detection).to include('blockers' => ['goggle_cup'], 'movable' => false, 'default_action' => 'create',
                                   'goggle_cups' => [{ 'id' => cup.id, 'description' => cup.description }])
    end

    it 'reports two or more badges on other teams as ambiguous (no old badge)' do
      first = badge_on(old_team)
      second = badge_on(FactoryBot.create(:team))
      detection = detect[key]
      expect(detection).to include('blockers' => ['ambiguous'], 'from_badge_id' => nil, 'from_team_id' => nil, 'movable' => false,
                                   'candidate_badge_ids' => [first.id, second.id].sort, 'default_action' => 'create')
      expect(detection['candidates'].pluck('badge_id')).to eq([first.id, second.id].sort)
    end

    it 'defaults to create for a new meeting (no result of it can use the badge), keeping an unused badge movable' do
      badge_on(old_team)
      expect(detect(meeting_id: nil)[key]).to include('meeting_results' => 0, 'movable' => true, 'default_action' => 'create')
    end

    it 'blocks the move when this import uses the old badge for another row' do
      old_badge = badge_on(old_team)
      health_add_mir(meeting, badge: old_badge)
      other = { 'swimmer_key' => "#{swimmer_key}-bis", 'team_key' => 'Vita ssd', 'swimmer_id' => swimmer.id, 'team_id' => old_team.id,
                'badge_id' => old_badge.id }
      expect(detect(badges: [entry, other])[key]).to include('blockers' => ['used_by_this_import'], 'movable' => false)
      # (same through the target team of the other row, even before its badge_id is resolved)
      expect(detect(badges: [entry, other.merge('badge_id' => nil)])[key]).to include('blockers' => ['used_by_this_import'])
      # (only the requested keys are detected, but every row counts)
      expect(detect(badges: [entry, other], only_keys: [key]).keys).to eq([key])
      expect(detect(badges: [entry, other], only_keys: [key])[key]['blockers']).to eq(['used_by_this_import'])

      FactoryBot.create(:data_import_meeting_individual_result, badge_id: old_badge.id, phase_file_path: source_path,
                                                                swimmer_key: 'M|OTHER|Swimmer|1990|Vita ssd', team_key: 'Vita ssd')
      expect(detect[key]).to include('blockers' => ['used_by_this_import'])
    end

    it 'takes the target team from Phase 2 (by team key) over a stale badge team_id' do
      old_badge = badge_on(old_team)
      health_add_mir(meeting, badge: old_badge)
      stale = entry.merge('team_id' => old_team.id)
      expect(detect(badges: [stale])[key]).to include('from_badge_id' => old_badge.id, 'to_team_id' => nil)
      expect(detect(badges: [stale], team_ids: {})).to eq({})
      expect(detect(badges: [entry], team_ids: { team_key => old_team.id })).to eq({})
    end

    it 'skips rows without a swimmer id and works without a season' do
      badge_on(old_team)
      expect(detect(badges: [entry.merge('swimmer_id' => nil)])).to eq({})
      expect(described_class.detect_all(badges: [entry], team_id_by_key: {}, season_id: nil, meeting_id: nil, source_path:)).to eq({})
    end

    it 'runs a fixed number of batched queries, whatever the number of rows (one badge query)' do
      swimmers = FactoryBot.create_list(:swimmer, 3)
      rows = swimmers.map do |row_swimmer|
        health_add_mir(meeting, badge: badge_on(old_team, swimmer: row_swimmer))
        entry.merge('swimmer_key' => "M|#{row_swimmer.complete_name}|#{team_key}", 'swimmer_id' => row_swimmer.id)
      end

      detect(badges: rows) # (warm-up: model schemas and caches)
      one = primary_db_statements { detect(badges: rows.first(1)) }
      result = nil
      three = primary_db_statements { result = detect(badges: rows) }
      expect(result.size).to eq(3)
      expect(result.values.pluck('default_action')).to eq(%w[move move move])
      expect(three.size).to eq(one.size)
      expect(three.grep(/FROM `badges`/).size).to eq(1)
    end
  end

  describe 'the stored choice' do
    let!(:old_badge) { badge_on(old_team).tap { |badge| health_add_mir(meeting, badge:) } }

    it "stores the operator's choice with the facts it was made on, and applies it while they hold" do
      described_class.store_choice!(entry, detection: detect[key], action: 'create', user_id: 7)
      expect(entry['team_change_choice']).to include('action' => 'create', 'from_badge_id' => old_badge.id, 'from_team_id' => old_team.id,
                                                     'candidate_badge_ids' => [old_badge.id], 'to_team_key' => team_key,
                                                     'season_id' => season.id, 'user_id' => 7)
      expect(Time.iso8601(entry['team_change_choice']['chosen_at'])).to be_within(1.minute).of(Time.current)
      expect(detect[key]).to include('default_action' => 'move', 'action' => 'create', 'resolved' => true, 'choice_stale' => false,
                                     'choice' => entry['team_change_choice'])

      described_class.store_choice!(entry, detection: detect[key], action: 'move')
      expect(detect[key]).to include('action' => 'move', 'resolved' => true)
    end

    it 'ignores a stale choice (other facts) and a move that is no longer possible' do
      described_class.store_choice!(entry, detection: detect[key], action: 'create')
      entry['team_change_choice']['from_team_id'] = 999_999
      expect(detect[key]).to include('choice_stale' => true, 'resolved' => false, 'action' => 'move')

      described_class.store_choice!(entry, detection: detect[key], action: 'move')
      FactoryBot.create(:meeting_entry, badge: old_badge)
      expect(detect[key]).to include('choice_stale' => true, 'resolved' => false, 'movable' => false, 'action' => 'create')
    end

    it 'refuses an unknown action, a move of a badge that cannot move and a detection of another row' do
      detection = detect[key]
      expect { described_class.store_choice!(entry, detection:, action: 'merge') }.to raise_error(ArgumentError)
      expect { described_class.store_choice!(entry, detection: detection.merge('movable' => false), action: 'move') }.to raise_error(ArgumentError)
      expect { described_class.store_choice!(entry.merge('team_key' => 'Other'), detection:, action: 'create') }.to raise_error(ArgumentError)
      expect { described_class.store_choice!(entry, detection: nil, action: 'create') }.to raise_error(ArgumentError)
      expect(entry).not_to have_key('team_change_choice')
    end
  end

  describe '.from_phase_data / .for_pipeline' do
    let(:tmp_dir) { Dir.mktmpdir('badge-team-change-') }
    let(:pipeline_source) { File.join(FileUtils.mkdir_p(File.join(tmp_dir, season.id.to_s)).first, 'meeting-lt4.json') }
    let(:phase2) { { 'teams' => [{ 'key' => team_key, 'name' => 'ITA 12001 SSD', 'editable_name' => 'Ita 12001 ssd', 'team_id' => nil }] } }

    before(:each) do
      health_add_mir(meeting, badge: badge_on(old_team))
      File.write(pipeline_source, JSON.generate('layoutType' => 4))
    end

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    def write_phase(phase, data)
      PhaseFileManager.new(pipeline_source.sub('.json', "-phase#{phase}.json")).write!(data:, meta: { 'generator' => 'spec' })
    end

    it 'detects from the phase data, naming the new team from Phase 2' do
      detections = described_class.from_phase_data(phase2_data: phase2, phase3_data: { 'badges' => [entry] }, season_id: season.id,
                                                   meeting_id: meeting.id, source_path:)
      expect(detections[key]).to include('to_team_name' => 'Ita 12001 ssd', 'default_action' => 'move')
    end

    it 'reads the phase files, the season, the Phase 1 meeting and the source of a pipeline; nothing when a phase is missing' do
      write_phase(1, { 'id' => meeting.id, 'season_id' => season.id })
      write_phase(3, { 'season_id' => season.id, 'swimmers' => [], 'badges' => [entry] })
      pipeline = DataFix::Pipeline.for(pipeline_source, progress: Import::Progress::Null.new)
      expect(described_class.for_pipeline(pipeline)).to eq({})

      write_phase(2, phase2)
      detection = described_class.for_pipeline(pipeline.reload!)[key]
      expect(detection).to include('meeting_results' => 1, 'default_action' => 'move', 'to_team_name' => 'Ita 12001 ssd')
      expect(described_class.context_for(pipeline)).to include(season_id: season.id, meeting_id: meeting.id, source_path: pipeline_source)
    end
  end
end

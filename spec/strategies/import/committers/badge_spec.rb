# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Committers::Badge do
  let(:season) do
    FactoryBot.create(
      :season, season_type_id: GogglesDb::SeasonType::MAS_FIN_ID,
               begin_date: Date.new(2026, 10, 1), end_date: Date.new(2027, 9, 30)
    )
  end
  let(:m55) { FactoryBot.create(:category_type, season:, code: 'M55', age_begin: 55, age_end: 59) }
  let(:m60) { FactoryBot.create(:category_type, season:, code: 'M60', age_begin: 60, age_end: 64) }
  let(:categories_cache) { PdfResults::CategoriesCache.new(season, category_types: [m55, m60]) }
  let(:swimmer) { FactoryBot.create(:swimmer, year_of_birth: 1967) }
  let(:swimmer_key) { "M|#{swimmer.last_name}|#{swimmer.first_name}|1967|TEAM" }
  let(:header_date) { Date.new(2026, 11, 22) }
  let(:swimmer_committer) { Import::Committers::Swimmer.new(stats: {}, logger: nil, sql_log: []) }
  let(:team_committer) { Import::Committers::Team.new(stats: {}, logger: nil, sql_log: []) }
  let(:team_affiliation_committer) do
    Import::Committers::TeamAffiliation.new(team_committer:, season_id: season.id, stats: {}, logger: nil, sql_log: [])
  end
  let(:committer) do
    stats = {}
    sql_log = []
    swimmer_committer.store_id(swimmer_key, swimmer.id)
    described_class.new(
      swimmer_committer:, team_committer:, team_affiliation_committer:, categories_cache:,
      season_id: season.id, meeting: GogglesDb::Meeting.new(header_date:),
      stats:, logger: nil, sql_log:
    )
  end

  it 'uses the FIN Master season age when resolving a missing badge category' do
    expect(committer.resolve_category_type_id(swimmer_key)).to eq(m60.id)
  end

  it 'corrects the category of an existing FIN Master badge in place' do
    badge = FactoryBot.create(:badge, swimmer:, season:, category_type: m55)
    stats = Hash.new(0)
    committer.instance_variable_set(:@stats, stats)
    sql_log = []
    committer.instance_variable_set(:@sql_log, sql_log)
    committer.instance_variable_set(:@logger, double(log_success: true))

    result = committer.commit('swimmer_key' => swimmer_key, 'team_key' => 'TEAM', 'badge_id' => badge.id, 'category_type_id' => m60.id)

    expect(result).to eq(badge.id)
    expect(badge.reload.category_type_id).to eq(m60.id)
    expect(stats[:badges_updated]).to eq(1)
    expect(stats[:badge_categories_updated]).to eq(1)
    expect(sql_log.join).to include('category_type_id')
  end

  it 'does not correct the category of an existing badge outside FIN Master seasons' do
    other_season = FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_CSI_ID)
    badge = FactoryBot.create(:badge, swimmer:, season: other_season, category_type: m55)
    stats = Hash.new(0)
    committer.instance_variable_set(:@stats, stats)
    categories_cache = PdfResults::CategoriesCache.new(other_season, category_types: [m55, m60])
    committer.categories_cache = categories_cache

    committer.commit('swimmer_key' => swimmer_key, 'team_key' => 'TEAM', 'badge_id' => badge.id, 'category_type_id' => m60.id)

    expect(badge.reload.category_type_id).to eq(m55.id)
    expect(stats[:badge_categories_updated]).to eq(0)
  end

  context 'when the age cannot be computed' do
    let(:header_date) { nil }

    it 'raises a descriptive error' do
      expect { committer.resolve_category_type_id(swimmer_key) }
        .to raise_error(StandardError, /Unable to compute category age/)
    end
  end

  # The badge team change of a Data-Fix import (meeting 20144): the old season badge of the swimmer changes team in
  # place (DataFix::BadgeTeamChange, effective action 'move').
  describe '#move_team!' do
    let(:old_team) { FactoryBot.create(:team) }
    let(:old_affiliation) { FactoryBot.create(:team_affiliation, team: old_team, season:) }
    let(:new_team) { FactoryBot.create(:team) }
    let(:new_affiliation) { FactoryBot.create(:team_affiliation, team: new_team, season:) }
    let(:meeting) { FactoryBot.create(:meeting, season:) }
    let!(:old_badge) do
      FactoryBot.create(:badge, swimmer:, season:, team: old_team, team_affiliation: old_affiliation, category_type: m55)
    end
    let(:stats) { Hash.new(0).tap { |hash| hash[:errors] = [] } }
    let(:sql_log) { [] }
    let(:logger) { instance_double(Import::PhaseCommitLogger, log_success: true, log_error: true) }

    before(:each) do
      committer.instance_variable_set(:@stats, stats)
      committer.instance_variable_set(:@sql_log, sql_log)
      committer.instance_variable_set(:@logger, logger)
      team_committer.store_id(team_key, new_team.id)
      team_affiliation_committer.store_id(team_key, new_affiliation.id, team_id: new_team.id, season_id: season.id)
      health_add_mir(meeting, badge: old_badge)
    end

    def team_key = 'Ita 12001 ssd'
    def source_path = '/data/results.new/262/2026-11-08-trofeo-lt4.json'

    def badge_hash
      { 'swimmer_key' => swimmer_key, 'team_key' => team_key, 'season_id' => season.id, 'swimmer_id' => swimmer.id,
        'team_id' => nil, 'category_type_id' => m60.id, 'badge_id' => nil }
    end

    # (a DataFix::BadgeTeamChange detection with the effective action 'move')
    def detection
      { 'swimmer_key' => swimmer_key, 'team_key' => team_key, 'swimmer_id' => swimmer.id, 'season_id' => season.id,
        'to_team_id' => nil, 'from_badge_id' => old_badge.id, 'from_team_id' => old_team.id, 'action' => 'move' }
    end

    def move!
      committer.move_team!(badge_hash, detection:, meeting_id: meeting.id, phase_file_path: source_path)
    end

    it 'moves the badge to the target team in place, with its affiliation and the FIN Master category', :aggregate_failures do
      expect { expect(move!).to eq(old_badge.id) }.not_to change(GogglesDb::Badge.unscoped, :count)

      old_badge.reload
      expect(old_badge).to have_attributes(team_id: new_team.id, team_affiliation_id: new_affiliation.id, category_type_id: m60.id)
      expect(committer.resolve_id(swimmer_key, team_key)).to eq(old_badge.id)
      expect(stats).to include(badges_team_moved: 1, badges_updated: 1, badge_categories_updated: 1)
      expect(stats[:errors]).to be_empty
      expect(logger).to have_received(:log_success).with(hash_including(entity_type: 'Badge', entity_id: old_badge.id))
    end

    it 'logs a comment, then the replay guard, then the UPDATE of the badge', :aggregate_failures do
      move!

      expect(sql_log.size).to eq(3)
      comment, guard, update = sql_log
      expect(comment).to start_with('--')
      expect(comment).to include("badge #{old_badge.id}", "team #{old_team.id} -> #{new_team.id}", "meeting #{meeting.id}")
      expect(comment).not_to include("\n")
      expect(guard).to eq(Maintenance::BadgeReferences.move_guard_sql(old_badge, meeting_id: meeting.id, from_team_id: old_team.id))
      expect(update).to start_with('UPDATE `badges`')
      expect(update).to include("`team_id`=#{new_team.id}", "`team_affiliation_id`=#{new_affiliation.id}",
                                "`category_type_id`=#{m60.id}", "WHERE `id`=#{old_badge.id};")
    end

    it 'keeps the category outside FIN Master seasons' do
      other_season = FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_CSI_ID)
      committer.categories_cache = PdfResults::CategoriesCache.new(other_season, category_types: [m55, m60])
      move!

      expect(old_badge.reload).to have_attributes(team_id: new_team.id, category_type_id: m55.id)
      expect(stats).to include(badges_team_moved: 1, badges_updated: 1)
      expect(stats[:badge_categories_updated]).to eq(0)
      expect(sql_log.last).not_to include('category_type_id')
    end

    describe 'refusals (the commit rolls back)' do
      def expect_refusal(pattern)
        expect { move! }.to raise_error(StandardError, pattern)
        expect(stats[:errors].join).to match(pattern)
        expect(sql_log).to be_empty
        expect(old_badge.reload.team_affiliation_id).to eq(old_affiliation.id)
      end

      it 'refuses a badge no longer on the old team' do
        old_badge.update_columns(team_id: FactoryBot.create(:team).id) # rubocop:disable Rails/SkipsModelValidations
        expect_refusal(/no longer on team #{old_team.id}/)
      end

      it 'refuses a badge used by a result of another meeting' do
        health_add_mir(FactoryBot.create(:meeting, season:), badge: old_badge)
        expect_refusal(/used outside meeting #{meeting.id}: meeting_individual_results=1/)
      end

      it 'refuses a badge whose swimmer is enlisted in a GoggleCup of the old team' do
        cup = instance_double(GogglesDb::GoggleCup, id: 77, description: 'Spec cup')
        allow(Maintenance::BadgeReferences).to receive(:cups_for).and_return([cup])
        expect_refusal(/GoggleCup 77/)
      end

      it 'refuses when the swimmer already has a badge on the target team' do
        FactoryBot.create(:badge, swimmer:, season:, team: new_team, team_affiliation: new_affiliation, category_type: m60)
        expect_refusal(/already has a badge on team #{new_team.id}/)
      end

      it 'refuses a target team equal to the old team' do
        team_committer.store_id(team_key, old_team.id)
        expect_refusal(/target team #{old_team.id} is the old team/)
      end
    end
  end
end

# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Maintenance::BadgeReferences do
  # A season no GoggleCup can provision (not MASFIN).
  let(:season) do
    FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_UISP_ID, begin_date: Date.current - 2.years,
                               end_date: Date.current - 1.year)
  end
  let(:category) { FactoryBot.create(:category_type, season:, code: 'M40', age_begin: 40, age_end: 44) }
  let(:free_badge) { FactoryBot.create(:badge, season:, category_type: category) }
  let(:used_badge) { FactoryBot.create(:badge, season:, category_type: category) }

  # A seeded MASFIN season that is the BadgeProvisioner target of its own championship year.
  let(:masfin_season) do
    GogglesDb::Season.for_season_type(GogglesDb::SeasonType.mas_fin).order(:id).detect do |candidate|
      year = candidate.championship_year
      year && GogglesDb::GogglesCup::BadgeProvisioner.target_season(year)&.id == candidate.id
    end
  end
  let(:masfin_badge) do
    FactoryBot.create(:badge, category_type: GogglesDb::CategoryType.where(season_id: masfin_season.id, relay: false).first)
  end

  def add_season_score(badge)
    GogglesDb::Badge.connection.execute(
      "INSERT INTO swimmer_season_scores (badge_id, score, created_at, updated_at) VALUES (#{badge.id}, 10, NOW(), NOW())"
    )
  end

  # A cup enlisting +swimmer_ids+ (after another swimmer, so FIND_IN_SET reads a real list).
  def cup_for(badge, season_year:, swimmer_ids: [badge.swimmer_id], team: badge.team)
    FactoryBot.create(:goggle_cup, team:, season_year:, description: "Spec cup #{SecureRandom.hex(6)}",
                                   swimmers_ids: ([FactoryBot.create(:swimmer).id] + swimmer_ids).join(','))
  end

  # The guarded DELETE of +badge+, as BadgeDelete writes it.
  def guarded_delete(badge)
    "DELETE FROM `badges` WHERE `id` = #{badge.id}\n#{described_class.guard_sql(badge).join("\n")}"
  end

  it 'lists every table with a badge_id column of db/structure.sql (ratchet: a new one must be added here)' do
    tables = []
    current = nil
    Rails.root.join('db/structure.sql').each_line do |line|
      current = line[/\ACREATE TABLE `(\w+)`/, 1] || current
      current = nil if line.start_with?(')')
      tables << current if current && line.match?(/\A\s+`badge_id`/)
    end
    expect(described_class::TABLES + described_class::STAGING_TABLES).to match_array(tables.uniq)
    expect(described_class::TABLES & described_class::STAGING_TABLES).to be_empty
  end

  describe '.counts' do
    it 'counts the rows per table with one grouped query each, non-zero only, staging tables included' do
      FactoryBot.create_list(:badge_payment, 2, badge: used_badge)
      FactoryBot.create(:meeting_entry, badge: used_badge)
      add_season_score(used_badge)
      FactoryBot.create(:data_import_meeting_individual_result, badge_id: used_badge.id)
      free_badge

      counts = nil
      statements = primary_db_statements { counts = described_class.counts([used_badge.id, free_badge.id.to_s, nil]) }
      expect(counts).to eq(used_badge.id => { 'meeting_entries' => 1, 'badge_payments' => 2, 'swimmer_season_scores' => 1,
                                              'data_import_meeting_individual_results' => 1 })
      expect(counts[used_badge.id].keys.last).to eq('data_import_meeting_individual_results')
      expect(statements.grep(/GROUP BY badge_id/).size).to eq((described_class::TABLES + described_class::STAGING_TABLES).size)
      expect(described_class.counts([])).to eq({})
    end

    it 'counts the results and relay swimmers' do
      health_add_mir(FactoryBot.create(:meeting, season:), badge: used_badge)
      FactoryBot.create(:data_import_meeting_relay_swimmer, badge_id: used_badge.id)
      expected = { 'meeting_individual_results' => 1, 'data_import_meeting_relay_swimmers' => 1 }
      expect(described_class.counts([used_badge.id])).to eq(used_badge.id => expected)
    end
  end

  describe '.cups_for' do
    it "finds the cups of the badge's team enlisting the swimmer for the championship year of the badge's MASFIN season" do
      year = masfin_season.championship_year
      cup = cup_for(masfin_badge, season_year: year)
      cup_for(masfin_badge, season_year: year - 1)
      cup_for(masfin_badge, season_year: year, team: FactoryBot.create(:team))
      cup_for(masfin_badge, season_year: year, swimmer_ids: [FactoryBot.create(:swimmer).id])
      expect(described_class.cups_for(masfin_badge)).to eq([cup])
    end

    it 'finds none for a season no cup can provision (not MASFIN)' do
      cup_for(free_badge, season_year: season.championship_year)
      expect(described_class.cups_for(free_badge)).to eq([])
    end
  end

  describe '.deletable_ids' do
    it 'keeps the badges without any reference nor enlisting cup, sorted' do
      FactoryBot.create(:meeting_entry, badge: used_badge)
      cup_for(masfin_badge, season_year: masfin_season.championship_year)
      other_free = FactoryBot.create(:badge, season:, category_type: category)
      expect(described_class.deletable_ids([other_free, used_badge, masfin_badge, free_badge, nil]))
        .to eq([free_badge.id, other_free.id].sort)
      expect(described_class.deletable_ids([])).to eq([])
    end
  end

  describe '.guard_sql' do
    it 'gives one NOT EXISTS per table (no staging table), plus the cup condition for a MASFIN season' do
      lines = described_class.guard_sql(free_badge)
      expect(lines).to eq(described_class::TABLES.map { |table| "  AND NOT EXISTS (SELECT 1 FROM `#{table}` WHERE `badge_id` = #{free_badge.id})" })

      cup_line = described_class.guard_sql(masfin_badge).last
      expect(cup_line).to eq("  AND NOT EXISTS (SELECT 1 FROM `goggle_cups` WHERE `team_id` = #{masfin_badge.team_id} " \
                             "AND `season_year` IN (#{masfin_season.championship_year}) " \
                             "AND FIND_IN_SET(#{masfin_badge.swimmer_id}, `swimmers_ids`))")
    end

    it 'makes the DELETE a no-op when a reference or an enlisting cup exists' do
      FactoryBot.create(:badge_payment, badge: used_badge)
      cup_for(masfin_badge, season_year: masfin_season.championship_year)
      connection = GogglesDb::Badge.connection
      [used_badge, masfin_badge].each { |badge| expect(connection.delete(guarded_delete(badge))).to eq(0), badge.id.to_s }
      expect(connection.delete(guarded_delete(free_badge))).to eq(1)
      expect(GogglesDb::Badge.exists?(free_badge.id)).to be(false)
    end
  end

  describe '.meeting_mir_counts' do
    let(:meeting) { FactoryBot.create(:meeting, season:) }
    let(:other_meeting) { FactoryBot.create(:meeting, season:) }

    it "counts each badge's results of the given meeting only, with one grouped query" do
      2.times { health_add_mir(meeting, badge: used_badge) }
      health_add_mir(other_meeting, badge: used_badge)
      health_add_mir(other_meeting, badge: free_badge)

      counts = nil
      statements = primary_db_statements do
        counts = described_class.meeting_mir_counts([used_badge.id, free_badge.id.to_s, nil], meeting_id: meeting.id.to_s)
      end
      expect(counts).to eq(used_badge.id => 2)
      expect(statements.grep(/GROUP BY/).size).to eq(1)
    end

    it 'is empty without ids or without a meeting' do
      health_add_mir(meeting, badge: used_badge)
      expect(described_class.meeting_mir_counts([], meeting_id: meeting.id)).to eq({})
      expect(described_class.meeting_mir_counts([used_badge.id], meeting_id: nil)).to eq({})
    end
  end

  describe '.outside_meeting' do
    let(:meeting) { FactoryBot.create(:meeting, season:) }
    let(:other_meeting) { FactoryBot.create(:meeting, season:) }
    let(:this_source) { '/data/results.new/262/this-source-lt4.json' }

    it "counts the references outside the meeting and the other sources' staging rows, non-zero only" do
      health_add_mir(meeting, badge: used_badge)
      health_add_mir(other_meeting, badge: used_badge)
      FactoryBot.create(:meeting_entry, badge: used_badge)
      FactoryBot.create(:data_import_meeting_individual_result, badge_id: used_badge.id, phase_file_path: this_source)
      FactoryBot.create(:data_import_meeting_individual_result, badge_id: used_badge.id, phase_file_path: '/data/other-source.json')
      FactoryBot.create(:data_import_meeting_relay_swimmer, badge_id: used_badge.id, phase_file_path: this_source)
      health_add_mir(meeting, badge: free_badge)

      result = described_class.outside_meeting([used_badge.id, free_badge.id], meeting_id: meeting.id, phase_file_path: this_source)
      expect(result).to eq(used_badge.id => { 'meeting_individual_results' => 1, 'meeting_entries' => 1,
                                              'data_import_meeting_individual_results' => 1 })
    end

    it 'counts every result without a meeting and every staging row without a source' do
      health_add_mir(meeting, badge: used_badge)
      FactoryBot.create(:data_import_meeting_individual_result, badge_id: used_badge.id, phase_file_path: this_source)
      expect(described_class.outside_meeting([used_badge.id], meeting_id: nil))
        .to eq(used_badge.id => { 'meeting_individual_results' => 1, 'data_import_meeting_individual_results' => 1 })
      expect(described_class.outside_meeting([], meeting_id: meeting.id)).to eq({})
    end
  end

  describe '.move_guard_sql' do
    let(:meeting) { FactoryBot.create(:meeting, season:) }
    let(:connection) { GogglesDb::Badge.connection }

    def run_guard(badge, from_team_id: badge.team_id, meeting_id: meeting.id)
      connection.execute(described_class.move_guard_sql(badge, meeting_id:, from_team_id:))
    end

    it 'is one SET statement ending with ";", one EXISTS per table of TABLES (no staging table)' do
      sql = described_class.move_guard_sql(used_badge, meeting_id: meeting.id, from_team_id: used_badge.team_id)
      expect(sql).to start_with('SET @badge_move_guard = (SELECT 1 UNION ALL SELECT 1 FROM DUAL WHERE')
      expect(sql).to end_with(');')
      expect(sql.count(';')).to eq(1)
      expect(sql).to include("NOT EXISTS (SELECT 1 FROM `badges` WHERE `id`=#{used_badge.id} AND `swimmer_id`=#{used_badge.swimmer_id} " \
                             "AND `season_id`=#{season.id} AND `team_id`=#{used_badge.team_id})")
      expect(sql).to include("ms.`meeting_id`<>#{meeting.id}")
      (described_class::TABLES - ['meeting_individual_results']).each do |table|
        expect(sql).to include("OR EXISTS (SELECT 1 FROM `#{table}` WHERE `badge_id`=#{used_badge.id})")
      end
      expect(sql).not_to include('data_import_')
      expect(sql).not_to include('goggle_cups')
    end

    it 'passes when the badge is still on the old team and only this meeting uses it' do
      health_add_mir(meeting, badge: used_badge)
      expect { run_guard(used_badge) }.not_to raise_error
    end

    it 'raises when the badge is no longer on the old team' do
      expect { run_guard(used_badge, from_team_id: FactoryBot.create(:team).id) }
        .to raise_error(ActiveRecord::StatementInvalid, /more than 1 row/)
    end

    it 'raises when a result of another meeting uses the badge (any result without a meeting)' do
      health_add_mir(FactoryBot.create(:meeting, season:), badge: used_badge)
      expect { run_guard(used_badge) }.to raise_error(ActiveRecord::StatementInvalid, /more than 1 row/)

      health_add_mir(meeting, badge: free_badge)
      expect { run_guard(free_badge) }.not_to raise_error
      expect { run_guard(free_badge, meeting_id: nil) }.to raise_error(ActiveRecord::StatementInvalid, /more than 1 row/)
    end

    it 'raises when a relay swimmer or a season score uses the badge' do
      FactoryBot.create(:meeting_relay_swimmer, badge: used_badge)
      expect { run_guard(used_badge) }.to raise_error(ActiveRecord::StatementInvalid, /more than 1 row/)
      add_season_score(free_badge)
      expect { run_guard(free_badge) }.to raise_error(ActiveRecord::StatementInvalid, /more than 1 row/)
    end

    it "raises when a cup of the old team enlists the swimmer for the badge's MASFIN season" do
      masfin_meeting = FactoryBot.create(:meeting, season: masfin_season)
      sql = described_class.move_guard_sql(masfin_badge, meeting_id: masfin_meeting.id, from_team_id: masfin_badge.team_id)
      expect(sql).to include("OR EXISTS (SELECT 1 FROM `goggle_cups` WHERE `team_id`=#{masfin_badge.team_id} " \
                             "AND `season_year` IN (#{masfin_season.championship_year}) AND FIND_IN_SET(#{masfin_badge.swimmer_id}, `swimmers_ids`))")
      expect { connection.execute(sql) }.not_to raise_error
      cup_for(masfin_badge, season_year: masfin_season.championship_year)
      expect { connection.execute(sql) }.to raise_error(ActiveRecord::StatementInvalid, /more than 1 row/)
    end
  end

  describe '.cups_by_badge' do
    it 'maps each badge to the cups of its team enlisting its swimmer, one cup query for all the badges' do
      year = masfin_season.championship_year
      cup = cup_for(masfin_badge, season_year: year)
      other_badge = FactoryBot.create(:badge, category_type: masfin_badge.category_type)
      cup_for(other_badge, season_year: year, swimmer_ids: [FactoryBot.create(:swimmer).id])

      result = nil
      statements = primary_db_statements { result = described_class.cups_by_badge([masfin_badge, other_badge, free_badge]) }
      expect(result).to eq(masfin_badge.id => [cup])
      expect(statements.grep(/FROM `goggle_cups`/).size).to eq(1)
    end
  end
end

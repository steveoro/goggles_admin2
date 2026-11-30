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
end

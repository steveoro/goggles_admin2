# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Maintenance::Operations::BadgeDelete do
  # A closed season no GoggleCup can provision (not MASFIN): the guard has one line per table.
  let(:season) do
    FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_UISP_ID, begin_date: Date.current - 2.years,
                               end_date: Date.current - 1.year)
  end
  let(:category) { FactoryBot.create(:category_type, season:, code: 'M35', age_begin: 35, age_end: 39) }
  let(:badge) { FactoryBot.create(:badge, season:, category_type: category) }
  let(:errors_scope) { 'maintenance.operations.badge_delete.errors' }

  def finding(payload, check_key: 'badges.duplicate.sure')
    FactoryBot.build(:ops_health_finding, check_key:, group_key: 'badges', subject_type: 'swimmer', payload:)
  end

  it 'plans the guarded DELETE of a free badge in the flag-cancelled wrapper, without writing' do
    operation = described_class.new(badge_id: badge.id)
    plan = nil
    expect(primary_db_statements { plan = operation.plan }.grep(HealthSpecHelpers::WRITE_SQL_REGEXP)).to be_empty
    guard = Maintenance::BadgeReferences::TABLES.map { |table| "  AND NOT EXISTS (SELECT 1 FROM `#{table}` WHERE `badge_id` = #{badge.id})" }
    expected = ["DELETE FROM `badges` WHERE `id` = #{badge.id}", *guard[0...-1], "#{guard.last};"]
    expect(plan.sql_lines[5, expected.size]).to eq(expected)
    expect(plan.sql_lines.first).to start_with("-- Data health, delete badge: season_id=#{season.id}, badge_id=#{badge.id}")
    expect(plan.sql_lines).to include('START TRANSACTION;', 'COMMIT;')
    expect(plan).to have_attributes(errors: [], season_id: season.id, health_group: 'badges', write_statements_count: 1,
                                    subjects: [{ 'type' => 'badge', 'id' => badge.id }])
    expect(GogglesDb::Badge.exists?(badge.id)).to be(true)
  end

  it 'summarizes the badge facts and names the purge script, behind the checkbox' do
    operation = described_class.new(badge_id: badge.id)
    plan = operation.plan
    expect(plan.summary).to include('badge_id' => badge.id, 'swimmer_id' => badge.swimmer_id, 'season_id' => season.id,
                                    'team_id' => badge.team_id, 'team' => badge.team.name, 'category' => 'M35',
                                    'number' => badge.number, 'references' => 0)
    expect(plan.summary['entry_time_type']).to start_with(badge.entry_time_type.code)
    expect(plan.summary).not_to include('row_counts', 'goggle_cups')
    expect(operation).to have_attributes(file_base: "purge_badge-#{badge.id}", subject: ['badge', badge.id],
                                         label: I18n.t('maintenance.operations.badge_delete.label', id: badge.id))
    expect(operation.confirmation_for(plan)).to eq(:confirm)
    expect(described_class).to have_attributes(outbox_kind: 'purge', bumps_db_generation: true)
  end

  it 'is blocked by every table using the badge, with its count' do
    health_add_mir(FactoryBot.create(:meeting, season:), badge:)
    FactoryBot.create_list(:badge_payment, 2, badge:)
    plan = described_class.new(badge_id: badge.id).plan
    expect(plan.errors).to eq([I18n.t("#{errors_scope}.referenced", table: 'meeting_individual_results', count: 1),
                               I18n.t("#{errors_scope}.referenced", table: 'badge_payments', count: 2)])
    expect(plan).to be_blocked
    expect(plan.summary).to include('references' => 3, 'row_counts' => { 'meeting_individual_results' => 1, 'badge_payments' => 2 })
  end

  it 'is blocked by the Data-Fix staging rows using the badge' do
    FactoryBot.create(:data_import_meeting_relay_swimmer, badge_id: badge.id)
    expect(described_class.new(badge_id: badge.id).plan.errors)
      .to eq([I18n.t("#{errors_scope}.staging", table: 'data_import_meeting_relay_swimmers', count: 1)])
  end

  it 'is blocked by a GoggleCup enlisting the swimmer for the team and the MASFIN season of the badge' do
    masfin = GogglesDb::Season.for_season_type(GogglesDb::SeasonType.mas_fin).order(:id).detect do |candidate|
      year = candidate.championship_year
      year && GogglesDb::GogglesCup::BadgeProvisioner.target_season(year)&.id == candidate.id
    end
    cup_badge = FactoryBot.create(:badge, category_type: GogglesDb::CategoryType.where(season_id: masfin.id, relay: false).first)
    cup = FactoryBot.create(:goggle_cup, team: cup_badge.team, season_year: masfin.championship_year, swimmers_ids: cup_badge.swimmer_id.to_s,
                                         description: "Spec cup #{SecureRandom.hex(6)}")
    plan = described_class.new(badge_id: cup_badge.id).plan
    expect(plan.errors).to eq([I18n.t("#{errors_scope}.goggle_cup", id: cup.id, name: cup.description, year: cup.season_year)])
    expect(plan.summary['goggle_cups']).to eq([{ 'id' => cup.id, 'description' => cup.description, 'season_year' => cup.season_year }])
    expect(plan.sql_lines.grep(/FIND_IN_SET\(#{cup_badge.swimmer_id}, `swimmers_ids`\)\);\z/).size).to eq(1)
  end

  it 'gives errors without raising for a missing or unknown badge' do
    expect(described_class.new.plan).to be_blocked
    expect(described_class.new(badge_id: 0).plan.errors).to eq([I18n.t('maintenance.errors.not_found', what: 'Badge', id: 0)])
  end

  describe 'from a duplicate-badge finding' do
    let(:long_name) { 'Societa Sportiva Dilettantistica Nuoto Molto Lunga' }
    let(:payload) do
      { 'badges' => [{ 'id' => 11, 'team_name' => 'COOPERNUOTO', 'category_code' => 'M35' },
                     { 'id' => 12, 'team_name' => long_name, 'category_code' => 'M40' }, { 'id' => 13 }],
        'rake' => { 'src' => 12, 'dest' => 11 }, 'deletable_ids' => [11, 13] }
    end

    it 'is offered only on an unresolved sure or possible finding listing deletable badges' do
      expect(described_class.offer_for?(finding(payload))).to be(true)
      expect(described_class.offer_for?(finding(payload, check_key: 'badges.duplicate.possible'))).to be(true)
      expect(described_class.offer_for?(finding(payload.except('deletable_ids')))).to be(false)
      expect(described_class.offer_for?(finding(payload.merge('deletable_ids' => [])))).to be(false)
      expect(described_class.offer_for?(finding(payload, check_key: 'badges.relay_category'))).to be(false)
      expect(described_class.offer_for?(finding(payload).tap { |row| row.status = 'resolved' })).to be(false)
    end

    it 'is prefilled with the first deletable badge' do
      expect(described_class.from_finding(finding(payload)).to_params).to eq('badge_id' => 11)
      expect(described_class.params_from_finding(finding(payload.except('deletable_ids')))).to eq({})
    end

    it 'gives one Fix button per deletable badge, naming its team (truncated) and category' do
      scope = 'maintenance.operations.badge_delete'
      expect(described_class.fix_buttons(finding(payload))).to eq(
        [{ 'label' => I18n.t("#{scope}.fix_label_for", id: 11, details: 'COOPERNUOTO, M35'), 'params' => { 'badge_id' => 11 } },
         { 'label' => I18n.t("#{scope}.label", id: 13), 'params' => { 'badge_id' => 13 } }]
      )
      long = described_class.fix_buttons(finding(payload.merge('deletable_ids' => [12]))).sole['label']
      expect(long).to eq(I18n.t("#{scope}.fix_label_for", id: 12, details: "#{long_name.truncate(described_class::TEAM_NAME_LENGTH)}, M40"))
      expect(Maintenance::Operations::BadgeMerge.fix_buttons(finding(payload)))
        .to eq([{ 'label' => Maintenance::Operations::BadgeMerge.fix_label, 'params' => {} }])
    end
  end

  it 'deletes the badge when the planned SQL runs (Executor apply), registering a purge script' do
    data_root = Pathname.new(Dir.mktmpdir)
    operation = described_class.new(badge_id: badge.id)
    preview = FactoryBot.create(:ops_operation_run, operation_key: described_class.key, params: operation.to_params)
    Maintenance::Executor.new(run: preview, data_root:, gate: maintenance_gate(:ok), sql_runner: maintenance_sql_runner).call
    apply = FactoryBot.create(:ops_operation_run, operation_key: described_class.key, params: operation.to_params, mode: 'apply',
                                                  parent_run_id: preview.id)
    Maintenance::Executor.new(run: apply, data_root:, gate: maintenance_gate(:ok), sql_runner: maintenance_inline_sql_runner,
                              tmp_dir: data_root.join('tmp')).call
    expect(apply.reload).to be_succeeded
    expect(GogglesDb::Badge.exists?(badge.id)).to be(false)
    expect(Ops::SqlScript.sole).to have_attributes(kind: 'purge', folder: 'misc', filename: end_with("-purge_badge-#{badge.id}.sql"))
  ensure
    FileUtils.rm_rf(data_root) if data_root
  end
end

# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Committers::ResultReferences do
  let(:mir) { FactoryBot.create(:meeting_individual_result) }
  let(:other_mir) { FactoryBot.create(:meeting_individual_result) }

  def add_season_score!(result)
    GogglesDb::MeetingIndividualResult.connection.execute(
      'INSERT INTO `swimmer_season_scores` (`meeting_individual_result_id`, `badge_id`, `event_type_id`, `score`, `created_at`, `updated_at`) ' \
      "VALUES (#{result.id}, #{result.badge_id}, #{result.meeting_program.meeting_event.event_type_id}, 800, NOW(), NOW())"
    )
  end

  it 'lists every table referencing a result besides laps and the staging tables' do
    expect(described_class::TABLES).to eq(%w[swimmer_season_scores individual_records])
  end

  describe '.error_message' do
    it 'is nil for unreferenced results and without ids', :aggregate_failures do
      expect(described_class.error_message([mir.id])).to be_nil
      expect(described_class.error_message([])).to be_nil
    end

    it 'names each referenced result with its tables and counts' do
      add_season_score!(mir)
      FactoryBot.create(:individual_record, meeting_individual_result: mir)
      FactoryBot.create(:individual_record, meeting_individual_result: mir)

      expect(described_class.error_message([mir.id, other_mir.id]))
        .to start_with("1 result(s) to delete are still referenced (result #{mir.id}: swimmer_season_scores 1, individual_records 2)")
    end
  end

  describe '.guard_sql' do
    it 'is nil without ids' do
      expect(described_class.guard_sql([nil, 0])).to be_nil
    end

    it 'assigns nothing (no error) where no reference exists and raises error 1242 where one does', :aggregate_failures do
      connection = GogglesDb::MeetingIndividualResult.connection
      sql = described_class.guard_sql([other_mir.id, mir.id])
      expect(sql).to start_with("SET #{described_class::GUARD_VARIABLE} = (SELECT 1 UNION ALL SELECT 1 FROM DUAL WHERE")
      expect(sql).to include("IN (#{[mir.id, other_mir.id].sort.join(', ')})")
      expect { connection.execute(sql) }.not_to raise_error

      FactoryBot.create(:individual_record, meeting_individual_result: mir)
      expect { connection.execute(sql) }.to raise_error(ActiveRecord::StatementInvalid, /more than 1 row/)
    end
  end
end

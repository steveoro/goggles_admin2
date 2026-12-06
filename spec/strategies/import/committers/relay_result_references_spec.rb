# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Committers::RelayResultReferences do
  # { table => [columns] } of the CREATE TABLE statements of db/structure.sql (views left out).
  let(:tables) do
    Rails.root.join('db/structure.sql').read.scan(/^CREATE TABLE `(\w+)` \((.*?)^\)/m).to_h do |name, body|
      [name, body.scan(/^\s+`(\w+)`/).flatten]
    end
  end

  it 'knows every table referencing a relay result or a relay swimmer (own tables, TABLES, the staging tables apart)', :aggregate_failures do
    referencing = tables.select { |name, columns| columns.include?('meeting_relay_result_id') && !name.start_with?('data_import_') }.keys
    expect(referencing).to match_array(described_class::OWN_TABLES.map(&:first) + described_class::TABLES)

    by_leg = tables.select { |name, columns| columns.include?('meeting_relay_swimmer_id') && !name.start_with?('data_import_') }.keys
    expect(by_leg).to eq(['relay_laps'])
  end

  describe 'with no other referencing table (today)' do
    it 'finds no reference, writes no guard and has no error', :aggregate_failures do
      mrr = FactoryBot.create(:meeting_relay_result)

      expect(described_class.counts([mrr.id])).to eq({})
      expect(described_class.error_message([mrr.id])).to be_nil
      expect(described_class.guard_sql([mrr.id])).to be_nil
    end
  end

  describe 'with a referencing table' do
    before(:each) { stub_const("#{described_class}::TABLES", %w[meeting_relay_swimmers]) }

    it 'names each referenced relay and writes a replay guard that raises error 1242 where a reference exists', :aggregate_failures do
      mrr = FactoryBot.create(:meeting_relay_result)
      other = FactoryBot.create(:meeting_relay_result)
      FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: mrr)

      expect(described_class.error_message([mrr.id, other.id]))
        .to start_with("1 relay result(s) to delete are still referenced (relay result #{mrr.id}: meeting_relay_swimmers 1)")
      sql = described_class.guard_sql([other.id, mrr.id])
      expect(sql).to start_with("SET #{described_class::GUARD_VARIABLE} = (SELECT 1 UNION ALL SELECT 1 FROM DUAL WHERE")
      expect { GogglesDb::MeetingRelayResult.connection.execute(sql) }.to raise_error(ActiveRecord::StatementInvalid, /more than 1 row/)
      expect { GogglesDb::MeetingRelayResult.connection.execute(described_class.guard_sql([other.id])) }.not_to raise_error
    end
  end
end

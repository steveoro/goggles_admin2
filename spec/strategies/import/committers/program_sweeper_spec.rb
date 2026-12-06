# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Committers::ProgramSweeper do
  subject(:sweeper) { described_class.new(sql_log:, stats:, logger:) }

  let(:sql_log) { [] }
  let(:stats) { { programs_deleted: 0 } }
  let(:logger) { Import::PhaseCommitLogger.new(log_path: '/tmp/program-sweeper-spec.log') }
  let(:program) { FactoryBot.create(:meeting_program) }

  # Tables of db/structure.sql with a 'meeting_program_id' column.
  def tables_with_program_column
    structure = Rails.root.join('db/structure.sql').read
    structure.scan(/^CREATE TABLE `(\w+)` \((.*?)^\) ENGINE/m)
             .select { |_table, body| body.match?(/^\s+`meeting_program_id`/) }.map(&:first)
  end

  it 'checks every table with a meeting_program_id column (the real ones in the SQL, the staging ones locally)' do
    expect(described_class::TABLES + described_class::STAGING_TABLES).to match_array(tables_with_program_column)
  end

  describe '.delete_sql' do
    it 'guards the DELETE with one NOT EXISTS per real table (never a staging one)', :aggregate_failures do
      sql = described_class.delete_sql(program.id)

      expect(sql).to start_with("DELETE FROM `meeting_programs` WHERE `id` = #{program.id}\n")
      described_class::TABLES.each do |table|
        expect(sql).to include("AND NOT EXISTS (SELECT 1 FROM `#{table}` WHERE `meeting_program_id` = #{program.id})")
      end
      expect(sql).not_to include('data_import_')
    end
  end

  describe '#sweep!' do
    it 'deletes an empty and unreferenced program, logging the guarded DELETE', :aggregate_failures do
      expect(sweeper.sweep!([program.id, nil, program.id])).to eq([program.id])

      expect(GogglesDb::MeetingProgram.unscoped.exists?(program.id)).to be(false)
      expect(sql_log).to eq([described_class.delete_sql(program.id)])
      expect(stats[:programs_deleted]).to eq(1)
    end

    it 'keeps a program with a result', :aggregate_failures do
      FactoryBot.create(:meeting_individual_result, meeting_program: program)

      expect(sweeper.sweep!([program.id])).to be_empty
      expect(GogglesDb::MeetingProgram.unscoped.exists?(program.id)).to be(true)
      expect(sql_log).to be_empty
    end

    it 'keeps a program a staged row of any source still points to' do
      FactoryBot.create(:data_import_meeting_individual_result, meeting_program_id: program.id, phase_file_path: '/tmp/other-source.json')

      expect(sweeper.sweep!([program.id])).to be_empty
    end

    it 'ignores a program already gone' do
      expect(sweeper.sweep!([GogglesDb::MeetingProgram.maximum(:id).to_i + 1000])).to be_empty
    end
  end
end

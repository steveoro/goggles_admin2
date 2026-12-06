# frozen_string_literal: true

module Import
  module Committers
    #
    # = ProgramSweeper
    #
    # Phase 6 collaborator of Import::Committers::Main: a meeting program that lost a result in this commit (a result
    # corrected in place to another program, deleted or merged) and is now empty is deleted, but only when nothing
    # references it: no row of TABLES (every table with a 'meeting_program_id' column, db/structure.sql) and no
    # Data-Fix staging row of STAGING_TABLES, whatever its source file (an import in progress may use it).
    #
    # The logged DELETE carries one NOT EXISTS per table of TABLES (the staging tables are local only): the script is
    # replayed on the production DB, where a reference may have appeared meanwhile; the replay then deletes nothing.
    # Each deletion is counted in stats[:programs_deleted].
    #
    # @author Steve A.
    #
    class ProgramSweeper
      # The tables with a 'meeting_program_id' column (spec/strategies/import/committers/program_sweeper_spec.rb
      # compares the two lists with db/structure.sql).
      TABLES = %w[meeting_individual_results meeting_relay_results meeting_entries laps].freeze
      # The Data-Fix staging tables with a 'meeting_program_id' column (checked locally, never in the logged SQL).
      STAGING_TABLES = %w[data_import_meeting_individual_results data_import_meeting_relay_results].freeze

      attr_reader :sql_log, :stats, :logger

      # == Params:
      # - sql_log, stats, logger: the shared objects of Import::Committers::Main
      def initialize(sql_log:, stats:, logger:)
        @sql_log = sql_log
        @stats = stats
        @logger = logger
      end

      # Deletes the programs of +program_ids+ that are empty and unreferenced. Returns the ids deleted.
      def sweep!(program_ids)
        ids = Array(program_ids).map(&:to_i).select(&:positive?).uniq.sort
        ids.select { |id| deletable?(id) }.each { |id| delete!(id) }
      end

      # The DELETE of program +id+, guarded by one NOT EXISTS per table of TABLES.
      def self.delete_sql(id)
        conditions = TABLES.map { |table| "  AND NOT EXISTS (SELECT 1 FROM `#{table}` WHERE `meeting_program_id` = #{id.to_i})" }
        "DELETE FROM `meeting_programs` WHERE `id` = #{id.to_i}\n#{conditions.join("\n")};"
      end

      # True when a row of TABLES or STAGING_TABLES points to program +id+.
      def self.referenced?(id)
        (TABLES + STAGING_TABLES).any? do |table|
          GogglesDb::MeetingProgram.connection.select_value("SELECT 1 FROM `#{table}` WHERE `meeting_program_id` = #{id.to_i} LIMIT 1").present?
        end
      end

      private

      def deletable?(id)
        GogglesDb::MeetingProgram.unscoped.exists?(id) && !self.class.referenced?(id)
      end

      def delete!(id)
        sql = self.class.delete_sql(id)
        sql_log << sql
        GogglesDb::MeetingProgram.connection.delete(sql)
        stats[:programs_deleted] = stats[:programs_deleted].to_i + 1
        logger.log_success(entity_type: 'MeetingProgram', entity_id: id, action: 'deleted (emptied by this commit)')
      end
    end
  end
end

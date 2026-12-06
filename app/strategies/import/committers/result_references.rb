# frozen_string_literal: true

module Import
  module Committers
    #
    # = ResultReferences
    #
    # The rows that keep an individual result (meeting_individual_results) from being deleted by a Phase 6 commit
    # (an overwrite deletion or merge, IndividualOverwrite), besides its laps (deleted first, with it):
    # - swimmer_season_scores (foreign key: the DELETE would fail half-way through the commit, or on the production
    #   replay);
    # - individual_records (no foreign key: the record would point to a missing result).
    # Main refuses such a commit before writing anything (#error_message, also usable by the commit preflight), and
    # writes #guard_sql before the deletions, so a production replay where a reference appeared meanwhile stops.
    #
    # @author Steve A.
    #
    module ResultReferences
      # The tables referencing a result by 'meeting_individual_result_id' (db/structure.sql), laps and the Data-Fix
      # staging tables apart.
      TABLES = %w[swimmer_season_scores individual_records].freeze

      # Session variable assigned by #guard_sql.
      GUARD_VARIABLE = '@result_delete_guard'

      module_function

      # { result id => { table => count } } of the given ids, non-zero counts only.
      def counts(result_ids)
        ids = normalized_ids(result_ids)
        return {} if ids.empty?

        TABLES.each_with_object({}) do |table, result|
          sql = "SELECT `meeting_individual_result_id`, COUNT(*) FROM `#{table}` " \
                "WHERE `meeting_individual_result_id` IN (#{ids.join(', ')}) GROUP BY `meeting_individual_result_id`"
          connection.select_rows(sql).each do |id, count|
            (result[id.to_i] ||= {})[table] = count.to_i if count.to_i.positive?
          end
        end
      end

      # The message naming the references of the given ids ("result 12: swimmer_season_scores 1, individual_records
      # 2; ..."), nil when nothing references them.
      def error_message(result_ids)
        found = counts(result_ids)
        return nil if found.empty?

        details = found.sort.map do |id, tables|
          "result #{id}: #{tables.map { |table, count| "#{table} #{count}" }.join(', ')}"
        end
        "#{found.size} result(s) to delete are still referenced (#{details.join('; ')}): " \
          'keep or correct them instead, or remove the references first'
      end

      # The replay guard written before the deletion of +result_ids+: ONE statement raising (error 1242, "Subquery
      # returns more than 1 row") when a row of TABLES references one of them on the database replaying the script
      # (same technique as Maintenance::BadgeReferences.move_guard_sql); nil without ids.
      def guard_sql(result_ids)
        ids = normalized_ids(result_ids)
        return nil if ids.empty?

        conditions = TABLES.map { |table| "EXISTS (SELECT 1 FROM `#{table}` WHERE `meeting_individual_result_id` IN (#{ids.join(', ')}))" }
        "SET #{GUARD_VARIABLE} = (SELECT 1 UNION ALL SELECT 1 FROM DUAL WHERE\n  #{conditions.join("\n  OR ")});"
      end

      def normalized_ids(result_ids)
        Array(result_ids).map(&:to_i).select(&:positive?).uniq.sort
      end

      def connection = GogglesDb::MeetingIndividualResult.connection

      private_class_method :normalized_ids, :connection
    end
  end
end

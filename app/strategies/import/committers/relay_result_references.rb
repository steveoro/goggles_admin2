# frozen_string_literal: true

module Import
  module Committers
    #
    # = RelayResultReferences
    #
    # The relay twin of ResultReferences: the rows that would keep a relay result (meeting_relay_results) from being
    # deleted by a Phase 6 commit (a relay overwrite deletion or merge, RelayOverwrite), besides its own relay swimmers
    # and relay laps (OWN_TABLES: deleted with it, relay laps first).
    #
    # db/structure.sql (goggles_db 0.10.82+) has none today: only meeting_relay_swimmers and relay_laps carry a
    # 'meeting_relay_result_id' (the data_import_* staging tables and the meeting_relay_result_rows view apart), and only
    # relay_laps a 'meeting_relay_swimmer_id'. TABLES lists the others as soon as one appears
    # (spec/strategies/import/committers/relay_result_references_spec.rb compares the lists with db/structure.sql):
    # #error_message then refuses the commit before it writes anything (Main and the commit preflight), and #guard_sql
    # stops a production replay where such a reference appeared meanwhile, as ResultReferences does.
    #
    # @author Steve A.
    #
    module RelayResultReferences
      # The tables deleted with a relay result: [table, column referencing it].
      OWN_TABLES = [%w[relay_laps meeting_relay_result_id], %w[meeting_relay_swimmers meeting_relay_result_id]].freeze
      # The other tables referencing a relay result by 'meeting_relay_result_id' (none today, see above).
      TABLES = [].freeze

      # Session variable assigned by #guard_sql.
      GUARD_VARIABLE = '@relay_delete_guard'

      module_function

      # { relay result id => { table => count } } of the given ids, non-zero counts only.
      def counts(result_ids)
        ids = normalized_ids(result_ids)
        return {} if ids.empty?

        TABLES.each_with_object({}) do |table, result|
          sql = "SELECT `meeting_relay_result_id`, COUNT(*) FROM `#{table}` " \
                "WHERE `meeting_relay_result_id` IN (#{ids.join(', ')}) GROUP BY `meeting_relay_result_id`"
          connection.select_rows(sql).each do |id, count|
            (result[id.to_i] ||= {})[table] = count.to_i if count.to_i.positive?
          end
        end
      end

      # The message naming the references of the given ids, nil when nothing references them.
      def error_message(result_ids)
        found = counts(result_ids)
        return nil if found.empty?

        details = found.sort.map do |id, tables|
          "relay result #{id}: #{tables.map { |table, count| "#{table} #{count}" }.join(', ')}"
        end
        "#{found.size} relay result(s) to delete are still referenced (#{details.join('; ')}): " \
          'keep or correct them instead, or remove the references first'
      end

      # The replay guard written before the deletion of +result_ids+ (see ResultReferences.guard_sql); nil without ids
      # or without TABLES.
      def guard_sql(result_ids)
        ids = normalized_ids(result_ids)
        return nil if ids.empty? || TABLES.empty?

        conditions = TABLES.map { |table| "EXISTS (SELECT 1 FROM `#{table}` WHERE `meeting_relay_result_id` IN (#{ids.join(', ')}))" }
        "SET #{GUARD_VARIABLE} = (SELECT 1 UNION ALL SELECT 1 FROM DUAL WHERE\n  #{conditions.join("\n  OR ")});"
      end

      def normalized_ids(result_ids)
        Array(result_ids).map(&:to_i).select(&:positive?).uniq.sort
      end

      def connection = GogglesDb::MeetingRelayResult.connection

      private_class_method :normalized_ids, :connection
    end
  end
end

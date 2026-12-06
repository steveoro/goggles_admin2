# frozen_string_literal: true

require 'set'

module Import
  module Committers
    #
    # = RelayCounters
    #
    # The counter caches of the relay rows touched by a Phase 6 commit: meeting_relay_results.meeting_relay_swimmers_count
    # and meeting_relay_swimmers.relay_laps_count. Rails keeps them up to date on the local DB (counter_cache), but the
    # logged INSERTs don't, so the SQL script recomputes them for the touched rows (the same counts as
    # Merge::DuplicateResultCleaner::RelayDuplicates::SqlLines, as a correlated COUNT so that a row left without
    # children goes back to 0). Each statement is logged, then run locally too (idempotent: the same counts).
    #
    # @author Steve A.
    #
    class RelayCounters
      # [counted table, counter column, child table, child foreign key]
      COUNTERS = {
        relay: %w[meeting_relay_results meeting_relay_swimmers_count meeting_relay_swimmers meeting_relay_result_id],
        leg: %w[meeting_relay_swimmers relay_laps_count relay_laps meeting_relay_swimmer_id]
      }.freeze

      def initialize(sql_log:)
        @sql_log = sql_log
        @touched = { relay: Set.new, leg: Set.new }
      end

      # A relay whose relay swimmers were created or removed.
      def touch_relay!(mrr_id) = touch!(:relay, mrr_id)
      # A relay swimmer whose relay laps were created or removed.
      def touch_leg!(mrs_id) = touch!(:leg, mrs_id)

      def touched?(kind = nil)
        kind ? @touched[kind].any? : @touched.values.any?(&:any?)
      end

      # Logs and runs the recount of every touched row (relays first), then forgets them. Returns the statements.
      def flush!
        statements = COUNTERS.keys.filter_map { |kind| statement(kind) if @touched[kind].any? }
        statements.each do |sql|
          @sql_log << sql
          ActiveRecord::Base.connection.update(sql)
        end
        @touched.each_value(&:clear)
        statements
      end

      # The recount of the touched rows of +kind+ (:relay or :leg), nil when none.
      def statement(kind)
        ids = @touched[kind].to_a.sort
        return if ids.empty?

        table, counter, children, foreign_key = COUNTERS.fetch(kind)
        "UPDATE #{table} SET #{counter} = (SELECT COUNT(*) FROM #{children} WHERE #{children}.#{foreign_key} = #{table}.id) " \
          "WHERE id IN (#{ids.join(', ')});"
      end

      private

      def touch!(kind, id)
        @touched[kind] << id.to_i if id.to_i.positive?
      end
    end
  end
end

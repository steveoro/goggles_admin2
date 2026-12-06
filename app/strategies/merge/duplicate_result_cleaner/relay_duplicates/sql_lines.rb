# frozen_string_literal: true

module Merge
  class DuplicateResultCleaner
    class RelayDuplicates
      # = Merge::DuplicateResultCleaner::RelayDuplicates::SqlLines
      #
      # Writes the deletion statements for the relay duplicates found by a RelayDuplicates instance, in FK order:
      # relay_laps => meeting_relay_swimmers => meeting_relay_results (the ids are computed in Ruby).
      class SqlLines
        def initialize(duplicates)
          @dups = duplicates
        end

        # Swimmer rows first (with the counter recompute), then the relay results; empty when nothing to do.
        def to_a = swimmer_lines + relay_lines

        private

        def swimmer_lines
          return [] if @dups.duplicate_swimmer_rows.empty?

          ids = @dups.duplicate_swimmer_rows.pluck(:id)
          mrr_ids = @dups.duplicate_swimmer_rows.pluck(:mrr_id).uniq
          [
            '-- Delete duplicate MRSs (same swimmer + MRR, keep lowest ID): relay_laps first, then the swimmers',
            "DELETE FROM relay_laps WHERE meeting_relay_swimmer_id IN (#{ids.join(', ')});",
            "DELETE FROM meeting_relay_swimmers WHERE id IN (#{ids.join(', ')});",
            counter_update_sql(mrr_ids), ''
          ]
        end

        # Same shape as Merge::Badge#add_script_for_mrs_counter_update, restricted to the relays touched.
        def counter_update_sql(mrr_ids)
          'UPDATE meeting_relay_results mrr ' \
            'JOIN (SELECT meeting_relay_result_id, COUNT(*) AS meeting_relay_swimmers_count ' \
            'FROM meeting_relay_swimmers GROUP BY meeting_relay_result_id) r ON mrr.id = r.meeting_relay_result_id ' \
            "SET mrr.meeting_relay_swimmers_count = r.meeting_relay_swimmers_count WHERE mrr.id IN (#{mrr_ids.join(', ')});"
        end

        def relay_lines
          lines = skipped_and_ambiguous_comments
          return lines if @dups.pairs.empty?

          mrs_ids = @dups.swimmer_rows.select { |_id, mrr_id, _swimmer_id| @dups.removed_mrr_ids.include?(mrr_id) }.map(&:first)
          lines << '-- Delete duplicate MRRs (same program + team + time, equal swimmers or one without; ' \
                   'keep the one with swimmers, then the lowest ID): relay_laps => swimmers => results'
          @dups.pairs.each { |dup_id, keep_id| lines << "--   MRR #{dup_id} (keeping #{keep_id})" }
          lines << relay_laps_sql(mrs_ids)
          lines << "DELETE FROM meeting_relay_swimmers WHERE id IN (#{mrs_ids.join(', ')});" if mrs_ids.any?
          lines << "DELETE FROM meeting_relay_results WHERE id IN (#{@dups.removed_mrr_ids.join(', ')});"
          lines << ''
        end

        def relay_laps_sql(mrs_ids)
          clauses = ["meeting_relay_result_id IN (#{@dups.removed_mrr_ids.join(', ')})"]
          clauses << "meeting_relay_swimmer_id IN (#{mrs_ids.join(', ')})" if mrs_ids.any?
          "DELETE FROM relay_laps WHERE #{clauses.join(' OR ')};"
        end

        def skipped_and_ambiguous_comments
          @dups.ambiguous.map do |entry|
            '-- NOT deleted (same team and time, different swimmers): ' \
              "MRRs #{entry[:mrr_ids].join(', ')} (program #{entry[:meeting_program_id]}, time #{entry[:time]})"
          end + @dups.undecided.map do |entry|
            '-- NOT deleted (same team and time, no swimmers: copies cannot be told from tied relays): ' \
              "MRRs #{entry[:mrr_ids].join(', ')} (program #{entry[:meeting_program_id]}, time #{entry[:time]})"
          end + @dups.skipped.map { |entry| "-- NOT deleted (the duplicate has more swimmers than the kept one): MRR #{entry[:dup_id]} vs #{entry[:keep_id]}" }
        end
      end
    end
  end
end

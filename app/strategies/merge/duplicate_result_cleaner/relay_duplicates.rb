# frozen_string_literal: true

module Merge
  class DuplicateResultCleaner
    # = Merge::DuplicateResultCleaner::RelayDuplicates
    #
    # Relay part of the duplicate result cleaner for one meeting: detection (in Ruby, on plain id lists) and the
    # deletion SQL in foreign key order.
    #
    # == Detection (per meeting program, same team, same final time; a zero time never matches):
    # - same time and equal swimmer sets => duplicates (also when the swimmer rows of one relay repeat a swimmer);
    # - same time and one relay has no swimmers at all, while the others share ONE non-empty swimmer set => the
    #   empty ones are duplicates of the keeper;
    # - same time and NO relay of the group has swimmers (e.g. FICR imports) => nothing is removed: copies cannot be
    #   told from distinct relays that tied (different heats), the group is listed in #undecided;
    # - same time but two or more different non-empty swimmer sets => NOT duplicates (two real relays that tied):
    #   nothing is removed from that group but the exact copies, the group is listed in #ambiguous;
    # - different times => distinct relays (a club can enter several), whatever their swimmers.
    # Keep rule: the relay with most swimmer rows, then the lowest id.
    # The statements are written by RelayDuplicates::SqlLines.
    #
    # == Deletion order (FK): relay_laps => meeting_relay_swimmers => meeting_relay_results.
    # `relay_laps` references both the relay swimmers and the relay results; `meeting_relay_swimmers` has no FK
    # to the relay result (so a removed relay would leave orphans). Duplicate swimmer rows of a kept relay are
    # removed too (keeping the lowest id) and the kept relay's +meeting_relay_swimmers_count+ is recomputed.
    #
    class RelayDuplicates
      Relay = Struct.new(:id, :program_id, :team_id, :time, :swimmer_ids, :rows, keyword_init: true)

      attr_reader :meeting_id, :pairs, :ambiguous, :undecided, :skipped

      # == Params:
      # - <tt>meeting_id</tt>: the Meeting ID to be scanned
      def initialize(meeting_id)
        @meeting_id = meeting_id
        @pairs = []      # [dup_id, keep_id] rows
        @ambiguous = []  # same team + time, different swimmers: { meeting_program_id:, team_id:, time:, mrr_ids: }
        @undecided = []  # same team + time, no swimmers on any: same hash shape as +ambiguous+
        @skipped = []    # removal refused by the guard (the removed relay would have more swimmers than the kept one)
        analyze
      end

      # IDs of the relay results to be removed.
      def removed_mrr_ids
        @removed_mrr_ids ||= @pairs.map(&:first)
      end

      # Duplicate swimmer rows (same swimmer, same relay) of the kept relays, as { id:, keep_id:, mrr_id: }.
      # The lowest id is kept.
      def duplicate_swimmer_rows
        @duplicate_swimmer_rows ||= swimmer_rows.group_by { |_id, mrr_id, swimmer_id| [mrr_id, swimmer_id] }
                                                .reject { |(mrr_id, swimmer_id), rows| swimmer_id.nil? || rows.size < 2 || removed_mrr_ids.include?(mrr_id) }
                                                .flat_map { |(mrr_id, _swimmer_id), rows| duplicates_of(rows, mrr_id) }
      end

      def empty? = @pairs.empty? && duplicate_swimmer_rows.empty?

      # The statements for the removals of the swimmer rows and relay results found, in FK order
      # (nothing when there are none):
      def sql_lines = SqlLines.new(self).to_a

      # All the swimmer rows of the meeting as <tt>[id, meeting_relay_result_id, swimmer_id]</tt>.
      def swimmer_rows
        @swimmer_rows ||= GogglesDb::MeetingRelaySwimmer
                          .joins(meeting_relay_result: { meeting_program: { meeting_event: :meeting_session } })
                          .where(meeting_sessions: { meeting_id: @meeting_id })
                          .order(:id).pluck(:id, :meeting_relay_result_id, :swimmer_id)
      end

      private

      def relays
        @relays ||= begin
          sets = swimmer_rows.group_by { |_id, mrr_id, _swimmer_id| mrr_id }
          mrr_scope.pluck(:id, :meeting_program_id, :team_id, :minutes, :seconds, :hundredths).map do |id, program_id, team_id, *time|
            rows = sets.fetch(id, [])
            Relay.new(id:, program_id:, team_id:, time: time.map(&:to_i),
                      swimmer_ids: rows.map { |_i, _m, swimmer_id| swimmer_id.to_i }.uniq.sort, rows: rows.size)
          end
        end
      end

      def mrr_scope
        GogglesDb::MeetingRelayResult
          .joins(meeting_program: { meeting_event: :meeting_session })
          .where(meeting_sessions: { meeting_id: @meeting_id }).order(:id)
      end

      def analyze
        relays.group_by { |relay| [relay.program_id, relay.team_id, relay.time] }.each_value do |group|
          next if group.size < 2 || group.first.time.sum.zero?

          resolve(group)
        end
      end

      def resolve(group)
        with_swimmers, empty = group.partition { |relay| relay.rows.positive? }
        sets = with_swimmers.group_by(&:swimmer_ids).values
        sets.each { |same_set| collapse(same_set) }
        return @ambiguous << ambiguous_entry(group) if sets.size > 1

        settle_empty(empty, sets.first)
      end

      # The relays without swimmers: copies of the one swimmer set of the group, or undecided when there is none.
      def settle_empty(empty, keeper_set)
        return empty.each { |relay| add_pair(relay, keeper_of(keeper_set)) } if keeper_set

        @undecided << ambiguous_entry(empty) if empty.size > 1
      end

      def collapse(relays)
        keeper = keeper_of(relays)
        (relays - [keeper]).each { |relay| add_pair(relay, keeper) }
      end

      def keeper_of(relays) = relays.min_by { |relay| [-relay.rows, relay.id] }

      def add_pair(dup, keep)
        if dup.rows > keep.rows
          @skipped << { dup_id: dup.id, keep_id: keep.id }
        else
          @pairs << [dup.id, keep.id]
        end
      end

      def ambiguous_entry(group)
        first = group.first
        min, sec, hun = first.time.map { |part| part.to_s.rjust(2, '0') }
        { meeting_program_id: first.program_id, team_id: first.team_id, time: "#{min}'#{sec}\"#{hun}", mrr_ids: group.map(&:id) }
      end

      def duplicates_of(rows, mrr_id)
        keep_id = rows.map(&:first).min
        rows.map(&:first).reject { |id| id == keep_id }.map { |id| { id:, keep_id:, mrr_id: } }
      end
    end
  end
end

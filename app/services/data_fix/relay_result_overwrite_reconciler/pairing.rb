# frozen_string_literal: true

require 'set'

module DataFix
  class RelayResultOverwriteReconciler
    #
    # = RelayResultOverwriteReconciler::Pairing
    #
    # The pairing of the relays of ONE meeting event (one session: a relay event held in two sessions is two events,
    # never paired together) across its programs, team by team (never two teams), on what Phase 5 left:
    # - the staged relays without a binding (Import::Phase5Steps::RelayBinder: no 'meeting_relay_result_id');
    # - the stored relays of the event that no staged relay of the source binds (claimed).
    # A (program, team) group holding both is an ambiguous binding of the RelayBinder (the Phase 5 verdict blocks on
    # it, the commit refuses it): both sides of such a group are left out here. Only the teams of the staged relays of
    # the event are looked at.
    #
    # Within a team, every step works on the rows still unpaired on both sides (the RelayBinder steps, across programs):
    # 1. 'time': the only staged and the only stored relay of the team with that exact time (never a zero time);
    #    'tied_time': several staged and stored relays share a time and none of those stored relays has swimmers (the
    #    FICR imports): paired in order (staged in source order, stored by id), the extra ones stay unpaired;
    # 2. 'swimmers': the same swimmer set on both sides, one candidate each way;
    # 3. 'leftover': one staged relay left and one stored relay left; or one staged relay left and one stored relay
    #    left besides the stored ones that have the exact time of a staged relay already bound or paired (those are
    #    duplicates, see below).
    # Then each stored relay still unpaired is:
    # - 'target_bound' when a staged relay of its team already bound or paired has its exact (non-zero) time: a provable
    #   duplicate when it has no swimmers or the same swimmer set as that staged relay;
    # - 'target_conflict' when staged relays of its team are left unpaired (undecided: which one, if any, is it?);
    # - 'target_missing' otherwise (the source does not carry it).
    #
    class Pairing
      # One stored relay: +row+ (RelayBinder::DbRelays::Row), +state+ (see the class comment), +target+ (the staged
      # RelayBinder::Entry it is paired with, or duplicates; nil otherwise), +step+ ('time', 'tied_time', 'swimmers',
      # 'leftover', 'duplicate' or nil), +target_mrr_id+ (for a duplicate: the stored relay its target is bound or paired
      # to), +provable_duplicate+, +open_keys+ (the import keys of the staged relays of the team left unpaired, for a
      # conflict) and +same_time_keys+ (the import keys of the staged relays of the team without a Phase 5 binding with
      # the exact time of the stored relay).
      Outcome = Data.define(:row, :state, :target, :step, :target_mrr_id, :provable_duplicate, :open_keys, :same_time_keys)
      OUTCOME_DEFAULTS = { target: nil, step: nil, target_mrr_id: nil, provable_duplicate: false, open_keys: [], same_time_keys: [] }.freeze

      # == Params
      # - staged: the staged relays (RelayBinder::Entry) of the event, source order, bound ones included
      # - db_rows: the stored relays (RelayBinder::DbRelays::Row) of every program of the event
      # - claimed_ids: the ids of the stored relays bound by a staged relay of the source (any event)
      def initialize(staged:, db_rows:, claimed_ids:)
        @staged = Array(staged).select { |entry| entry.team_id.to_i.positive? }
        @db_rows = Array(db_rows)
        @claimed_ids = claimed_ids.to_set
        @pairs = {}
        @paired_keys = {}
      end

      # The Outcome of every stored relay looked at (unclaimed, of a team of the staged relays, not in an ambiguous
      # group).
      def outcomes
        @outcomes ||= @staged.map { |entry| entry.team_id.to_i }.uniq.flat_map { |team_id| outcomes_for_team(team_id) }
      end

      private

      def outcomes_for_team(team_id)
        team_staged = @staged.select { |entry| entry.team_id.to_i == team_id }
        unbound = team_staged.reject(&:bound?)
        open, db_rows = without_ambiguous_groups(unbound, @db_rows.select { |row| row.team_id.to_i == team_id && @claimed_ids.exclude?(row.id) })
        return [] if db_rows.empty?

        pair_rows!(open, db_rows, team_staged)
        db_rows.map { |row| outcome_for(row, team_staged, unbound, open) }
      end

      # [staged, stored] without the programs where the team holds both a staged relay without binding and an
      # unclaimed stored relay (the ambiguous groups of the RelayBinder).
      def without_ambiguous_groups(unbound, free)
        blocked = unbound.map { |entry| entry.meeting_program_id.to_i }.select(&:positive?).to_set & free.to_set { |row| row.meeting_program_id.to_i }
        [unbound.reject { |entry| blocked.include?(entry.meeting_program_id.to_i) }, free.reject { |row| blocked.include?(row.meeting_program_id.to_i) }]
      end

      def pair_rows!(open, db_rows, team_staged)
        pair_by_time!(open, db_rows)
        pair_by_swimmers!(unpaired(open), unpaired_db(db_rows))
        pair_leftover!(unpaired(open), unpaired_db(db_rows), team_staged)
      end

      # Step 1 (see the class comment): the unique exact time, or the tie between stored relays without swimmers.
      def pair_by_time!(staged, db_rows)
        db_by_time = db_rows.select { |row| row.hundredths.positive? }.group_by(&:hundredths)
        timed = staged.select { |entry| entry.hundredths.to_i.positive? }
        timed.group_by { |entry| entry.hundredths.to_i }.each do |hundredths, same_time|
          pair_same_time!(same_time, Array(db_by_time[hundredths]).sort_by(&:id))
        end
      end

      def pair_same_time!(same_time, candidates)
        if same_time.one? && candidates.one?
          pair!(same_time.first, candidates.first, 'time')
        elsif candidates.any? && candidates.none?(&:swimmers?)
          pair_in_order!(same_time, candidates)
        end
      end

      # The tie (see the class comment): staged in source order, stored by id; the extra ones stay unpaired.
      def pair_in_order!(same_time, candidates)
        same_time.first(candidates.size).each_with_index { |entry, idx| pair!(entry, candidates[idx], 'tied_time') }
      end

      # Step 2: the same swimmer set, one candidate each way.
      def pair_by_swimmers!(staged, db_rows)
        with_set = staged.select(&:swimmer_set)
        with_set.each do |entry|
          match = unique_swimmer_match(entry.swimmer_set, db_rows)
          pair!(entry, match, 'swimmers') if match && with_set.one? { |other| other.swimmer_set == entry.swimmer_set }
        end
      end

      # The one unpaired stored relay with swimmers and the swimmer set +swimmer_set+ (nil for none or several).
      def unique_swimmer_match(swimmer_set, db_rows)
        matches = db_rows.select { |row| row.swimmers? && row.swimmer_set == swimmer_set && !@pairs.key?(row.id) }
        matches.first if matches.one?
      end

      # Step 3: one staged relay and one stored relay left (the stored duplicates of a staged relay already bound or
      # paired set apart when they are what keeps the pair from being unique).
      def pair_leftover!(staged, db_rows, team_staged)
        return unless staged.one?
        return pair!(staged.first, db_rows.first, 'leftover') if db_rows.one?

        others = db_rows.reject { |row| taken_with_time(team_staged, row.hundredths).any? }
        pair!(staged.first, others.first, 'leftover') if others.one?
      end

      def pair!(entry, row, step)
        @pairs[row.id] = [entry, step]
        @paired_keys[entry.key] = row.id
      end

      def unpaired(entries) = entries.reject { |entry| @paired_keys.key?(entry.key) }
      def unpaired_db(rows) = rows.reject { |row| @pairs.key?(row.id) }

      # The staged relays of the team, bound by Phase 5 or paired here, with the exact time +hundredths+ (none for 0).
      def taken_with_time(team_staged, hundredths)
        return [] unless hundredths.to_i.positive?

        team_staged.select { |entry| entry.hundredths.to_i == hundredths && (entry.bound? || @paired_keys.key?(entry.key)) }
      end

      def outcome_for(row, team_staged, unbound, open)
        same_time_keys = row.hundredths.positive? ? unbound.select { |entry| entry.hundredths.to_i == row.hundredths }.map(&:key) : []
        entry, step = @pairs[row.id]
        return build(row, 'target_unbound', target: entry, step:, same_time_keys:) if entry

        duplicate_outcome(row, team_staged, same_time_keys) || undecided_outcome(row, unpaired(open), same_time_keys)
      end

      def duplicate_outcome(row, team_staged, same_time_keys)
        taken = taken_with_time(team_staged, row.hundredths)
        return nil if taken.empty?

        equal = taken.find { |entry| entry.swimmer_set.present? && entry.swimmer_set == row.swimmer_set }
        target = equal || taken.first
        build(row, 'target_bound', target:, step: 'duplicate', target_mrr_id: target.bound? ? target.mrr_id.to_i : @paired_keys[target.key],
                                   provable_duplicate: row.swimmer_set.empty? || equal.present?, same_time_keys:)
      end

      def undecided_outcome(row, left, same_time_keys)
        build(row, left.any? ? 'target_conflict' : 'target_missing', open_keys: left.map(&:key), same_time_keys:)
      end

      # (+fields+: the Outcome members besides +row+ and +state+, OUTCOME_DEFAULTS for the others)
      def build(row, state, **fields)
        Outcome.new(row:, state:, **OUTCOME_DEFAULTS, **fields)
      end
    end
  end
end

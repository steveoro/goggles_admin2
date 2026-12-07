# frozen_string_literal: true

require 'set'

module Import
  module Phase5Steps
    #
    # = RelayBinder
    #
    # Phase 5 step binding the staged relays of one event to the existing MeetingRelayResults of the same program and
    # team, before their swimmers and laps are staged (they need the bound relay id). Called by RelayStager once per
    # event with the event's relays (RelayBinder::Entry, source order).
    #
    # Within each (program, team) group, every step works on the rows still unclaimed on both sides:
    # 1. 'time': a staged relay and a DB relay that are the only ones of the group with that exact time (never a zero
    #    time). 'tied_time': several staged and DB relays share a time and none of those DB relays has swimmers (the
    #    FICR imports): they can't be told apart, and any 1:1 assignment gives the same rows (same program, team and
    #    time), so they are bound in order (staged in source order, DB rows by id; the extra ones on either side stay
    #    unbound). When those DB relays do have swimmers, step 2 decides;
    # 2. 'swimmers': the same swimmer set on both sides (a staged relay with every member matched, a DB relay with
    #    swimmers), one candidate each way;
    # 3. 'leftover': exactly one staged and one DB relay left in the group.
    # A DB relay is claimed once (for the whole source). A group left with relays on both sides is ambiguous: nothing
    # of it is bound, and it is recorded in stats[:ambiguous_relay_bindings] (the Phase 5 verdict blocks on it; the
    # commit refuses such a relay, see Import::Committers::RelayBindingGuard). A staged relay without candidates is
    # a create; a DB relay left unclaimed stays as it is (Import::Phase5Steps::RankGuard counts it as "missing").
    #
    # Only relays of the same program are bound here. The relay reconciler across the programs of an event
    # (DataFix::RelayResultOverwriteReconciler) works on what is left, read again from the staging rows and the DB (the
    # staged relays without a binding, the DB relays of the event no staged relay binds): its pairs are applied by the
    # commit (Import::Committers::RelayOverwrite), never bound here, so the operator's choice in Step 5 decides them.
    # #unbound and #unclaimed_db_relays give the same view of one build (read-only simulations).
    #
    # The existing relays are read once per program (RelayBinder::DbRelays).
    #
    # Stats (the populator's hash, see .reset_stats!): binding_version, relay_bindings ({ step => count }),
    # relay_results_matched, ambiguous_relay_bindings (first AMBIGUOUS_LIMIT groups) and ambiguous_relay_bindings_count.
    #
    # @author Steve A.
    #
    class RelayBinder
      # Version of the binding rules of a Phase 5 build ('_meta.populate.binding_version', also
      # Import::Phase5Populator::BINDING_VERSION): 3 = the individual rules (Phase5Steps::IndividualBinder, its version 2)
      # plus this binding of the relays by (program, team), time, swimmers and leftover; 4 = the same, plus the relay
      # overwrite block ('_meta.relay_result_overwrite', DataFix::RelayResultOverwriteReconciler) every build writes: a
      # Phase 5 built before it has none, so it is rebuilt before a commit (its relays would be created beside the
      # stored ones of another program); 5 = the same, plus the outcome rule of Import::ResultOutcome (a no-show is no
      # longer staged as disqualified, its printed marker is staged as the note): a Phase 5 built before it holds the
      # old flags, so it is rebuilt; 6 = the same, a retired individual result also staged with the "did not finish"
      # disqualification code.
      BINDING_VERSION = 6
      # Ambiguous groups kept in the stats (all of them are counted).
      AMBIGUOUS_LIMIT = 50
      STEPS = %w[time tied_time swimmers leftover].freeze

      #
      # = Entry
      #
      # A staged relay waiting for its binding: +key+ (the import key), +program_key+, +meeting_event_id+,
      # +meeting_program_id+, +team_id+, +team_key+, +hundredths+ (the relay time), +timing+ (its label),
      # +swimmer_ids+ (one per member, nil when unmatched). #mrr_id and #step are set by the binding.
      #
      Entry = Struct.new(:key, :program_key, :meeting_event_id, :meeting_program_id, :team_id, :team_key, :hundredths, :timing,
                         :swimmer_ids, :mrr_id, :step, keyword_init: true) do
        def bound? = mrr_id.to_i.positive?
        def bindable? = meeting_program_id.to_i.positive? && team_id.to_i.positive?
        def group_key = [meeting_program_id.to_i, team_id.to_i]

        # The members as a Set when every one of them is matched (nil otherwise: nothing to compare).
        def swimmer_set
          ids = Array(swimmer_ids)
          ids.to_set if ids.any? && ids.all? { |id| id.to_i.positive? }
        end
      end

      # Sets the binding keys of +stats+ (the populator's hash) to their empty values.
      def self.reset_stats!(stats)
        stats.merge!(binding_version: BINDING_VERSION, relay_bindings: STEPS.index_with(0), relay_results_matched: 0,
                     ambiguous_relay_bindings: [], ambiguous_relay_bindings_count: 0)
      end

      attr_reader :stats

      # == Params:
      # - stats: the populator's stats hash (see .reset_stats!)
      # - db_relays: the reader of the existing relays (RelayBinder::DbRelays; a spec may pass its own)
      def initialize(stats:, db_relays: DbRelays.new)
        @stats = stats
        @claimed = {}
        @db_relays = db_relays
        @entries = []
      end

      # Binds the staged relays of one event (Entry list, source order): sets #mrr_id / #step of the bound ones.
      def bind_event!(entries)
        @entries.concat(entries)
        entries.select(&:bindable?).group_by(&:group_key).each do |(program_id, team_id), staged|
          db_rows = unclaimed(@db_relays.of_program(program_id).select { |row| row.team_id == team_id })
          bind_group!(staged, db_rows) if db_rows.any?
        end
        entries
      end

      # Binds +entry+ to the DB relay +mrr_id+ (claimed from then on), by +step+.
      def claim!(entry, mrr_id, step:)
        @claimed[mrr_id.to_i] = entry.key
        entry.mrr_id = mrr_id.to_i
        entry.step = step
        stats[:relay_bindings][step] = stats[:relay_bindings][step].to_i + 1 if stats[:relay_bindings].is_a?(Hash)
        stats[:relay_results_matched] = stats[:relay_results_matched].to_i + 1
      end

      def claimed?(mrr_id) = @claimed.key?(mrr_id.to_i)
      def claimed_ids = @claimed.keys

      # The staged relays of this build without a binding (of one event when +meeting_event_id+ is given).
      def unbound(meeting_event_id: nil)
        @entries.reject(&:bound?).select { |entry| meeting_event_id.nil? || entry.meeting_event_id == meeting_event_id }
      end

      # The DB relays (DbRelays::Row) of every program of the event +meeting_event_id+ that no staged relay claims.
      def unclaimed_db_relays(meeting_event_id:)
        unclaimed(@db_relays.of_event(meeting_event_id))
      end

      private

      def unclaimed(rows) = rows.reject { |row| claimed?(row.id) }

      def bind_group!(staged, db_rows)
        staged = staged.reject(&:bound?)
        bind_by_time!(staged, db_rows)
        bind_by_swimmers!(staged.reject(&:bound?), unclaimed(db_rows))
        left_staged = staged.reject(&:bound?)
        left_db = unclaimed(db_rows)
        return claim!(left_staged.first, left_db.first.id, step: 'leftover') if left_staged.one? && left_db.one?

        record_ambiguous!(left_staged, left_db) if left_staged.any? && left_db.any?
      end

      # Step 1 (see the class comment): the unique exact time, or the tie between DB relays without swimmers.
      def bind_by_time!(staged, db_rows)
        db_by_time = db_rows.select { |row| row.hundredths.positive? }.group_by(&:hundredths)
        timed = staged.select { |entry| entry.hundredths.to_i.positive? }
        timed.group_by(&:hundredths).each { |hundredths, same_time| bind_same_time!(same_time, Array(db_by_time[hundredths]).sort_by(&:id)) }
      end

      def bind_same_time!(same_time, candidates)
        if same_time.one? && candidates.one?
          claim!(same_time.first, candidates.first.id, step: 'time')
        elsif candidates.any? && candidates.none?(&:swimmers?)
          bind_in_order!(same_time, candidates)
        end
      end

      # The tie of step 1: staged relays in source order, DB relays by id (the extra ones on either side stay unbound).
      def bind_in_order!(staged, candidates)
        staged.zip(candidates).each { |entry, row| claim!(entry, row.id, step: 'tied_time') if row }
      end

      # Step 2: the same swimmer set, one candidate each way.
      def bind_by_swimmers!(staged, db_rows)
        with_set = staged.select(&:swimmer_set)
        with_set.each do |entry|
          matches = db_rows.select { |row| same_swimmers?(row, entry.swimmer_set) }
          next unless matches.one? && with_set.one? { |other| other.swimmer_set == matches.first.swimmer_set }

          claim!(entry, matches.first.id, step: 'swimmers')
        end
      end

      def same_swimmers?(row, swimmer_set)
        row.swimmers? && row.swimmer_set == swimmer_set && !claimed?(row.id)
      end

      def record_ambiguous!(staged, db_rows)
        stats[:ambiguous_relay_bindings_count] = stats[:ambiguous_relay_bindings_count].to_i + 1
        list = (stats[:ambiguous_relay_bindings] ||= [])
        return if list.size >= AMBIGUOUS_LIMIT

        first = staged.first
        list << { program_key: first.program_key, meeting_program_id: first.meeting_program_id, team_id: first.team_id, team_key: first.team_key,
                  staged: staged.map { |entry| { import_key: entry.key, timing: entry.timing } },
                  db: db_rows.sort_by(&:id).map { |row| { id: row.id, timing: row.timing, swimmers: row.swimmer_set.size } } }
      end
    end
  end
end

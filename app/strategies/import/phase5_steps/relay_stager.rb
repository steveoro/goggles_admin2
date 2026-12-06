# frozen_string_literal: true

module Import
  module Phase5Steps
    #
    # = RelayStager
    #
    # Phase 5 step staging the relay results of a source (LT4 events, LT2 already normalized by the populator), one
    # event at a time: its relays are collected first (category and gender resolved, import key, team, program),
    # then bound to the existing MeetingRelayResults of their program (RelayBinder), then staged: one
    # data_import_meeting_relay_results row per relay result, its relay swimmers (one per leg) and relay laps, each one
    # carrying the existing MeetingRelayResult, MeetingRelaySwimmer and RelayLap ids it updates.
    #
    # == Import keys
    # GogglesDb::DataImportMeetingRelayResult.build_import_key (program key, team key, time) repeats for two relays of
    # one team with the same time in one program (Saronno 2026, 4x50 medley: two relays in 2'53.55): the second and
    # later relays with the same key get a "#2", "#3"... suffix, in source order (a rebuild gives the same keys). The
    # relay swimmer and relay lap keys derive from the relay key ("<key>-swimmer<N>", "<key>-lap<N>"). The counters
    # (relay_results_created, relay_swimmers_created, relay_laps_created) count only the rows really created.
    #
    # == Existing relay swimmers (#find_existing_mrs)
    # A leg of a bound relay is the existing relay swimmer with the same relay order (or, for an existing row without
    # a usable order, the one of the same swimmer): one row is updated in place by the commit (swimmer, badge, times),
    # two or more rows for one leg are a conflict (stats[:relay_swimmer_conflicts], never bound: the commit refuses it).
    #
    # Everything it needs from the Import::Phase5Populator goes through a StagingContext (state, lookups, parity
    # counters, record creation, ranks, progress). The step methods #create_mrr_record, #create_relay_swimmers,
    # #create_relay_laps, #find_existing_mrs and #find_existing_relay_lap are called through the context as well (see
    # StagingContext: the populator forwards them back here).
    #
    # One instance per Import::Phase5Populator; a new RelayBinder (and key counter) for every #populate! run.
    #
    # @author Steve A.
    #
    class RelayStager # rubocop:disable Metrics/ClassLength
      # Timing values of a relay leg whose split is unknown (staged as NULL, not as 0'00.00).
      UNKNOWN_TIMING = RelayLapTimings::UNKNOWN_TIMING
      # Relay swimmer conflicts kept in the stats (all of them are counted).
      CONFLICTS_LIMIT = 50

      # One relay result of the source being staged: the source +result+, its +session_order+, +event_code+,
      # +category+ / +gender+, +program_key+, +import_key+, +team_key+, +team_id+, +team_affiliation_id+,
      # +meeting_program_id+, +timing_hash+ and its RelayBinder::Entry (+binding+).
      Relay = Struct.new(:result, :session_order, :event_code, :category, :gender, :program_key, :import_key, :team_key, :team_id,
                         :team_affiliation_id, :meeting_program_id, :timing_hash, :binding, keyword_init: true)

      # The RelayBinder of the last #populate! run (its #unbound / #unclaimed_db_relays serve the relay reconciler).
      attr_reader :binder

      # == Params:
      # - context: the StagingContext of the populator
      def initialize(context:)
        @context = context
        @binder = RelayBinder.new(stats: context.stats)
      end

      # Populate relay results from source events array (LT4 format)
      # (stats: relay_results_created, relay_swimmers_created, relay_laps_created, programs_matched, errors, the
      # binding stats of RelayBinder and relay_swimmer_conflicts / relay_swimmer_conflicts_count; parity: one expected
      # row per relay result with a category, staged when its row is created by this call)
      def populate!
        start_run!
        relay_events = Array(context.source_data['events']).select { |event| event['relay'] == true }
        relay_events.each_with_index do |event, relay_idx|
          if context.extract_distance(event).blank? || context.extract_stroke(event).blank?
            context.count_unmapped_event!(event)
            next
          end

          relays = collect_relays(event, "#{relay_idx + 1}/#{relay_events.size}")
          binder.bind_event!(relays.map(&:binding))
          relays.each { |relay| stage_relay!(event, relay) }
        end
      end

      # Find an existing relay swimmer of the bound relay +meeting_relay_result_id+ for the leg +relay_order+: the one
      # row with that order; else (no row with that order) the one row of +swimmer_id+ without a usable order. Two or
      # more rows for the leg are a conflict: recorded once in the stats, nil returned (never "first wins").
      def find_existing_mrs(meeting_relay_result_id, swimmer_id, relay_order)
        return nil unless meeting_relay_result_id.to_i.positive?

        same_leg = legs_for(existing_legs(meeting_relay_result_id), swimmer_id, relay_order)
        return same_leg.first.first if same_leg.one?

        record_leg_conflict!(meeting_relay_result_id, relay_order, same_leg) if same_leg.size > 1
        nil
      end

      # Find an existing sub-fractional relay lap by its stable parent and distance identity.
      def find_existing_relay_lap(meeting_relay_swimmer_id, length_in_meters)
        return nil unless meeting_relay_swimmer_id.to_i.positive? && length_in_meters.to_i.positive?

        GogglesDb::RelayLap
          .where(
            meeting_relay_swimmer_id: meeting_relay_swimmer_id,
            length_in_meters: length_in_meters
          )
          .pick(:id)
      end

      # Create MRR record
      def create_mrr_record(import_key:, result:, timing_hash:, team_id:, team_affiliation_id:, # rubocop:disable Metrics/ParameterLists,Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
                            team_key:, meeting_program_id:, meeting_program_key:, meeting_relay_result_id:)
        rank_int, rank_non_numeric = RankAssigner.source_rank(result)
        timing_zero = timing_hash.values_at(:minutes, :seconds, :hundredths).all? { |value| value.to_i.zero? }
        disqualified_flag = context.result_disqualified?(result, rank_non_numeric:, timing_zero:)

        # create! directly (table was just truncated); see Phase5Populator#create_import_record!
        context.create_import_record!(GogglesDb::DataImportMeetingRelayResult, import_key) do |mrr|
          mrr.phase_file_path = source_path
          # DB foreign keys (may be nil for unmatched entities)
          mrr.meeting_relay_result_id = meeting_relay_result_id
          mrr.meeting_program_id = meeting_program_id
          mrr.team_id = team_id
          mrr.team_affiliation_id = team_affiliation_id
          # String keys for referencing entities when IDs are nil
          mrr.team_key = team_key
          mrr.meeting_program_key = meeting_program_key
          # Result data (rank 0 for a row not valid for ranking, whatever the source prints)
          mrr.rank = RankAssigner.staged_rank(rank_int, disqualified: disqualified_flag, out_of_race: result['out_of_race'], timing_zero:)
          mrr.minutes = timing_hash[:minutes]
          mrr.seconds = timing_hash[:seconds]
          mrr.hundredths = timing_hash[:hundredths]
          mrr.disqualified = disqualified_flag
          mrr.notes = context.disqualification_notes(result)
          mrr.out_of_race = ActiveModel::Type::Boolean.new.cast(result['out_of_race']) || false if result.key?('out_of_race')
          mrr.standard_points = (result['standard_points'] || result['standardPoints'] || 0).to_f
          mrr.meeting_points = (result['meeting_points'] || result['meetingPoints'] || 0).to_f
        end
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
        stats[:errors] << "MRR error for #{import_key}: #{e.message}"
        nil
      end

      # Create relay swimmer records for a given MRR
      # Uses lap data to extract swimmer info and timing
      def create_relay_swimmers(mrr, result, mrr_import_key, team_key:) # rubocop:disable Metrics/AbcSize
        existing_mrr_id = mrr.meeting_relay_result_id
        relay_swimmers_by_key = {}

        Array(result['laps']).each_with_index do |lap, idx|
          relay_order = idx + 1
          # Find swimmer data from Phase 3 (returns both ID and full key when matched)
          swimmer_data = context.find_swimmer_data({ 'swimmer' => lap['swimmer'] })
          swimmer_id = swimmer_data[:swimmer_id]
          swimmer_key = swimmer_data[:swimmer_key] # Full Phase 3 key if matched
          # Leg timing (nil when the source marks it unknown) and the cumulative distance of the leg
          delta = RelayLapTimings.unknown_split?(lap) ? UNKNOWN_TIMING : context.parse_timing_string(lap['delta'])
          rs_import_key = "#{mrr_import_key}-swimmer#{relay_order}"

          # create! directly (table was just truncated); see Phase5Populator#create_import_record!
          relay_swimmers_by_key[rs_import_key] = context.create_import_record!(GogglesDb::DataImportMeetingRelaySwimmer, rs_import_key) do |rs|
            rs.parent_import_key = mrr_import_key
            rs.phase_file_path = source_path
            # DB foreign keys (may be nil for unmatched entities)
            rs.meeting_relay_result_id = existing_mrr_id
            rs.meeting_relay_swimmer_id = context.find_existing_mrs(existing_mrr_id, swimmer_id, relay_order)
            rs.swimmer_id = swimmer_id
            rs.badge_id = context.find_badge_id(swimmer_key: swimmer_key, team_key: team_key)
            # String keys for referencing entities when IDs are nil (Full Phase 3 key if matched)
            rs.swimmer_key = swimmer_key
            rs.meeting_relay_result_key = mrr_import_key
            # Leg data
            rs.relay_order = relay_order
            rs.length_in_meters = RelayLapTimings.length_of(lap)
            rs.minutes, rs.seconds, rs.hundredths = delta.values_at(:minutes, :seconds, :hundredths)
          end
          stats[:relay_swimmers_created] += 1 if context.last_record_created?
        rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
          stats[:errors] << "RelaySwimmer error for #{rs_import_key}: #{e.message}"
        end

        relay_swimmers_by_key
      end

      # Create relay lap records for a given MRR
      # relay_swimmers_by_key reuses the just-created MRS rows instead of re-querying per leg
      def create_relay_laps(mrr, result, mrr_import_key, relay_swimmers_by_key: nil) # rubocop:disable Metrics/AbcSize
        previous_from_start = { minutes: 0, seconds: 0, hundredths: 0 }

        Array(result['laps']).each_with_index do |lap, idx|
          relay_order = idx + 1
          length = RelayLapTimings.length_of(lap)
          next if length.zero?

          # Real LT4 relay data has only 'delta', not cumulative 'timing'
          delta, from_start = timings.relay_lap_timings(lap, previous_from_start)
          lap_import_key = "#{mrr_import_key}-lap#{relay_order}"
          # Reference the relay swimmer for this leg
          relay_swimmer_import_key = "#{mrr_import_key}-swimmer#{relay_order}"
          relay_swimmer = relay_swimmers_by_key&.[](relay_swimmer_import_key) ||
                          GogglesDb::DataImportMeetingRelaySwimmer.find_by(import_key: relay_swimmer_import_key, phase_file_path: source_path)

          # create! directly (table was just truncated); see Phase5Populator#create_import_record!
          context.create_import_record!(GogglesDb::DataImportRelayLap, lap_import_key) do |record|
            record.parent_import_key = mrr_import_key
            record.phase_file_path = source_path
            # DB foreign keys (may be nil for unmatched entities)
            record.meeting_relay_result_id = mrr.meeting_relay_result_id
            record.relay_lap_id = context.find_existing_relay_lap(relay_swimmer&.meeting_relay_swimmer_id, length)
            # String key for referencing parent relay swimmer
            record.meeting_relay_swimmer_key = relay_swimmer_import_key
            # Lap data
            record.length_in_meters = length
            record.minutes, record.seconds, record.hundredths = delta.values_at(:minutes, :seconds, :hundredths)
            record.minutes_from_start, record.seconds_from_start, record.hundredths_from_start = from_start.values_at(:minutes, :seconds, :hundredths)
          end

          stats[:relay_laps_created] += 1 if context.last_record_created?
          previous_from_start = from_start
        rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
          stats[:errors] << "RelayLap error for #{lap_import_key}: #{e.message}"
        end
      end

      private

      attr_reader :context

      def source_path = context.source_path
      def stats = context.stats
      def timings = @timings ||= RelayLapTimings.new(parse_timing: context.method(:parse_timing_string))

      # A new binder, key counter and relay swimmer index for this run.
      def start_run!
        RelayBinder.reset_stats!(stats)
        stats.merge!(relay_swimmer_conflicts: [], relay_swimmer_conflicts_count: 0)
        @binder = RelayBinder.new(stats:)
        @key_counts = Hash.new(0)
        @existing_legs = {}
        @recorded_conflicts = Set.new
      end

      # The relays of +event+ that have a category, in source order (see Relay), each with its RelayBinder::Entry.
      def collect_relays(event, event_progress)
        event_code = context.build_event_key(event) # (matches EventSolver's key: the Phase 4 mapping and the program key)
        session_order = context.session_order_for_event(event)
        meeting_event_id = context.find_meeting_event_id(session_order, event_code)
        results = Array(event['results'])

        results.each_with_index.filter_map do |result, res_idx|
          # Category and gender of the relay (Import::RelayCategory, Import::RelayGender, tallied by the integrator):
          # an unresolved one has no category and is never staged (no fallback to the raw source code)
          integrated = context.data_integrator.integrate_relay_result(result: result, event: event, session_order:, event_code:)
          context.broadcast_progress(
            "Processing MRR for #{event_code} #{integrated[:category]} #{integrated[:gender]} (#{event_progress}, #{res_idx + 1}/#{results.size})...",
            res_idx + 1, results.size
          )
          next if integrated[:category].blank?

          build_relay(result, integrated, session_order:, event_code:, meeting_event_id:)
        end
      end

      def build_relay(result, integrated, session_order:, event_code:, meeting_event_id:) # rubocop:disable Metrics/AbcSize
        category = integrated[:category]
        gender = integrated[:gender]
        program_key = context.build_program_key(session_order, event_code, category, gender)
        context.count_expected!(program_key)
        team_key = context.build_team_key_from_result(result)
        import_key = unique_import_key(GogglesDb::DataImportMeetingRelayResult.build_import_key(program_key, team_key, result['timing'] || '0'))
        team_id = context.find_team_id(result)
        meeting_program_id = gender.present? ? context.find_meeting_program_id(session_order, event_code, category, gender) : nil
        stats[:programs_matched] += 1 if meeting_program_id
        timing_hash = context.parse_timing_string(result['timing'])

        binding = RelayBinder::Entry.new(
          key: import_key, program_key:, meeting_event_id:, meeting_program_id:, team_id:, team_key:, timing: result['timing'],
          hundredths: (timing_hash[:minutes].to_i * 6000) + (timing_hash[:seconds].to_i * 100) + timing_hash[:hundredths].to_i,
          swimmer_ids: Array(result['laps']).map { |lap| context.find_swimmer_data({ 'swimmer' => lap['swimmer'] })[:swimmer_id] }
        )
        Relay.new(result:, session_order:, event_code:, category:, gender:, program_key:, import_key:, team_key:, team_id:, meeting_program_id:,
                  timing_hash:, binding:, team_affiliation_id: context.find_team_affiliation_id(team_id, team_key: team_key))
      end

      # +key+ for the first relay of the run with that engine key, then "<key>#2", "<key>#3"... (source order).
      def unique_import_key(key)
        @key_counts[key] += 1
        @key_counts[key] == 1 ? key : "#{key}##{@key_counts[key]}"
      end

      # Stages one collected relay (bound or not) with its swimmers and laps, and registers its program.
      def stage_relay!(event, relay) # rubocop:disable Metrics/AbcSize
        mrr = context.create_mrr_record(
          import_key: relay.import_key, result: relay.result, timing_hash: relay.timing_hash, team_id: relay.team_id,
          team_affiliation_id: relay.team_affiliation_id, team_key: relay.team_key, meeting_program_id: relay.meeting_program_id,
          meeting_program_key: relay.program_key, meeting_relay_result_id: relay.binding.mrr_id
        )
        return unless mrr

        if context.last_record_created?
          context.count_staged!(relay.program_key)
          stats[:relay_results_created] += 1
        end
        context.pool_for_ranking!(event, mrr, relay.result, relay.program_key)
        relay_swimmers_by_key = context.create_relay_swimmers(mrr, relay.result, relay.import_key, team_key: relay.team_key)
        context.create_relay_laps(mrr, relay.result, relay.import_key, relay_swimmers_by_key: relay_swimmers_by_key)

        # Register program in phase5 output (metadata only; the event key is the event code of a relay)
        context.add_to_programs(session_order: relay.session_order, event_key: relay.event_code, event_code: relay.event_code,
                                category: relay.category, gender: relay.gender, meeting_program_id: relay.meeting_program_id, relay: true)
      end

      # [[id, relay_order, swimmer_id]] of the existing relay swimmers of +mrr_id+ (one query per relay).
      def existing_legs(mrr_id)
        (@existing_legs ||= {})[mrr_id.to_i] ||= GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: mrr_id)
                                                                               .order(:id).pluck(:id, :relay_order, :swimmer_id)
      end

      # The existing legs ([id, relay_order, swimmer_id]) of +legs+ with +relay_order+; when none, the ones of +swimmer_id+
      # without a usable order.
      def legs_for(legs, swimmer_id, relay_order)
        same_order = legs.select { |_id, order, _swimmer| order.to_i == relay_order.to_i }
        return same_order if same_order.any? || swimmer_id.to_i.zero?

        legs.select { |_id, order, swimmer| order.to_i <= 0 && swimmer == swimmer_id }
      end

      def record_leg_conflict!(mrr_id, relay_order, rows)
        return unless (@recorded_conflicts ||= Set.new).add?([mrr_id.to_i, relay_order.to_i])

        stats[:relay_swimmer_conflicts_count] = stats[:relay_swimmer_conflicts_count].to_i + 1
        list = (stats[:relay_swimmer_conflicts] ||= [])
        list << { meeting_relay_result_id: mrr_id.to_i, relay_order: relay_order.to_i, mrs_ids: rows.map(&:first) } if list.size < CONFLICTS_LIMIT
      end
    end
  end
end

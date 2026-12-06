# frozen_string_literal: true

module Import
  module Phase5Steps
    #
    # = RelayStager
    #
    # Phase 5 step staging the relay results of a source (LT4 events, LT2 already normalized by the populator):
    # one data_import_meeting_relay_results row per relay result (import key from program, team and timing), its
    # relay swimmers (one per leg) and relay laps, each one bound to the existing MeetingRelayResult,
    # MeetingRelaySwimmer and RelayLap rows when found.
    #
    # Everything it needs from the Import::Phase5Populator goes through a StagingContext (state, lookups, parity
    # counters, record creation, ranks, progress). The step methods #create_mrr_record, #create_relay_swimmers,
    # #create_relay_laps, #find_existing_mrr, #find_existing_mrs and #find_existing_relay_lap are called through the
    # context as well (see StagingContext: the populator forwards them back here).
    #
    # One instance per Import::Phase5Populator (its existing-relays index lives as long as the populator).
    #
    # @author Steve A.
    #
    class RelayStager # rubocop:disable Metrics/ClassLength
      # Timing values of a relay leg whose split is unknown (staged as NULL, not as 0'00.00).
      UNKNOWN_TIMING = { minutes: nil, seconds: nil, hundredths: nil }.freeze

      # == Params:
      # - context: the StagingContext of the populator
      def initialize(context:)
        @context = context
      end

      # Populate relay results from source events array (LT4 format)
      # (stats: relay_results_created, relay_swimmers_created, relay_laps_created, programs_matched, errors;
      # parity: one expected row per relay result with a category, staged when its row is created by this call)
      def populate! # rubocop:disable Metrics/AbcSize,Metrics/MethodLength,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        events = context.source_data['events'] || []
        relay_events = events.select { |e| e['relay'] == true }
        total_relay = relay_events.size

        relay_events.each_with_index do |event, relay_idx| # rubocop:disable Metrics/BlockLength
          # Broadcast progress every relay event
          distance = context.extract_distance(event)
          stroke = context.extract_stroke(event)
          if distance.blank? || stroke.blank?
            context.count_unmapped_event!(event)
            next
          end

          # Build event_key matching EventSolver's format (for Phase 4 mapping lookup)
          event_key = context.build_event_key(event)
          event_code = event_key # Use same for display and program key
          # Get session_order from Phase 4 mapping (reflects any edits made in Phase 4 review)
          session_order = context.session_order_for_event(event)
          results = Array(event['results'])
          results_x_event_tot = results.size

          results.each_with_index do |result, res_idx| # rubocop:disable Metrics/BlockLength
            # Category and gender of the relay (Import::RelayCategory, Import::RelayGender, tallied by the integrator):
            # an unresolved one has no category and is never staged (no fallback to the raw source code)
            integrated = context.data_integrator.integrate_relay_result(result: result, event: event, session_order:, event_code:)
            gender = integrated[:gender]
            category = integrated[:category]
            context.broadcast_progress(
              "Processing MRR for #{event_code} #{category} #{gender} (#{relay_idx + 1}/#{total_relay}, #{res_idx + 1}/#{results_x_event_tot})...",
              res_idx + 1, results_x_event_tot
            )
            next if category.blank?

            # Generate keys
            program_key = context.build_program_key(session_order, event_code, category, gender)
            context.count_expected!(program_key)
            team_key = context.build_team_key_from_result(result)
            timing_string = result['timing'] || '0'
            import_key = GogglesDb::DataImportMeetingRelayResult.build_import_key(program_key, team_key, timing_string)

            # Find entity IDs from phase files
            team_id = context.find_team_id(result)
            team_affiliation_id = context.find_team_affiliation_id(team_id, team_key: team_key)
            meeting_program_id = gender.present? ? context.find_meeting_program_id(session_order, event_code, category, gender) : nil
            stats[:programs_matched] += 1 if meeting_program_id

            # Find existing MRR if all IDs present (for potential UPDATE)
            meeting_relay_result_id = context.find_existing_mrr(meeting_program_id, team_id) if meeting_program_id && team_id

            # Parse timing
            timing_hash = context.parse_timing_string(result['timing'])

            # Create MRR record
            mrr = context.create_mrr_record(
              import_key: import_key,
              result: result,
              timing_hash: timing_hash,
              team_id: team_id,
              team_affiliation_id: team_affiliation_id,
              team_key: team_key,
              meeting_program_id: meeting_program_id,
              meeting_program_key: program_key,
              meeting_relay_result_id: meeting_relay_result_id
            )

            next unless mrr

            context.count_staged!(program_key) if context.last_record_created?
            stats[:relay_results_created] += 1
            context.pool_for_ranking!(event, mrr, result, program_key)

            # Create relay swimmers and laps
            relay_swimmers_by_key = context.create_relay_swimmers(mrr, result, import_key, team_key: team_key)
            context.create_relay_laps(mrr, result, import_key, relay_swimmers_by_key: relay_swimmers_by_key)

            # Register program in phase5 output (metadata only)
            context.add_to_programs(
              session_order: session_order,
              event_key: event_key,
              event_code: event_code,
              category: category,
              gender: gender,
              meeting_program_id: meeting_program_id,
              relay: true
            )
          end
        end
      end

      # Find existing MeetingRelayResult for UPDATE operations
      def find_existing_mrr(meeting_program_id, team_id)
        return nil unless meeting_program_id && team_id

        existing_mrrs_for_program(meeting_program_id)[team_id]
      end

      # Find an existing relay swimmer by its stable parent, swimmer, and order identity.
      def find_existing_mrs(meeting_relay_result_id, swimmer_id, relay_order)
        return nil unless meeting_relay_result_id.to_i.positive? && swimmer_id.to_i.positive?

        GogglesDb::MeetingRelaySwimmer
          .where(
            meeting_relay_result_id: meeting_relay_result_id,
            swimmer_id: swimmer_id,
            relay_order: relay_order
          )
          .pick(:id)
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

        timing_zero = timing_hash[:minutes].to_i.zero? && timing_hash[:seconds].to_i.zero? && timing_hash[:hundredths].to_i.zero?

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
        laps = result['laps'] || []
        existing_mrr_id = mrr.meeting_relay_result_id
        relay_swimmers_by_key = {}

        laps.each_with_index do |lap, idx|
          relay_order = idx + 1

          # Find swimmer data from Phase 3 (returns both ID and full key when matched)
          # Builds a mock result hash for the lap swimmer
          lap_result = { 'swimmer' => lap['swimmer'] }
          swimmer_data = context.find_swimmer_data(lap_result)
          swimmer_id = swimmer_data[:swimmer_id]
          swimmer_key = swimmer_data[:swimmer_key] # Full Phase 3 key if matched
          badge_id = context.find_badge_id(swimmer_key: swimmer_key, team_key: team_key)
          existing_mrs_id = context.find_existing_mrs(existing_mrr_id, swimmer_id, relay_order)

          # Parse lap timing for MRS (each lap is the swimmer's leg timing; nil when the source marks it unknown)
          delta = unknown_split?(lap) ? UNKNOWN_TIMING : context.parse_timing_string(lap['delta'])

          # Extract distance from lap
          distance_str = lap['distance'] || lap['length_in_meters'] || lap['lengthInMeters']
          length = distance_str.to_s.gsub(/\D/, '').to_i

          rs_import_key = "#{mrr_import_key}-swimmer#{relay_order}"

          # create! directly (table was just truncated); see Phase5Populator#create_import_record!
          relay_swimmers_by_key[rs_import_key] = context.create_import_record!(GogglesDb::DataImportMeetingRelaySwimmer, rs_import_key) do |rs|
            rs.parent_import_key = mrr_import_key
            rs.phase_file_path = source_path
            # DB foreign keys (may be nil for unmatched entities)
            rs.meeting_relay_result_id = existing_mrr_id
            rs.meeting_relay_swimmer_id = existing_mrs_id
            rs.swimmer_id = swimmer_id
            rs.badge_id = badge_id
            # String keys for referencing entities when IDs are nil (Full Phase 3 key if matched)
            rs.swimmer_key = swimmer_key
            rs.meeting_relay_result_key = mrr_import_key
            # Leg data
            rs.relay_order = relay_order
            rs.length_in_meters = length
            rs.minutes = delta[:minutes]
            rs.seconds = delta[:seconds]
            rs.hundredths = delta[:hundredths]
          end

          stats[:relay_swimmers_created] += 1
        rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
          stats[:errors] << "RelaySwimmer error for #{rs_import_key}: #{e.message}"
        end

        relay_swimmers_by_key
      end

      # Create relay lap records for a given MRR
      # relay_swimmers_by_key reuses the just-created MRS rows instead of re-querying per leg
      def create_relay_laps(mrr, result, mrr_import_key, relay_swimmers_by_key: nil) # rubocop:disable Metrics/AbcSize,Metrics/MethodLength,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        laps = result['laps'] || []
        previous_from_start = { minutes: 0, seconds: 0, hundredths: 0 }

        laps.each_with_index do |lap, idx|
          relay_order = idx + 1

          # Parse distance: "50m" → 50
          distance_str = lap['distance'] || lap['length_in_meters'] || lap['lengthInMeters']
          length = distance_str.to_s.gsub(/\D/, '').to_i
          next if length.zero?

          # Parse delta (split time) from source
          # Real LT4 relay data has only 'delta', not cumulative 'timing'
          delta, from_start = relay_lap_timings(lap, previous_from_start)

          lap_import_key = "#{mrr_import_key}-lap#{relay_order}"
          # Reference the relay swimmer for this leg
          relay_swimmer_import_key = "#{mrr_import_key}-swimmer#{relay_order}"

          relay_swimmer = relay_swimmers_by_key&.[](relay_swimmer_import_key) ||
                          GogglesDb::DataImportMeetingRelaySwimmer.find_by(
                            import_key: relay_swimmer_import_key,
                            phase_file_path: source_path
                          )
          existing_relay_lap_id = context.find_existing_relay_lap(
            relay_swimmer&.meeting_relay_swimmer_id,
            length
          )

          # create! directly (table was just truncated); see Phase5Populator#create_import_record!
          context.create_import_record!(GogglesDb::DataImportRelayLap, lap_import_key) do |record|
            record.parent_import_key = mrr_import_key
            record.phase_file_path = source_path
            # DB foreign keys (may be nil for unmatched entities)
            record.meeting_relay_result_id = mrr.meeting_relay_result_id
            record.relay_lap_id = existing_relay_lap_id
            # String key for referencing parent relay swimmer
            record.meeting_relay_swimmer_key = relay_swimmer_import_key
            # Lap data
            record.length_in_meters = length
            record.minutes = delta[:minutes]
            record.seconds = delta[:seconds]
            record.hundredths = delta[:hundredths]
            record.minutes_from_start = from_start[:minutes]
            record.seconds_from_start = from_start[:seconds]
            record.hundredths_from_start = from_start[:hundredths]
          end

          stats[:relay_laps_created] += 1
          previous_from_start = from_start
        rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
          stats[:errors] << "RelayLap error for #{lap_import_key}: #{e.message}"
        end
      end

      private

      attr_reader :context

      def source_path = context.source_path
      def stats = context.stats

      # Lazily preloads the existing MRRs of a program as { team_id => mrr_id }:
      # one query per program instead of one per result.
      def existing_mrrs_for_program(meeting_program_id)
        @existing_mrrs_for_program ||= {}
        @existing_mrrs_for_program[meeting_program_id] ||= GogglesDb::MeetingRelayResult
                                                           .where(meeting_program_id: meeting_program_id)
                                                           .order(:id)
                                                           .pluck(:team_id, :id)
                                                           .each_with_object({}) do |(team_id, id), index|
                                                             index[team_id] ||= id
                                                           end
      end

      # True for a relay leg whose split the source marks as unknown ('delta' => '': the PDF extraction, when the
      # PDF prints no time for that leg). A leg without the 'delta' key keeps the 'timing' fallback.
      def unknown_split?(lap)
        lap['delta'].is_a?(String) && lap['delta'].strip.empty?
      end

      # [delta, from_start] of a relay leg. Known splits: delta from 'delta' (else 'timing'), from start = previous +
      # delta. An unknown split: delta nil, from start = the leg's 'timing' (the cumulative time) or nil; after an
      # unknown cumulative the next from start is its own 'timing' or nil as well.
      def relay_lap_timings(lap, previous_from_start)
        cumulative = context.parse_timing_string(lap['timing']) if lap['timing'].present?
        return [UNKNOWN_TIMING, cumulative || UNKNOWN_TIMING] if unknown_split?(lap)

        delta = context.parse_timing_string(lap['delta'] || lap['timing'])
        return [delta, cumulative || UNKNOWN_TIMING] if previous_from_start[:minutes].nil?

        [delta, compute_timing_sum(previous_from_start, delta)]
      end

      # Compute cumulative timing: sum of timing1 + timing2
      # Uses Timing wrapper for accurate addition with overflow handling
      def compute_timing_sum(timing1, timing2)
        timing1_obj = Timing.new(
          minutes: timing1[:minutes],
          seconds: timing1[:seconds],
          hundredths: timing1[:hundredths]
        )
        timing2_obj = Timing.new(
          minutes: timing2[:minutes],
          seconds: timing2[:seconds],
          hundredths: timing2[:hundredths]
        )
        sum_timing = timing1_obj + timing2_obj

        {
          minutes: sum_timing.minutes,
          seconds: sum_timing.seconds,
          hundredths: sum_timing.hundredths
        }
      end
    end
  end
end

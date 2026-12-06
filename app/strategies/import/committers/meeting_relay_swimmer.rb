# frozen_string_literal: true

module Import
  module Committers
    #
    # = MeetingRelaySwimmer
    #
    # Commits MeetingRelaySwimmer entities to the production DB.
    # Converts from DataImportMeetingRelaySwimmer temporary records.
    #
    # A leg of an existing relay is updated in place: the row bound by Phase 5 ('meeting_relay_swimmer_id'), else the
    # one existing row of the relay with the same relay order (a relay bound after the staging, e.g. in Step 5). Two or
    # more existing rows for one leg are a conflict: refused (raised), never "first wins". When the swimmer of an
    # updated leg changes, its relay laps follow it (swimmer, team and relay realigned, one logged UPDATE).
    #
    class MeetingRelaySwimmer
      include LegacyPersistence

      attr_reader :stats, :logger, :sql_log

      # Stroke type order for medley relays (MI):
      # 1st = Backstroke, 2nd = Breaststroke, 3rd = Butterfly, 4th = Freestyle
      MEDLEY_STROKE_ORDER = {
        1 => GogglesDb::StrokeType::BACKSTROKE_ID,
        2 => GogglesDb::StrokeType::BREASTSTROKE_ID,
        3 => GogglesDb::StrokeType::BUTTERFLY_ID,
        4 => GogglesDb::StrokeType::FREESTYLE_ID
      }.freeze

      def initialize(stats:, logger:, sql_log:)
        @stats = stats
        @logger = logger
        @sql_log = sql_log
      end
      # -----------------------------------------------------------------------

      # Commit a MeetingRelaySwimmer from a data_import record.
      # @param data_import_mrs [GogglesDb::DataImportMeetingRelaySwimmer] the temp record (its meeting_relay_result_id
      #   set to the committed relay)
      # @param team_id [Integer] the team of the parent relay (for the relay laps realigned to an updated leg)
      # Returns the committed row ID or raises an error.
      def commit(data_import_mrs, team_id: nil)
        mrr_id = data_import_mrs.meeting_relay_result_id
        relay_order = data_import_mrs.relay_order.to_i
        attributes = normalize_attributes(data_import_mrs)

        # Compute missing timing (delta or absolute) from previous swimmer if available
        previous_swimmer = find_previous_relay_swimmer(mrr_id, relay_order)
        attributes = compute_missing_timing(attributes, previous_swimmer)

        # An existing leg (bound by Phase 5, else the one of the same relay order): updated in place
        existing = existing_leg(data_import_mrs, mrr_id, relay_order)
        return update_leg!(existing, attributes, team_id:) if existing

        # Create new MRS
        model = GogglesDb::MeetingRelaySwimmer.new(attributes)
        model.save!
        mrs_rows_for(mrr_id) << model
        created_ids << model.id
        sql_log << SqlMaker.new(row: model).log_insert
        stats[:mrss_created] += 1
        logger.log_success(entity_type: 'MRS', entity_id: model.id, action: 'created')
        Rails.logger.info("[MRS] Created ID=#{model.id}, swimmer=#{data_import_mrs.swimmer_id}")
        model.id
      rescue ActiveRecord::RecordInvalid => e
        model_row = e.record || model
        error_details = if model_row
                          GogglesDb::ValidationErrorTools.recursive_error_for(model_row)
                        else
                          e.message
                        end

        entity_key = data_import_mrs.import_key
        stats[:errors] << "MRS error (#{entity_key}): #{error_details}"
        logger.log_validation_error(
          entity_type: 'MeetingRelaySwimmer',
          entity_key: entity_key,
          entity_id: model_row&.id,
          model_row: model_row,
          error: e
        )
        Rails.logger.error("[MRS] ERROR: #{error_details}")
        raise
      end
      # -----------------------------------------------------------------------

      private

      # Ids of the rows created by this committer (never taken for an existing leg).
      def created_ids = @created_ids ||= Set.new

      # The existing row of the leg: the bound one ('meeting_relay_swimmer_id'), else the one existing row of the relay
      # with the same relay order; raises on two or more such rows (a conflict Phase 5 reports as well).
      def existing_leg(data_import_mrs, mrr_id, relay_order)
        mrs_id = data_import_mrs.meeting_relay_swimmer_id.to_i
        return mrs_rows_for(mrr_id).find { |row| row.id == mrs_id } || GogglesDb::MeetingRelaySwimmer.find_by(id: mrs_id) if mrs_id.positive?
        return nil unless mrr_id.to_i.positive? && relay_order.positive?

        same_leg = mrs_rows_for(mrr_id).select { |row| row.relay_order.to_i == relay_order && created_ids.exclude?(row.id) }
        return same_leg.first unless same_leg.size > 1

        message = "MRS conflict (#{data_import_mrs.import_key}): relay #{mrr_id} holds #{same_leg.size} swimmers for leg #{relay_order} " \
                  "(ids #{same_leg.map(&:id).sort.join(', ')}): remove the extra ones first"
        stats[:errors] << message
        raise StandardError, message
      end

      # Updates the existing leg row with the changed attributes; its relay laps follow a new swimmer. Returns its id.
      def update_leg!(existing, attributes, team_id:)
        changes = changes_for_update(existing, attributes)
        if changes.any?
          existing.assign_attributes(changes)
          existing.save!
          sql_log << SqlMaker.new(row: existing).log_update(changes)
          stats[:mrss_updated] += 1
          logger.log_success(entity_type: 'MRS', entity_id: existing.id, action: 'updated')
          Rails.logger.info("[MRS] Updated ID=#{existing.id}")
        end
        realign_relay_laps!(existing, team_id:) if changes.key?('swimmer_id')
        mrs_rows_for(existing.meeting_relay_result_id) << existing unless mrs_rows_for(existing.meeting_relay_result_id).include?(existing)
        existing.id
      end

      # The relay laps of +mrs+ follow its (new) swimmer, the parent relay and +team_id+ (same shape as
      # IndividualOverwrite#bulk_lap_realign_sql): one logged UPDATE, run locally too; none without such laps.
      def realign_relay_laps!(mrs, team_id:)
        count = GogglesDb::RelayLap.unscoped.where(meeting_relay_swimmer_id: mrs.id).count
        return if count.zero?

        connection = GogglesDb::RelayLap.connection
        changes = { swimmer_id: mrs.swimmer_id, meeting_relay_result_id: mrs.meeting_relay_result_id, team_id: }.compact
        set_clause = changes.map { |column, value| "#{connection.quote_column_name(column)}=#{connection.quote(value)}" }.join(', ')
        sql = "UPDATE #{connection.quote_table_name(GogglesDb::RelayLap.table_name)} SET #{set_clause} " \
              "WHERE #{connection.quote_column_name(:meeting_relay_swimmer_id)}=#{connection.quote(mrs.id)};"
        sql_log << sql
        connection.update(sql)
        stats[:relay_laps_realigned] = stats.fetch(:relay_laps_realigned, 0) + count
      end

      # Resolve stroke_type_id based on relay type and swimmer order
      # @param import_key [String] e.g., "5-M4X50MI-M80-X/team-timing-swimmer1"
      # @param relay_order [Integer] swimmer's order in the relay (1-4)
      # @return [Integer] stroke_type_id
      def resolve_stroke_type_id(import_key, relay_order)
        # Extract event code from import_key (format: "session-EVENT_CODE-category-gender/...")
        # e.g., "5-M4X50MI-M80-X/..." -> "M4X50MI"
        event_code = import_key.split('-')[1] || ''

        # Check if it's a medley relay (ends with "MI")
        if event_code.end_with?('MI')
          # Medley: stroke depends on swimmer order
          MEDLEY_STROKE_ORDER[relay_order] || GogglesDb::StrokeType::FREESTYLE_ID
        else
          # Other relays (SL, etc.): all swimmers use freestyle
          GogglesDb::StrokeType::FREESTYLE_ID
        end
      end
      # -----------------------------------------------------------------------

      # Lazily-preloaded MRS rows per MRR (one query per relay); rows committed
      # during this run are appended so previous-leg lookups see them in-transaction.
      def mrs_rows_for(mrr_id)
        (@mrs_rows_by_mrr ||= {})[mrr_id] ||=
          GogglesDb::MeetingRelaySwimmer.where(meeting_relay_result_id: mrr_id).to_a
      end

      # Find the previous relay swimmer for timing computation
      # @param mrr_id [Integer] meeting_relay_result_id
      # @param current_order [Integer] current swimmer's relay_order
      # @return [GogglesDb::MeetingRelaySwimmer, nil] previous swimmer or nil if not found
      def find_previous_relay_swimmer(mrr_id, current_order)
        return nil unless mrr_id && current_order.to_i > 1

        mrs_rows_for(mrr_id)
          .select { |row| row.relay_order.to_i < current_order.to_i }
          .max_by { |row| row.relay_order.to_i }
      end

      # Check if timing components are present in attributes
      # @param attrs [Hash] the attributes hash
      # @param type [Symbol] :delta or :absolute
      # @return [Boolean] true if any timing component is present and non-zero
      def timing_present?(attrs, type)
        case type
        when :delta
          attrs['minutes'].to_i.positive? || attrs['seconds'].to_i.positive? || attrs['hundredths'].to_i.positive?
        when :absolute
          attrs['minutes_from_start'].to_i.positive? || attrs['seconds_from_start'].to_i.positive? || attrs['hundredths_from_start'].to_i.positive?
        else
          false
        end
      end

      # Compute missing timing (delta or absolute) from previous swimmer
      # @param attributes [Hash] current swimmer attributes
      # @param previous_swimmer [GogglesDb::MeetingRelaySwimmer, nil] previous swimmer record
      # @return [Hash] updated attributes with computed timing
      def compute_missing_timing(attributes, previous_swimmer)
        delta_present = timing_present?(attributes, :delta)
        absolute_present = timing_present?(attributes, :absolute)

        # Both present or neither present: nothing to compute
        return attributes if delta_present == absolute_present

        if delta_present && !absolute_present
          # Compute absolute = previous_absolute + delta
          delta = Timing.new(
            minutes: attributes['minutes'].to_i,
            seconds: attributes['seconds'].to_i,
            hundredths: attributes['hundredths'].to_i
          )

          if previous_swimmer
            prev_absolute = Timing.new(
              minutes: previous_swimmer.minutes_from_start.to_i,
              seconds: previous_swimmer.seconds_from_start.to_i,
              hundredths: previous_swimmer.hundredths_from_start.to_i
            )
            new_absolute = prev_absolute + delta
          else
            # First swimmer: absolute = delta
            new_absolute = delta
          end

          attributes['minutes_from_start'] = new_absolute.minutes
          attributes['seconds_from_start'] = new_absolute.seconds
          attributes['hundredths_from_start'] = new_absolute.hundredths
          Rails.logger.debug { "[MRS] Computed absolute timing: #{new_absolute}" }

        elsif absolute_present && !delta_present
          # Compute delta = absolute - previous_absolute
          curr_absolute = Timing.new(
            minutes: attributes['minutes_from_start'].to_i,
            seconds: attributes['seconds_from_start'].to_i,
            hundredths: attributes['hundredths_from_start'].to_i
          )

          if previous_swimmer
            prev_absolute = Timing.new(
              minutes: previous_swimmer.minutes_from_start.to_i,
              seconds: previous_swimmer.seconds_from_start.to_i,
              hundredths: previous_swimmer.hundredths_from_start.to_i
            )
            new_delta = curr_absolute - prev_absolute
          else
            # First swimmer: delta = absolute
            new_delta = curr_absolute
          end

          attributes['minutes'] = new_delta.minutes
          attributes['seconds'] = new_delta.seconds
          attributes['hundredths'] = new_delta.hundredths
          Rails.logger.debug { "[MRS] Computed delta timing: #{new_delta}" }
        end

        attributes
      end
      # -----------------------------------------------------------------------

      def normalize_attributes(data_import_mrs)
        relay_order = integer_or_nil(data_import_mrs.relay_order)
        stroke_type_id = resolve_stroke_type_id(data_import_mrs.import_key, relay_order)

        {
          'meeting_relay_result_id' => data_import_mrs.meeting_relay_result_id,
          'swimmer_id' => data_import_mrs.swimmer_id,
          'badge_id' => data_import_mrs.badge_id,
          'stroke_type_id' => stroke_type_id,
          'relay_order' => relay_order,
          'minutes' => integer_or_nil(data_import_mrs.minutes),
          'seconds' => integer_or_nil(data_import_mrs.seconds),
          'hundredths' => integer_or_nil(data_import_mrs.hundredths),
          'minutes_from_start' => integer_or_nil(data_import_mrs.minutes_from_start),
          'seconds_from_start' => integer_or_nil(data_import_mrs.seconds_from_start),
          'hundredths_from_start' => integer_or_nil(data_import_mrs.hundredths_from_start),
          'reaction_time' => decimal_or_nil(data_import_mrs.reaction_time),
          'length_in_meters' => integer_or_nil(data_import_mrs.length_in_meters)
        }.compact
      end
      # -----------------------------------------------------------------------

      def integer_or_nil(value)
        return nil if value.blank?

        value.to_i
      end

      def decimal_or_nil(value)
        return nil if value.blank?

        value.to_d
      end
      # -----------------------------------------------------------------------

      def attributes_changed?(model, new_attributes)
        changes_for_update(model, new_attributes).any?
      end
      # -----------------------------------------------------------------------
    end
  end
end

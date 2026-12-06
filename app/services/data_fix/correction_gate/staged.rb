# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::Staged
    #
    # The Phase 5 staging rows of one source (data_import_* tables, keyed by the phase file path), read with plain
    # SELECTs (+pluck+) as Hashes with symbol keys:
    #
    # - #individuals / #relays: +:import_key+, +:program_key+, +:program_id+ (an existing program, or nil), +:bound_id+
    #   (the MIR / MRR the row is bound to, or nil), +:team_id+, +:team_key+, +:rank+, +:time+ (hundredths, nil when
    #   zero), +:dsq+, +:notes+, +:out_of_race+, +:points+ (standard points, nil when zero), the program key parts
    #   (+:session_order+, +:event+, +:category+, +:gender+: see .parse_program_key); individuals add +:swimmer_id+ and
    #   +:swimmer_key+;
    # - #laps: the staged laps that carry a time; #relay_laps_added: the staged relay laps with a time bound to no
    #   existing relay lap;
    # - #relay_legs_added: the staged relay swimmers not bound to an existing one ({ swimmer_key:, relay_key: }).
    #
    class Staged
      RESULT_COLUMNS = %i[import_key meeting_program_key meeting_program_id team_id team_key rank minutes seconds hundredths
                          disqualified notes out_of_race standard_points].freeze
      TIME_COLUMNS = %i[minutes seconds hundredths minutes_from_start seconds_from_start hundredths_from_start].freeze

      attr_reader :source_path

      def initialize(source_path)
        @source_path = source_path.to_s
      end

      def individuals
        @individuals ||= rows(GogglesDb::DataImportMeetingIndividualResult, %i[meeting_individual_result_id swimmer_id swimmer_key])
      end

      def relays
        @relays ||= rows(GogglesDb::DataImportMeetingRelayResult, %i[meeting_relay_result_id])
      end

      # The staged laps that carry a time: [{ parent_key: (import key of the result), length: }, ...] (the commit
      # writes them over the lap of the same length of the result, or adds them).
      def laps
        @laps ||= GogglesDb::DataImportLap.where(phase_file_path: source_path).pluck(:parent_import_key, :length_in_meters, *TIME_COLUMNS)
                                          .filter_map { |key, length, *times| { parent_key: key, length: length.to_i } if timed?(times) }
      end

      # The staged relay laps that carry a time, match no existing relay lap (Phase 5 'relay_lap_id') and are shorter
      # than their leg: the commit writes only such sub-laps (Import::Committers::RelayLap skips a lap as long as its
      # relay swimmer, whose time is already the leg's).
      def relay_laps_added
        @relay_laps_added ||= begin
          leg_lengths = GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).pluck(:import_key, :length_in_meters).to_h
          GogglesDb::DataImportRelayLap.where(phase_file_path: source_path, relay_lap_id: nil)
                                       .pluck(:meeting_relay_swimmer_key, :length_in_meters, *TIME_COLUMNS)
                                       .count { |leg_key, length, *times| timed?(times) && length.to_i < leg_lengths[leg_key].to_i }
        end
      end

      def relay_legs_added
        @relay_legs_added ||= GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path, meeting_relay_swimmer_id: nil)
                                                                      .pluck(:swimmer_key, :meeting_relay_result_key)
                                                                      .map { |swimmer_key, relay_key| { swimmer_key:, relay_key: } }
      end

      # Hundredths of minutes, seconds, hundredths (nil when all zero).
      def self.hundredths(minutes, seconds, hundredths)
        total = (((minutes.to_i * 60) + seconds.to_i) * 100) + hundredths.to_i
        total.positive? ? total : nil
      end

      # { session_order:, event:, category:, gender: } of a program key "<session order>-<event code>-<category>-<gender>"
      # (Import::Phase5Populator#build_program_key; a relay category may hold a dash: "1-S4X50SL-160-199-M"). The relay
      # event code loses its 'S' / 'M' prefix, as in PdfResults::DbComparison ('S4X50SL' => '4X50SL').
      def self.parse_program_key(key)
        parts = key.to_s.split('-')
        return { session_order: nil, event: nil, category: nil, gender: nil } if parts.size < 4

        { session_order: parts.first.to_i, event: parts[1].to_s.upcase.sub(/\A[SM](?=\d+X)/, ''),
          category: parts[2..-2].join('-').upcase, gender: parts.last.to_s.upcase }
      end

      private

      def rows(model, extra)
        id_column = extra.first
        columns = RESULT_COLUMNS + extra
        model.where(phase_file_path: source_path).order(:id).pluck(*columns).map do |values|
          row = columns.zip(values).to_h
          entry(row).merge(bound_id: row[id_column], swimmer_id: row[:swimmer_id], swimmer_key: row[:swimmer_key]).compact
        end
      end

      def entry(row)
        points = row[:standard_points].to_f
        {
          import_key: row[:import_key], program_key: row[:meeting_program_key], program_id: row[:meeting_program_id],
          team_id: row[:team_id], team_key: row[:team_key], rank: row[:rank].to_i,
          time: self.class.hundredths(row[:minutes], row[:seconds], row[:hundredths]), dsq: row[:disqualified] == true,
          notes: row[:notes].to_s.squish.presence, out_of_race: row[:out_of_race] == true, points: (points if points.positive?)
        }.merge(self.class.parse_program_key(row[:meeting_program_key]))
      end

      # True when any of +times+ (delta or from the start) is positive.
      def timed?(times) = times.any? { |value| value.to_i.positive? }
    end
  end
end

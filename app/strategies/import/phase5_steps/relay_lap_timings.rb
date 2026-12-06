# frozen_string_literal: true

module Import
  module Phase5Steps
    #
    # = RelayLapTimings
    #
    # The leg values of a relay result row of an LT4 source, for Import::Phase5Steps::RelayStager: the cumulative
    # distance of a leg ('distance' "100m" => 100) and its [delta, from start] timings. One row per leg: the crawler
    # and the PDF extraction never write sub-leg splits for relays (PdfResults::Lt4Writer::Laps drops them).
    #
    # @author Steve A.
    #
    class RelayLapTimings
      # Timing values of a relay leg whose split is unknown (staged as NULL, not as 0'00.00).
      UNKNOWN_TIMING = { minutes: nil, seconds: nil, hundredths: nil }.freeze

      # True for a relay leg whose split the source marks as unknown ('delta' => '': the PDF extraction, when the
      # PDF prints no time for that leg). A leg without the 'delta' key keeps the 'timing' fallback.
      def self.unknown_split?(lap)
        lap['delta'].is_a?(String) && lap['delta'].strip.empty?
      end

      # The cumulative distance of the leg in meters ("150m" => 150), 0 when missing.
      def self.length_of(lap)
        (lap['distance'] || lap['length_in_meters'] || lap['lengthInMeters']).to_s.gsub(/\D/, '').to_i
      end

      # == Params:
      # - parse_timing: callable turning a timing text into { minutes:, seconds:, hundredths: }
      #   (Import::Phase5Populator#parse_timing_string)
      def initialize(parse_timing:)
        @parse_timing = parse_timing
      end

      # [delta, from_start] of a relay leg. Known splits: delta from 'delta' (else 'timing'), from start = previous +
      # delta. An unknown split: delta nil, from start = the leg's 'timing' (the cumulative time) or nil; after an
      # unknown cumulative the next from start is its own 'timing' or nil as well.
      def relay_lap_timings(lap, previous_from_start)
        cumulative = @parse_timing.call(lap['timing']) if lap['timing'].present?
        return [UNKNOWN_TIMING, cumulative || UNKNOWN_TIMING] if self.class.unknown_split?(lap)

        delta = @parse_timing.call(lap['delta'] || lap['timing'])
        return [delta, cumulative || UNKNOWN_TIMING] if previous_from_start[:minutes].nil?

        [delta, timing_sum(previous_from_start, delta)]
      end

      private

      # Cumulative timing: +first+ + +second+ (Timing handles the overflow).
      def timing_sum(first, second)
        sum = Timing.new(first.slice(:minutes, :seconds, :hundredths)) + Timing.new(second.slice(:minutes, :seconds, :hundredths))
        { minutes: sum.minutes, seconds: sum.seconds, hundredths: sum.hundredths }
      end
    end
  end
end

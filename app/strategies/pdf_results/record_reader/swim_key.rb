# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::SwimKey
    #
    # Whether two results are the same swim printed in two listings (used by EventBook): the same key (.key_of), the
    # swimmer's or relay's name possibly cut short in one of them (Tokens.same_or_cut_name?: FICR heat sheets cut names
    # at about 20 characters), and the same lap timings where both print one.
    #
    module SwimKey
      module_function

      # True when +other+ has the key +key+ (see .key_of) of +result+ and the same lap timings where both print one: by
      # length for the laps whose length is known, in order for the others (a disqualified swimmer of a 100 m prints two
      # splits and no final time, so neither length is known; FIN Ostia 2026 prints its 100 m Misti pages twice).
      def same_swim?(other, result, key)
        return false unless same_key?(key_of(other), key)

        known, unknown = Array(result.laps).partition(&:length)
        other_known, other_unknown = Array(other.laps).partition(&:length)
        same_known_laps?(known, other_known) && same_unknown_laps?(unknown.map(&:timing), other_unknown.map(&:timing))
      end

      def same_known_laps?(laps, other_laps)
        timings = laps.to_h { |lap| [lap.length, lap.timing] }
        other_laps.all? { |lap| !timings.key?(lap.length) || timings[lap.length] == lap.timing }
      end

      def same_unknown_laps?(timings, other_timings) = timings.empty? || other_timings.empty? || timings == other_timings

      # True when the keys (see .key_of) are equal, the swimmer's or relay's name possibly cut short in one of them
      # (Tokens.same_or_cut_name?) when they end with a time (a status alone does not tell two swims apart).
      def same_key?(key, other)
        return false unless key && other && key.size == other.size
        return key == other unless timed?(key)

        key.drop(1) == other.drop(1) && Tokens.same_or_cut_name?(key.first, other.first)
      end

      # True when +key+ (see .key_of) ends with a time, not a status.
      def timed?(key) = Tokens.timing?(key.last.to_s)

      # [relay name (or team), outcome] for a relay, [name, year, outcome] for a swimmer; nil when not comparable.
      def key_of(result)
        outcome = result.timing || result.status
        return unless outcome

        relay = result.relay_name || (result.team if result.swimmers.present?)
        return [relay, outcome] if relay

        [result.name, result.year, outcome] if result.name
      end
    end
  end
end

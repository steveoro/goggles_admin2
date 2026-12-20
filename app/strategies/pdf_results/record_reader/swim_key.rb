# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::SwimKey
    #
    # Whether two results are the same swim printed in two listings (used by EventBook): the same key (.key_of), the
    # swimmer's or relay's name possibly cut short in one of them (Tokens.same_or_cut_name?: FICR heat sheets cut names
    # at about 20 characters), the same lane where both print one, and the same lap timings where both print one.
    #
    # The lane is what tells apart two swims of one key: two no-show relays of one club ([club, "NC"]), or a no-show
    # relay printed with the splits of its club's other relay (Christmas Swim 2026: "NP NETIUM SSD 4 ... 3:18.60" next
    # to "1 NETIUM SSD 5 ... 3:18.60"). The heat does not: a FICR PDF may number the heats of its heat sheets and of its
    # riepilogo differently ("Serie 08" / "Ser. 7"), its lanes agree. Two relays of one club without a time may share a
    # lane in two heats: their categories tell them apart (Lazio 2026 prints two "NC" relays of a club in lane 6, its
    # riepilogo without heats). Not when they have a time, which is what tells a relay (Piemonte 2026 prints its relays
    # again under an "ASSOLUTA" heading the reader does not know, with the category before it), nor a swimmer's
    # category (some PDFs list a swim under two: Piemonte 2025 "55M" / "70M").
    #
    module SwimKey
      module_function

      # True when +other+ has the key +key+ (see .key_of) of +result+ and the same lap timings where both print one: by
      # length for the laps whose length is known, in order for the others (a disqualified swimmer of a 100 m prints two
      # splits and no final time, so neither length is known; FIN Ostia 2026 prints its 100 m Misti pages twice).
      # +exact+: the names must be equal, case aside (two results of one listing), not one the other cut short.
      def same_swim?(other, result, key, exact: false)
        return false if apart?(other, result, key)
        return false unless listed_alike?(other, result, key, exact:)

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
      # (Tokens.same_or_cut_name?; with +exact+, equal case aside) when they end with a time or +same_lane+ (a status
      # alone does not tell two swims apart).
      def same_key?(key, other, same_lane: false, exact: false)
        return false unless key && other && key.size == other.size
        return key == other unless timed?(key) || same_lane
        return false unless key.drop(1) == other.drop(1)

        exact ? key.first.to_s.squish.casecmp?(other.first.to_s.squish) : Tokens.same_or_cut_name?(key.first, other.first)
      end

      # True when +other+ has the key +key+ of +result+ (see .same_key?), or is its copy with the same status (see
      # .same_status_copy?).
      def listed_alike?(other, result, key, exact: false)
        same_key?(key_of(other), key, same_lane: same_lane?(other, result), exact:) || same_status_copy?(other, result, exact:)
      end

      # True when both print the same status in the same lane with the same name (see .same_key?), one of them with a time
      # and the other without: FICR prints a disqualified swim's time in its heat sheets, not in its riepilogo.
      def same_status_copy?(one, other, exact: false)
        return false unless one.status && one.status == other.status && same_lane?(one, other)

        !relay_categories_differ?(one, other) && same_key?(key_of(one, one.status), key_of(other, other.status), same_lane: true, exact:)
      end

      # True when +key+ (see .key_of) ends with a time, not a status.
      def timed?(key) = Tokens.timing?(key.last.to_s)

      # True when both results print a lane, the same one.
      def same_lane?(one, other) = !lane_of(one).nil? && lane_of(one) == lane_of(other)

      # True when both results print a lane and the lanes differ.
      def lanes_differ?(one, other) = !lane_of(one).nil? && !lane_of(other).nil? && lane_of(one) != lane_of(other)

      # True when what both results print tells two swims: the lanes, the category of a relay without a time (+key+, see
      # .key_of, ends with a status; see the module notes).
      def apart?(one, other, key) = lanes_differ?(one, other) || (!timed?(key) && relay_categories_differ?(one, other))

      # True when both results are relays printing a category, not the same one.
      def relay_categories_differ?(one, other)
        return false unless relay?(one) && relay?(other)

        mine = category_floor(one)
        theirs = category_floor(other)
        !mine.nil? && !theirs.nil? && mine != theirs
      end

      def relay?(result) = result.relay_name.present? || result.swimmers.present?

      # The first number of a relay category ("Master Femmine 120 - 159", "120-159" and "M120" give 120), nil without one.
      def category_floor(result) = result.category.to_s[/\d+/]&.to_i

      # The lane of +result+ as a number ("05" and "5" agree), nil when it prints none.
      def lane_of(result) = result.lane.to_s.strip.then { |lane| lane.to_i if lane.match?(/\A\d+\z/) }

      # [relay name (or team), outcome] for a relay, [name, year, outcome] for a swimmer; nil when not comparable.
      def key_of(result, outcome = result.timing || result.status)
        return unless outcome

        relay = result.relay_name || (result.team if result.swimmers.present?)
        return [relay, outcome] if relay

        [result.name, result.year, outcome] if result.name
      end
    end
  end
end

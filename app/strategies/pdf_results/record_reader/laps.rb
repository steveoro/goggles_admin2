# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::Laps
    #
    # Collects the lap timings of one record row by row and hands them to the LapSolver (used by RecordBuilder).
    #
    # Row 0 is the anchor line (cumulative); each later lap row alternates delta, cumulative (FIN 1500 m: four lines per
    # record). A token in a lap band takes the length the bands give it at the row's level, row / 2
    # (Geometry::ColumnBands#lap_length: the label stacked at that level, or the band's own on the bands of a lap row,
    # which RecordBuilder reads the lines of that level under: #next_level); one with no band is unassigned. A relay leg
    # (swimmer row n) passes its timings as unassigned with the length n x leg; with +rows+ (GoAndSwim, whose relay swimmer
    # lines carry the record's own lap rows: the deltas on the first swimmer's line, a 4x200's second cumulative row on
    # the line below, its deltas on the second swimmer's) a swimmer line is the next lap row instead.
    #
    # Packed lap tokens (#packed: DBMEETING's '-50m00.35.21(35,21)', one word per lap) give the length, the cumulative
    # time and its delta at once: the solver then checks each delta against its own lap only (LapSolver::Paired).
    #
    # A timing printed in brackets ("(33.43)": the FICR deltas) is read without them. The word of a cumulative row
    # printed under the lap label of the event's full distance is kept (#full_distance_word): it is the final time when
    # the timing column prints none (a FICR disqualified row). A relay leg time equal to the delta already printed for
    # that leg (FICR prints the deltas on the row below the relay row, then again on each swimmer row) is not read twice.
    #
    class Laps
      attr_reader :full_distance_word

      # A time between two printed laps this many times their median means a lap missing from the print (#respace!).
      UNEVEN = 1.75

      # +even+: the printed laps divide the distance evenly, whatever their labels (Profile#lap_spacing, GoAndSwim);
      # +rows+: the relay swimmer lines print lap rows, not legs (Profile#relay_swimmer_marker, GoAndSwim).
      def initialize(event:, page:, even: false, rows: false)
        @event = event
        @page = page
        @even = even
        @rows = rows
        @row = 0
        @cumulative = []
        @deltas = []
        @unassigned = []
        @paired = false
        @full_distance_word = nil
      end

      # The MatchData of packed lap tokens (named groups +len+, +timing+, optional +delta+).
      def packed(matches)
        @paired = true
        matches.each do |match|
          length = match[:len].to_i
          @cumulative << LapSolver::Candidate.new(text: match[:timing], length:)
          delta = match[:delta] if match.names.include?('delta')
          @deltas << LapSolver::Candidate.new(text: delta, length:) if delta
        end
      end

      def cumulative_row(cells)
        cells.laps.each do |lap|
          length = length_at(cells.bands, lap.band)
          lap.band && length ? @cumulative << candidate(lap, length) : @unassigned << candidate(lap, nil)
          @full_distance_word ||= lap.word if lap.band && length && length == event_length
        end
      end

      # The lap level of the next lap row (the anchor line and the delta row under it are level 0).
      def next_level = (@row + 1) / 2

      # Moves to the next lap row; true when it is a delta row (its tokens are then deltas).
      def next_row(cells)
        @row += 1
        return cumulative_row(cells) && false if @row.even?

        cells.laps.each { |lap| @deltas << candidate(lap, length_at(cells.bands, lap.band)) }
        true
      end

      # The timing-band value of a delta row: the delta of the final lap. Returns the extra words.
      def final_delta(words)
        @deltas << LapSolver::Candidate.new(text: words.first.text, length: event_length) if words.any?
        words.drop(1)
      end

      # The timings of relay swimmer row +index+ (1-based): two timings, the second not smaller, are the leg time and
      # the relay time at the end of the leg ("50 m" and "Totale"); anything else is left to the solver. With +rows+ the
      # laps of the line are the next lap row (a delta row's word in the timing column: the final lap's delta).
      # => the words of the timing column left unread.
      def leg(cells, index)
        return lap_row(cells) if @rows

        length = leg_length && (leg_length * index)
        if leg_pair?(cells.laps)
          @deltas << candidate(cells.laps.first, length)
          @cumulative << candidate(cells.laps.last, length)
        else
          leg_times(cells.laps, length)
        end
        cells.timing
      end

      # LapSolver::Outcome for the final time +final+ (text or nil), its flags on the record's page; +legs+: the leg times
      # printed with the relay members (InlineMembers#legs), read only when the record printed no other lap (#add_legs).
      def solve(final, legs: [])
        add_legs(legs)
        spacing = respace! if @even
        solver = @paired ? LapSolver::Paired : LapSolver
        outcome = solver.call(cumulative: @cumulative, deltas: @deltas, unassigned: @unassigned, final:, event_length:)
        outcome = outcome.with(flags: outcome.flags + [spacing]) if spacing.is_a?(Records::Flag)
        outcome.flags.each { |flag| flag.page = @page }
        outcome
      end

      private

      # The deltas of the legs ending at n x leg (+texts+: nil for a member printing none), when no other lap was read.
      def add_legs(texts)
        return if @paired || [@cumulative, @deltas, @unassigned].any?(&:any?)

        texts.each_with_index { |text, index| @deltas << LapSolver::Candidate.new(text:, length: leg_length && (leg_length * (index + 1))) if text }
      end

      def lap_row(cells)
        return cells.timing if cells.laps.empty?

        next_row(cells) ? final_delta(cells.timing) : cells.timing
      end

      # Even spacing: n cumulative times are the laps at length x 1/(n+1) .. n/(n+1); the deltas take the same steps
      # (the last one, when printed, is the final lap's). Only for laps evenly spaced: the count dividing the length,
      # the step a multiple of 25 m (Ravenna prints 4 laps of a 400 m at 100, 200, 250 and 300 m: not 80, 160...), and
      # for an individual swim no time between two laps UNEVEN times their median (a lap missing from the print doubles
      # one; a relay's legs differ by nature, its missing laps break the count); else the lengths stay as the labels
      # gave them and => a :lap_spacing Flag (warning). More deltas than laps: left to the solver, as before.
      def respace!
        length = event_length
        count = @cumulative.any? ? @cumulative.size + 1 : @deltas.size
        return unless length && count > 1 && @deltas.size <= count
        return spacing_flag(count, length) unless evenly_spaced?(length, count)

        step = length / count
        @cumulative.map!.with_index(1) { |lap, index| lap.with(length: step * index) }
        @deltas.map!.with_index(1) { |lap, index| lap.with(length: step * index) }
      end

      def evenly_spaced?(length, count)
        (length % count).zero? && ((length / count) % 25).zero? && even_times?
      end

      def spacing_flag(count, length)
        Records::Flag.new(code: :lap_spacing, message: "#{count} lap times not evenly spaced over #{length} m: distances from the labels",
                          severity: :warn)
      end

      # True for a relay, or when no time between two printed laps is UNEVEN times their (lower) median.
      def even_times?
        return true if @event&.relay

        times = lap_times.select(&:positive?).sort
        times.empty? || times.last <= times[(times.size - 1) / 2] * UNEVEN
      end

      # The times between two printed laps: from the cumulative times (the first one from the start), else the deltas.
      def lap_times
        return @deltas.filter_map { |lap| Tokens.timing_hundredths(lap.text) } if @cumulative.empty?

        times = @cumulative.map { |lap| Tokens.timing_hundredths(lap.text) }
        times.include?(nil) ? [] : [times.first] + times.each_cons(2).map { |first, second| second - first }
      end

      def leg_pair?(laps)
        first, last = laps.map { |lap| Tokens.timing_hundredths(lap.word.text) }
        laps.size == 2 && first && last && last >= first
      end

      def leg_times(laps, length)
        laps.each { |lap| @unassigned << candidate(lap, length) unless printed_delta?(lap, length) }
      end

      def candidate(lap, length) = LapSolver::Candidate.new(text: Tokens.bracketed_timing(lap.word.text) || lap.word.text, length:)

      # True when the delta row of the record already gave the same time for +length+.
      def printed_delta?(lap, length)
        text = Tokens.bracketed_timing(lap.word.text) || lap.word.text
        length && @deltas.any? { |delta| delta.length == length && Tokens.timing_hundredths(delta.text) == Tokens.timing_hundredths(text) }
      end

      def length_at(bands, band) = band && bands.lap_length(band, @row / 2)

      # Metres of the event ("4x50" => 200), or nil.
      def event_length
        legs, length = event_parts
        length && ((legs || 1) * length)
      end

      def leg_length = event_parts.last

      def event_parts
        text = @event&.length.to_s
        return [nil, nil] if text.empty?

        legs, length = text.downcase.split('x')
        length ? [legs.to_i, length.to_i] : [nil, legs.to_i]
      end
    end
  end
end

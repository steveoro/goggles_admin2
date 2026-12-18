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
    # (swimmer row n) passes its timings as unassigned with the length n x leg.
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

      def initialize(event:, page:)
        @event = event
        @page = page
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
      # the relay time at the end of the leg ("50 m" and "Totale"); anything else is left to the solver.
      def leg(cells, index)
        length = leg_length && (leg_length * index)
        return leg_times(cells.laps, length) unless leg_pair?(cells.laps)

        @deltas << candidate(cells.laps.first, length)
        @cumulative << candidate(cells.laps.last, length)
      end

      # LapSolver::Outcome for the final time +final+ (text or nil), its flags on the record's page.
      def solve(final)
        solver = @paired ? LapSolver::Paired : LapSolver
        outcome = solver.call(cumulative: @cumulative, deltas: @deltas, unassigned: @unassigned, final:, event_length:)
        outcome.flags.each { |flag| flag.page = @page }
        outcome
      end

      private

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

# frozen_string_literal: true

module PdfResults
  class LapSolver
    #
    # = PdfResults::LapSolver::Lengths
    #
    # The lap lengths of the cumulative tokens of one result (used by LapSolver):
    #
    # - lengths missing from every token are spread evenly over the event (n laps => event length / (n + 1), a
    #   multiple of 25 m); a partial set is completed with the common step of the known lengths;
    # - #slots: the tokens sorted by length, with an empty Token for each multiple of the step (below the event
    #   length) that has no cumulative printed (a hole in the sequence).
    #
    # Problems go to +flag+ (a callable taking a code and a message).
    #
    class Lengths
      def initialize(event_length:, flag:)
        @event_length = event_length
        @flag = flag
      end

      # Sets the missing lengths of +cumulative+ (Tokens).
      def assign(cumulative)
        return if cumulative.all?(&:meters)

        known = cumulative.filter_map(&:meters)
        known.empty? ? spread(cumulative) : fill(cumulative.sort_by(&:value), step(known))
      end

      # The greatest common step of +lengths+ and the event length, or nil.
      def step(lengths) = (lengths + [@event_length].compact).reduce(:gcd)

      # The tokens sorted by length with an empty Token (no value) for each lap length not printed.
      def slots(sorted, step)
        return sorted unless step&.positive? && sorted.any?

        printed = sorted.map(&:meters)
        missing = (step..last_lap(sorted, step)).step(step).to_a - printed
        @flag.call(:lap_missing, "no lap time printed for #{missing.join(', ')} m") if missing.any?
        (printed + missing).sort.map { |meters| token_at(sorted, meters) }
      end

      private

      def token_at(sorted, meters) = sorted.find { |token| token.meters == meters } || Token.new(meters:)

      def last_lap(sorted, step) = @event_length && (@event_length % step).zero? ? @event_length - step : sorted.last.meters

      def spread(cumulative)
        count = cumulative.size + 1
        step = @event_length / count if @event_length && (@event_length % count).zero?
        return @flag.call(:lap_lengths, "lap lengths unknown for #{cumulative.size} laps of #{@event_length || '?'} m") unless step && (step % 25).zero?

        cumulative.sort_by(&:value).each_with_index { |token, index| token.meters = step * (index + 1) }
      end

      def fill(sorted, step)
        sorted.each_with_index do |token, index|
          token.meters ||= fitting(sorted, index, step)
        end
        unplaced = sorted.reject(&:meters)
        @flag.call(:lap_lengths, "lap lengths not found for #{unplaced.map(&:text).join(' ')}") if unplaced.any?
      end

      # The length of the token at +index+ (one step after the one before it), when it stays below the next known one.
      def fitting(sorted, index, step)
        previous = index.zero? ? 0 : sorted[index - 1].meters
        return unless previous

        following = sorted[(index + 1)..].find(&:meters)&.meters
        meters = previous + step
        meters if following.nil? || meters < following
      end
    end
  end
end

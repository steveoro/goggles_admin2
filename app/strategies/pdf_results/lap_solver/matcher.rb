# frozen_string_literal: true

module PdfResults
  class LapSolver
    #
    # = PdfResults::LapSolver::Matcher
    #
    # Gives the printed deltas of one result to its lap Drafts (used by LapSolver):
    #
    # 1. by value: a delta equal to the delta a lap expects solves it (the lap of the delta's own length first; with
    #    +paired+, only that lap: the delta was printed with it);
    # 2. by length: a delta whose length names a lap goes to it, unchecked (flagged :lap_mismatch when the lap expected
    #    another value);
    # 3. by position: the deltas left go to the laps left in order when the counts agree, else they are flagged
    #    (:lap_unplaced).
    #
    # The first lap without a printed delta takes its cumulative as delta. Problems go to +flag+ (code, message).
    #
    class Matcher
      def initialize(flag:, paired: false)
        @flag = flag
        @paired = paired
      end

      # Fills the +delta+ and +solved+ of the +drafts+ from +deltas+ (Tokens).
      def call(drafts, deltas)
        unplaced = deltas.reject { |token| place_by_value?(drafts, token) || place_by_length?(drafts, token) }
        place_by_position(drafts, unplaced) if unplaced.any?
        first_lap_delta(drafts.first)
      end

      private

      def place_by_value?(drafts, token)
        open = drafts.select { |draft| draft.delta.nil? && draft.expected == token.value }
        draft = open.find { |candidate| candidate.meters == token.meters }
        draft ||= open.first unless @paired && token.meters
        return false unless draft

        draft.delta = token
        draft.solved = true
      end

      def place_by_length?(drafts, token)
        draft = token.meters && drafts.find { |candidate| candidate.delta.nil? && candidate.meters == token.meters }
        return false unless draft

        give(draft, token)
        true
      end

      def place_by_position(drafts, unplaced)
        open = drafts.select { |draft| draft.delta.nil? && draft.expected }
        return @flag.call(:lap_unplaced, "delta(s) with no lap: #{unplaced.map(&:text).join(' ')}") unless unplaced.size == open.size

        unplaced.zip(open).each { |token, draft| give(draft, token) }
      end

      # Gives +token+ to +draft+ as an unchecked delta; flags it when the draft expected another value.
      def give(draft, token)
        draft.delta = token
        draft.solved = false
        return unless draft.expected

        what = draft.kind == :final ? 'the final lap' : "#{draft.meters || '?'} m"
        @flag.call(:lap_mismatch, "delta #{token.text} does not add up for #{what} (expected #{format_value(draft.expected)})")
      end

      # The first lap prints no delta: it is its cumulative.
      def first_lap_delta(draft)
        return unless draft&.cumulative && draft.delta.nil? && draft.expected == draft.cumulative.value

        draft.delta = draft.cumulative
        draft.solved = true
      end

      def format_value(hundredths)
        minutes, rest = hundredths.divmod(6000)
        format("%<m>d'%<s>05.2f", m: minutes, s: rest / 100.0)
      end
    end
  end
end

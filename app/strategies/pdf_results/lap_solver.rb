# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::LapSolver
  #
  # Turns the lap timings printed for one result into Records::Laps, by position AND by arithmetic.
  #
  # Input (all texts as printed, in reading order):
  # - <tt>cumulative</tt>: Candidates read where a cumulative time belongs (a lap band of a cumulative row), with the
  #   lap length when the band tells it;
  # - <tt>deltas</tt>: Candidates of a delta row (the length when known; the one under the final time has the event
  #   length);
  # - <tt>unassigned</tt>: timing tokens whose role is unknown (no lap band, unlabelled columns), optionally with a
  #   length hint;
  # - <tt>final</tt>: the final time of the result, <tt>event_length</tt>: metres (Integer).
  #
  # Rules:
  # - an unassigned token equal to an expected delta (the first cumulative, the difference of two consecutive
  #   cumulatives, or the final minus the last cumulative) is a delta; else it is a cumulative when it is larger than
  #   every cumulative so far and not over the final time; else a delta;
  # - a cumulative equal to the final time is the final itself and gives no lap;
  # - lengths (Lengths): missing ones are spread evenly over the event or completed with the common step; with no
  #   length at all (no event length either) the laps keep a nil length and the deltas are checked by position;
  # - each lap expects delta = cumulative - previous cumulative (the first lap: its cumulative); the printed deltas are
  #   given to the laps by value, then by length, then by position (Matcher);
  # - a lap length with no cumulative printed (a hole in the sequence) is flagged; its printed delta, if any, gives a
  #   lap with no timing (values are never computed: they stay as printed);
  # - +solved+ is true when the lap's cumulative and delta agree; inconsistencies (a delta that does not add up, a
  #   token that is not a timing, a sequence going backwards, lengths that cannot be placed, a missing lap, a delta
  #   with no lap) are reported as flags (severity :warn, no page: the caller sets it), never guessed away.
  # - The final distance is not a lap (the crawler LT4 convention).
  # - A delta may be printed in seconds only, past 59 ("74,40": Tokens.seconds_hundredths).
  # - Deltas printed each with its own lap (DBMEETING packed tokens): LapSolver::Paired.
  #
  #   LapSolver.call(cumulative: [Candidate.new(text: "1'08.08", length: 100), ...],
  #                  deltas: [Candidate.new(text: "1'12.30", length: 200), ...], final: "4'43.38", event_length: 400)
  #   # => Outcome(laps: [Lap(length: 100, timing: "1'08.08", delta: "1'08.08", solved: true), ...], flags: [])
  #
  class LapSolver
    # A printed timing and the lap length it belongs to (nil when unknown).
    Candidate = Data.define(:text, :length) do
      def initialize(text:, length: nil) = super
    end

    Outcome = Data.define(:laps, :flags)

    # A parsed token (+value+: hundredths; none for a hole in the sequence) and a lap being solved (+kind+: :lap, :gap
    # or :final; +delta+: the matched token).
    Token = Struct.new(:text, :meters, :value, keyword_init: true)
    Draft = Struct.new(:kind, :cumulative, :meters, :expected, :delta, :solved, keyword_init: true)

    def self.call(...) = new(...).call

    def initialize(cumulative: [], deltas: [], unassigned: [], final: nil, event_length: nil)
      @inputs = [cumulative, deltas, unassigned]
      @final = Tokens.timing_hundredths(final)
      @event_length = event_length&.to_i
      @flags = []
      @lengths = Lengths.new(event_length: @event_length, flag: method(:flag))
    end

    def call
      cumulative, deltas, unknown = @inputs.each_with_index.map { |candidates, index| parse(candidates, seconds: index == 1) }
      classify(unknown, cumulative, deltas)
      cumulative = without_final(cumulative)
      return Outcome.new(laps: delta_only_laps(deltas), flags: @flags) if cumulative.empty?

      @lengths.assign(cumulative)
      check_order(cumulative)
      drafts = drafts_for(cumulative)
      matcher.call(drafts, deltas)
      Outcome.new(laps: drafts.filter_map { |draft| lap(draft) }, flags: @flags)
    end

    private

    # The Matcher giving the printed deltas to the laps.
    def matcher = Matcher.new(flag: method(:flag))

    # +seconds+: also read a time printed in seconds only (deltas).
    def parse(candidates, seconds: false)
      candidates.filter_map do |candidate|
        value = Tokens.timing_hundredths(candidate.text) || (Tokens.seconds_hundredths(candidate.text) if seconds)
        flag(:lap_token, "not a timing: #{candidate.text}") unless value
        value && Token.new(text: candidate.text.to_s.strip, meters: candidate.length&.to_i, value:)
      end
    end

    # Unknown tokens become deltas or cumulatives (see the class notes), in reading order.
    def classify(unknown, cumulative, deltas)
      unknown.each { |token| (next_cumulative?(token, cumulative) ? cumulative : deltas) << token }
    end

    def next_cumulative?(token, cumulative)
      return false if expected_deltas(cumulative).include?(token.value)

      cumulative.all? { |other| token.value > other.value } && (@final.nil? || token.value <= @final)
    end

    def expected_deltas(cumulative)
      values = cumulative.map(&:value).sort
      return [] if values.empty?

      values.each_cons(2).map { |previous, current| current - previous } + [values.first, @final && (@final - values.last)].compact
    end

    def without_final(cumulative)
      cumulative.reject { |token| token.value == @final && [nil, @event_length].include?(token.meters) }
    end

    # Flags a sequence going backwards (by length, then reading order) or past the final time.
    def check_order(cumulative)
      values = ordered_values(cumulative)
      backwards = values.each_cons(2).any? { |previous, current| current <= previous }
      backwards ||= !@final.nil? && values.last > @final
      flag(:lap_order, "laps out of order: #{cumulative.map(&:text).join(' ')}") if backwards
    end

    def ordered_values(cumulative)
      cumulative.each_with_index.sort_by { |token, index| [token.meters || Float::INFINITY, index] }.map { |token, _index| token.value }
    end

    # One Draft per cumulative (sorted by length; a :gap draft for each lap length with no cumulative printed), plus a
    # :final one taking the delta of the last lap.
    def drafts_for(cumulative)
      placed, unplaced = cumulative.partition(&:meters)
      step = @lengths.step(placed.map(&:meters))
      slots = @lengths.slots(placed.sort_by(&:meters), step) + unplaced
      drafts = slots.each_with_index.map { |token, index| draft_for(token, index.zero? ? nil : slots[index - 1], step) }
      drafts << Draft.new(kind: :final, meters: @event_length, expected: final_expected(slots.last, step), solved: false)
    end

    def draft_for(token, previous, step)
      return Draft.new(kind: :gap, meters: token.meters, solved: false) unless token.value

      Draft.new(kind: :lap, cumulative: token, meters: token.meters, expected: expected(token, previous, step), solved: false)
    end

    # The delta a lap should have; with no length known at all, by position (consecutive cumulatives).
    def expected(token, previous, step)
      return (token.value if token.meters.nil? || token.meters == step) if previous.nil?
      return unless previous.value
      return token.value - previous.value if token.meters.nil? && previous.meters.nil?

      token.value - previous.value if consecutive?(previous, token, step)
    end

    def consecutive?(previous, token, step) = previous.meters && token.meters && token.meters - previous.meters == step

    def final_expected(last, step)
      return unless @final && last&.value
      return @final - last.value if last.meters.nil?

      @final - last.value if @event_length && @event_length - last.meters == step
    end

    # Laps from deltas alone (nothing cumulative printed): lengths from the tokens or spread over the event; the timing
    # stays nil (not printed); solved when the deltas add up to the final time. Deltas with no length that do not add up
    # to a final time give no lap (nothing places nor checks them: a stray time, De Akker 2026's "53"36" under a 50 m
    # swim): a :lap_unplaced flag.
    def delta_only_laps(deltas)
      complete = complete?(deltas)
      return unplaced(deltas) if stray?(deltas, complete)

      laps = (complete ? deltas[0...-1] : deltas).reject { |token| @event_length && token.meters == @event_length }
      step = even_step(laps.size + 1)
      laps.each_with_index.map do |token, index|
        Records::Lap.new(length: token.meters || (step && (step * (index + 1))), timing: nil, delta: token.text, solved: complete)
      end
    end

    def complete?(deltas) = deltas.any? && !@final.nil? && deltas.sum(&:value) == @final

    # True when +deltas+ (none cumulative printed) do not add up to a known final time and none was printed under a lap
    # label (no length): nothing places them nor checks them (see #delta_only_laps). Deltas under the lap labels stay
    # laps, unsolved (FICR's 800 m, whose cumulative row prints above the name).
    def stray?(deltas, complete) = deltas.any? && !@final.nil? && !complete && deltas.none?(&:meters)

    # No lap from +deltas+: a :lap_unplaced flag.
    def unplaced(deltas)
      flag(:lap_unplaced, "delta(s) with no lap: #{deltas.map(&:text).join(' ')}")
      []
    end

    def even_step(count) = @event_length && (@event_length % count).zero? ? @event_length / count : nil

    # The Records::Lap of a :lap draft, or of a :gap draft with a printed delta (timing nil: not printed); nil else.
    def lap(draft)
      return if draft.kind == :final || (draft.kind == :gap && draft.delta.nil?)

      Records::Lap.new(length: draft.meters, timing: draft.cumulative&.text, delta: draft.delta&.text, solved: draft.solved)
    end

    def flag(code, message)
      @flags << Records::Flag.new(code:, message:, page: nil, severity: :warn)
      nil
    end
  end
end

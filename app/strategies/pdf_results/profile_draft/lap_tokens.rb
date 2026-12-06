# frozen_string_literal: true

module PdfResults
  class ProfileDraft
    #
    # = PdfResults::ProfileDraft::LapTokens
    #
    # Packed lap tokens: one word per lap holding its length, its cumulative time and maybe its delta in brackets
    # (DBMEETING: '-50m00.35.21(35,21)'). #source writes the +record.continuation.laps.token+ regexp from the words seen
    # (named groups +len+, +timing+ and, when bracketed, +delta+): kept only when it reads nearly all of them.
    #
    module LapTokens
      PACKED = /\A(?<pre>[^\d\s]{0,2})(?<len>\d{2,4})(?<unit>m|mt)(?<rest>.+)\z/i
      REST = /\A(?<timing>[\d.:'’",]+?)(?:\((?<delta>[^)]*)\))?\z/
      MIN_SAMPLES = 3
      MIN_MATCH_SHARE = 0.9

      module_function

      # True when +text+ is one word of a packed lap.
      def packed?(text)
        found = PACKED.match(text.to_s)
        !found.nil? && !Tokens.lap_label(found[:len]).nil? && REST.match?(found[:rest]) && found[:rest].match?(/\d{1,2}[.:'’]\d{2}/)
      end

      # The token regexp source for +samples+ (words), or nil.
      def source(samples)
        parts = samples.filter_map { |text| split(text) }
        return unless uniform?(parts)

        timing = Patterns.shape(parts.pluck(:timing))
        source = timing && written(parts, timing)
        source if source && samples.count { |text| Regexp.new(source).match?(text) } >= MIN_MATCH_SHARE * samples.size
      rescue RegexpError
        nil
      end

      # True when there are MIN_SAMPLES parts at least, all with the same prefix and unit.
      def uniform?(parts)
        parts.size >= MIN_SAMPLES && parts.pluck(:pre).uniq.size == 1 && parts.pluck(:unit).uniq.size == 1
      end

      def written(parts, timing)
        delta = parts.any? { |part| part[:delta] } ? '\\((?<delta>[\\d,.]*)\\)' : ''
        "^#{Patterns.escape(parts.first[:pre])}(?<len>\\d{2,4})#{Patterns.escape(parts.first[:unit])}(?<timing>#{timing})#{delta}$"
      end

      def split(text)
        found = PACKED.match(text.to_s)
        rest = found && REST.match(found[:rest])
        rest && { pre: found[:pre], unit: found[:unit], timing: rest[:timing], delta: rest[:delta] }
      end

      private_class_method :split, :uniform?, :written
    end
  end
end

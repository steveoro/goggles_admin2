# frozen_string_literal: true

module PdfResults
  class Lt4Writer
    #
    # = PdfResults::Lt4Writer::Warnings
    #
    # The readable lines of the LT4 '_meta.warnings' (for the operator: no Data-Fix page reads them yet): the flags of
    # the records (reader and PdfResults::Validation flags) and the writer's own notes, as
    # "p. <page>, <event>, <who>: <message>" (missing parts left out). Duplicates are dropped; past LIMIT lines a
    # last line counts the rest.
    #
    class Warnings
      LIMIT = 200

      def initialize
        @lines = []
      end

      # Adds a Records::Flag (+event+ and +who+ describe the record it belongs to, if any).
      def flag(flag, event: nil, who: nil)
        message = Values.text(flag.message) || flag.code.to_s
        add(message, page: flag.page, event:, who:)
      end

      def add(message, page: nil, event: nil, who: nil)
        context = [("p. #{page}" if page), event, who].compact.join(', ')
        @lines << (context.empty? ? message : "#{context}: #{message}")
      end

      def to_a
        lines = @lines.uniq
        return lines if lines.size <= LIMIT

        lines.first(LIMIT) << "(#{lines.size - LIMIT} more warnings)"
      end
    end
  end
end

# frozen_string_literal: true

module PdfResults
  class ProfileDraft
    #
    # = PdfResults::ProfileDraft::Patterns
    #
    # Regexp sources for the draft, written to read well in a YAML profile: only the regexp metacharacters are escaped
    # (never the spaces), digit runs become <tt>\d+</tt> where a line may vary by a number (page numbers, dates, times).
    #
    module Patterns
      META = /[.*?+^$|()\[\]{}\\]/
      DIGITS = /\d+/

      module_function

      # +text+ with the regexp metacharacters escaped.
      def escape(text) = text.to_s.gsub(META) { |char| "\\#{char}" }

      # +text+ escaped, each digit run replaced by \d+.
      def generalize(text)
        text.to_s.split(/(\d+)/).map { |part| part.match?(/\A\d+\z/) ? '\d+' : escape(part) }.join
      end

      # Anchored source matching the whole +text+ modulo its numbers.
      def line(text) = "^#{generalize(text)}$"

      # Anchored source matching the first +words+ words of +text+ (modulo their numbers): a credit line printed once,
      # whose end names the meeting ('Software -- "DBMEETING" -- ® by F.B. Società organizzatrice FIRENZE NUOTA').
      def prefix(text, words: 4) = "^#{generalize(text.to_s.split.first(words).join(' '))}"

      # The line text with its numbers masked: the key that groups lines printed with different numbers.
      def key(text) = text.to_s.gsub(DIGITS, '#')

      # A regexp source matching every one of +samples+ (tokens of the same kind, e.g. category codes 'M 20', 'U 25'):
      # letters become a class of the letters seen at that place, digit runs <tt>\d{min,max}</tt>, a blank an optional
      # one; nil when the samples do not share one shape.
      def shape(samples)
        parts = samples.map { |sample| sample.to_s.scan(/\d+|[[:alpha:]]+|\s+|./) }
        return if parts.empty? || parts.map(&:size).uniq.size > 1

        parts.transpose.map { |column| shape_column(column) }.then { |columns| columns.all? ? columns.join : nil }
      end

      # One position of #shape: the same kind of token everywhere, else nil.
      def shape_column(column)
        kinds = column.map { |token| token_kind(token) }.uniq
        return if kinds.size > 1

        case kinds.first
        when :digits then digit_class(column.map(&:size))
        when :blank then ' ?'
        when :letters then letter_class(column)
        else column.uniq.size == 1 ? escape(column.first) : nil
        end
      end

      def token_kind(token)
        return :digits if token.match?(/\A\d+\z/)
        return :blank if token.match?(/\A\s+\z/)

        token.match?(/\A[[:alpha:]]+\z/) ? :letters : :other
      end

      def digit_class(sizes) = sizes.min == sizes.max ? "\\d{#{sizes.min}}" : "\\d{#{sizes.min},#{sizes.max}}"

      # A single letter: the class of the letters seen ('[MU]'); a word: the words seen as alternatives.
      def letter_class(column)
        values = column.uniq.sort
        return "[#{values.join}]" if values.all? { |value| value.size == 1 }

        values.size == 1 ? escape(values.first) : "(?:#{values.map { |value| escape(value) }.join('|')})"
      end

      # True when +source+ compiles.
      def valid?(source)
        Regexp.new(source.to_s)
        true
      rescue RegexpError
        false
      end

      private_class_method :shape_column, :token_kind, :digit_class, :letter_class
    end
  end
end

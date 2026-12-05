# frozen_string_literal: true

module PdfResults
  class ProfileDraft
    #
    # = PdfResults::ProfileDraft::HeaderFragments
    #
    # Header fragments (used by HeaderScan): a short line of label pieces right under a header line (FICR: '.' under
    # 'Pos', 'Cat' under 'Pt', 'S.C.' under the second 'Pt'). Each piece joins the abbreviated label above it ('Pos.',
    # 'Pt Cat': one word of MAX_ABBREVIATION characters at most) and the line joins the block (with no match of its
    # own). A line with a piece under no abbreviation is no fragment line ('SOCIETA'' under 'COGNOME E NOME' is a
    # label of its own).
    #
    class HeaderFragments
      MAX_ABBREVIATION = 3
      MAX_WORDS = 3

      # - lines: the lines of the page; block: Array of [line, Array<HeaderScan::Found>];
      # - close: a callable telling whether two lines are printed one under the other.
      def initialize(lines, block, close:)
        @lines = lines
        @block = block
        @close = close
      end

      # The block with its fragment lines joined, top to bottom.
      def call
        first = @lines.index(@block.first.first)
        last = @lines.index(@block.last.first)
        @lines[(first + 1)..(last + 1)].to_a.each { |line| join(line) if fragment_line?(line) }
        @block.sort_by { |pair| pair.first.center_y }
      end

      private

      def fragment_line?(line)
        @block.none? { |pair| pair.first == line } &&
          line.words.size <= MAX_WORDS && line.words.all? { |word| Tokens.type_of(word.text) == :text }
      end

      def join(line)
        upper = @block.select { |pair| pair.first.center_y < line.center_y }.max_by { |pair| pair.first.center_y }
        merged = upper && @close.call(upper.first, line) && merge(upper.last, line.words)
        return unless merged

        upper[1] = merged
        @block << [line, []]
      end

      # The matches with each word joined to the abbreviated label above it, or nil when a word has none.
      def merge(matches, words)
        merged = matches.dup
        words.each do |word|
          index = merged.index { |match| above?(match, word) }
          return nil unless index

          merged[index] = joined(merged[index], word)
        end
        merged
      end

      def above?(match, word)
        abbreviation?(match) && word.left < match.words.map(&:right).max && word.right > match.words.first.left
      end

      def abbreviation?(match) = !match.lap && match.words.size == 1 && match.label.size <= MAX_ABBREVIATION

      # The match with +word+ appended ('Pos' + '.' => 'Pos.', 'Pt' + 'Cat' => 'Pt Cat'), typed by the Dictionary.
      def joined(upper, word)
        label = word.text.match?(/\A[[:punct:]]+\z/) ? "#{upper.label}#{word.text}" : "#{upper.label} #{word.text}"
        spec = Dictionary.label(label)
        upper.with(label:, words: upper.words + [word], field: spec ? spec[0] : :ignore, align: spec&.dig(1), relay: false)
      end
    end
  end
end

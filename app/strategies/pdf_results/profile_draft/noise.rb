# frozen_string_literal: true

module PdfResults
  class ProfileDraft
    #
    # = PdfResults::ProfileDraft::Noise
    #
    # The noise lines of a PDF the draft ignores (used by Furniture): lines starting with a noise word (Dictionary::
    # NOISE_WORDS: publication stamps) printed NOISE_REPEATS times or more on two pages or more, lines printing a page
    # number only ('Pagina 2'), and legend lines ('nc = Non Classificato', 'fc = Fuori Classifica - Atleta che...'),
    # whose code may read as an anchor ('fc' in the rank column).
    #
    module Noise
      NOISE_REPEATS = 3
      LEGEND_WORDS = 4

      module_function

      # One sample of each noise line and of each page-number-only line among +lines+ (the furniture candidates).
      def lines(lines)
        repeated(lines.select { |line| line.text.match?(Dictionary::NOISE_WORDS) }) +
          lines.select { |line| line.text.match?(Dictionary::PAGE_NUMBER_ONLY) }.uniq { |line| Patterns.key(line.text) }
      end

      # One sample of each line of +lines+ printed NOISE_REPEATS times or more on two pages or more.
      def repeated(lines)
        groups = lines.group_by { |line| Patterns.key(line.text) }.values
        groups.select { |group| group.size >= NOISE_REPEATS && group.map(&:page).uniq.size >= 2 }.map(&:first)
      end

      # The ignore regexp sources of the legend lines among +lines+ (header lines apart): their first LEGEND_WORDS
      # words, numbers generalized.
      def legend_sources(lines, headers:)
        legends = lines.select { |line| line.text.match?(Dictionary::LEGEND) && headers.exclude?(line) }
        legends.map { |line| "^#{Patterns.generalize(line.words.first(LEGEND_WORDS).map(&:text).join(' '))}" }.uniq
      end
    end
  end
end

# frozen_string_literal: true

module PdfResults
  class ProfileDraft
    #
    # = PdfResults::ProfileDraft::HeaderScan
    #
    # Finds the header lines of the results tables with the Dictionary (no profile yet): a line that is not a result
    # row, with at least two known labels (lap labels apart) covering at least half of its words. Header lines printed
    # one under the other (within LINE_GAP median word heights) form a block (FIN relay tables: 'STAFFETTA' over
    # 'COGNOME E NOME'; Niagara: 'Pos ... Società' over four 'n° Frazionista' lines); a line of label pieces under a
    # block joins it (HeaderFragments).
    #
    # Result (#call => Scan): the labels with the spelling printed first ({ label => [field, align] }), the second
    # occurrence of a label printed twice on one line ('POS#2' => :heat_rank, anything else :ignore), the unknown words
    # of the header lines (proposed as ignored labels), the lap label regexp, the relay marker and the fields of the
    # relay swimmer rows, the labels of the most printed header line (for +detect.header_labels+) and the header lines.
    #
    class HeaderScan
      LINE_GAP = 2.5
      WORD_GAP = Geometry::LabelMatcher::WORD_GAP
      MIN_LABELS = 2
      MIN_COVERAGE = 0.5
      SWIMMER_FIELDS = %i[name year nation category nation_or_category].freeze
      DETECT_FIELDS = %i[rank name relay_name year timing].freeze

      Found = Data.define(:label, :words, :field, :align, :relay, :lap)
      Scan = Data.define(:labels, :unknown, :lap_label, :relay_label, :relay_fields, :main_labels, :header_lines)

      def initialize(lines_by_page)
        @lines_by_page = lines_by_page
      end

      def call
        blocks = @lines_by_page.flat_map { |lines| blocks_of(lines) }
        found = blocks.flatten(1)
        relay_label, relay_fields = relay_of(blocks)
        Scan.new(labels: labels_of(found), unknown: unknown_of(found), lap_label: lap_label_of(found),
                 relay_label:, relay_fields: relay_fields || [], main_labels: main_labels_of(found), header_lines: found.map(&:first))
      end

      # The label matches of +line+ (Array<Found>), longest labels first, left to right; nil when it is no header line.
      def header_matches(line)
        return if line.words.size < MIN_LABELS || RankLines.row?(line)

        found = matches(line)
        named = found.count { |match| !match.lap }
        covered = found.sum { |match| match.words.size }
        found if named >= MIN_LABELS && covered >= MIN_COVERAGE * line.words.size
      end

      private

      # The header blocks of one page: Array of blocks, each an Array of [line, Array<Found>].
      def blocks_of(lines)
        blocks = []
        lines.each do |line|
          found = header_matches(line)
          next unless found

          last = blocks.last&.last&.first
          last && close?(last, line) ? blocks.last << [line, found] : blocks << [[line, found]]
        end
        blocks.map { |block| HeaderFragments.new(lines, block, close: method(:close?)).call }
      end

      def close?(previous, line) = (line.center_y - previous.center_y) <= LINE_GAP * Geometry::LineBuilder.median_height(line.words)

      # Every label (dictionary or lap) printed on +line+, a word in one label at most.
      def matches(line)
        words = line.words
        gap = WORD_GAP * Geometry::LineBuilder.median_height(words)
        found = []
        index = 0
        while index < words.size
          match = match_at(words, index, gap)
          found << match if match
          index += match ? match.words.size : 1
        end
        found
      end

      # The longest label starting at words[index] (adjacent words only), or nil.
      def match_at(words, index, gap)
        Dictionary::MAX_LABEL_WORDS.downto(1).each do |size|
          run = words[index, size]
          next if run.size < size || !adjacent?(run, gap)

          text = run.map(&:text).join(' ')
          spec = Dictionary.label(text)
          return Found.new(label: text, words: run, field: spec[0], align: spec[1], relay: spec[2] == true, lap: false) if spec
          return Found.new(label: text, words: run, field: :lap, align: nil, relay: false, lap: true) if size <= 2 && lap?(text)
        end
        nil
      end

      def adjacent?(run, gap) = run.each_cons(2).all? { |left, right| right.left - left.right <= gap }

      def lap?(text) = !Tokens.lap_label(text).nil? && text.match?(/\A\d+(?: ?m)?\z/i)

      # { label => [field, align] }: the spelling printed first, then 'LABEL#2' for a label printed twice on one line.
      def labels_of(found)
        labels = {}
        found.map(&:last).each do |matches|
          seen = Hash.new(0)
          matches.reject(&:lap).sort_by { |match| match.words.first.left }.each { |match| add_label(labels, seen, match) }
        end
        labels
      end

      def add_label(labels, seen, match)
        norm = Geometry::LabelMatcher.normalize(match.label)
        first = labels.keys.find { |label| Geometry::LabelMatcher.normalize(label) == norm } || match.label
        labels[first] ||= [match.field, match.align]
        seen[norm] += 1
        labels["#{first}##{seen[norm]}"] ||= [Dictionary::REPEATED.fetch(match.field, :ignore), nil] if seen[norm] > 1
      end

      # Words of the header lines that are no label: runs of adjacent words with a letter (ordinals, single characters
      # and punctuation left out), as printed.
      def unknown_of(found)
        texts = found.reject { |_line, matches| matches.empty? }.flat_map { |line, matches| unused_runs(line, matches) }
        texts.uniq.select { |text| text.match?(/[[:alpha:]]/) && text.size >= 2 && !text.match?(/\A\d+°\z/) }
      end

      def unused_runs(line, matches)
        used = matches.flat_map(&:words)
        runs(line.words.reject { |word| used.include?(word) }, line)
      end

      def runs(words, line)
        gap = WORD_GAP * Geometry::LineBuilder.median_height(line.words)
        words.slice_when { |left, right| right.left - left.right > gap || line.words.index(right) != line.words.index(left) + 1 }
             .map { |run| run.map(&:text).join(' ') }
      end

      # The lap label regexp source: the length, then 'm' printed with or without a blank (or no unit at all).
      def lap_label_of(found)
        printed = found.flat_map { |_line, matches| matches.select(&:lap).map(&:label) }
        printed.empty? ? nil : lap_source(printed)
      end

      def lap_source(printed)
        unit = printed.any? { |text| text.end_with?('M') } ? '[mM]' : 'm'
        return "^(?<len>\\d{2,4}) ?#{unit}$" if printed.none? { |text| text.match?(/\A\d+\z/) }

        "^(?<len>\\d{2,4})(?: ?#{unit})?$"
      end

      # [relay label, swimmer fields] of the first block with a relay marker, or nil.
      def relay_of(blocks)
        blocks.each do |block|
          index = block.index { |_line, matches| matches.any?(&:relay) }
          next unless index

          marker = block[index].last.find(&:relay)
          swimmer_line = marker.field == :relay_name ? block[index + 1] : block[index]
          return [marker.label, swimmer_fields(swimmer_line&.last)]
        end
        nil
      end

      def swimmer_fields(matches)
        Array(matches).sort_by { |match| match.words.first.left }.map(&:field).select { |field| SWIMMER_FIELDS.include?(field) }.uniq
      end

      # The rank, name, year and timing labels (as printed) of the header line naming most of them, the one printed most
      # often among those.
      def main_labels_of(found)
        detect = ->(matches) { matches.select { |match| DETECT_FIELDS.include?(match.field) } }
        groups = found.group_by { |line, _matches| line.text }.values
        best = groups.max_by { |group| [detect.call(group.first.last).size, group.size] }
        best ? detect.call(best.first.last).map(&:label).uniq.first(4) : []
      end
    end
  end
end

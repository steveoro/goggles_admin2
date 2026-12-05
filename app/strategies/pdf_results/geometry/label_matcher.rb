# frozen_string_literal: true

module PdfResults
  module Geometry
    #
    # = PdfResults::Geometry::LabelMatcher
    #
    # Finds the profile labels among the words of the lines of a header block (used by HeaderFinder).
    #
    # - A label matches a run of adjacent words of one line, compared case-insensitively and ignoring spaces
    #   ('COGNOME E NOME' = 'COGNOME' 'E' 'NOME'; a collided 'COGNOMEENOME' matches too).
    # - A label may also wrap over up to MAX_FRAGMENTS stacked lines (FICR prints 'Pos' over '.' and 'Pt' over 'Cat'):
    #   each fragment must overlap the one above it horizontally; 'Pos.' then matches 'Pos' + '.'.
    # - The lap label (a Regexp with a named group +len+) is tried on runs of up to three words joined by one space.
    # - Longer labels are matched first; a word belongs to one label at most.
    # - The same label printed twice is keyed 'POS', then 'POS#2' (lines top to bottom, then left to right); a profile
    #   entry 'POS#2' overrides the field and/or the alignment of that occurrence only (what it leaves out comes from
    #   'POS').
    #
    class LabelMatcher
      MAX_RUN = 6
      MAX_FRAGMENTS = 3
      MAX_LAP_WORDS = 3
      # Widest gap between the words of one label, in median word heights.
      WORD_GAP = 1.2
      LAP_FIELD = :lap

      Spec = Data.define(:label, :norm, :field, :align)

      # One label found in a block: +level+ is the index of its (first) line in the block; +forced+ tells an alignment
      # given by the profile.
      Match = Data.define(:key, :field, :align, :forced, :lap_length, :words, :level) do
        def left = words.map(&:left).min
        def right = words.map(&:right).max
        def lap? = field == LabelMatcher::LAP_FIELD
      end

      # Lowercase text without blanks, typographic apostrophes made plain.
      def self.normalize(text) = text.to_s.unicode_normalize(:nfc).downcase.tr('’‘`´', "''''").gsub(/\s+/, '')

      # - <tt>labels</tt>: { "COGNOME E NOME" => { field: :name, align: :left }, "POS" => :rank, ... } (string or symbol
      #   option keys; a bare value is the field);
      # - <tt>lap_label</tt>: Regexp (or String) with a named group +len+, or nil.
      def initialize(labels:, lap_label: nil)
        @specs = []
        @overrides = {}
        labels.each { |label, options| add_spec(label.to_s, options.is_a?(Hash) ? options.transform_keys(&:to_sym) : { field: options }) }
        @specs.sort_by! { |spec| -spec.norm.length }
        @lap_label = lap_label.nil? || lap_label.is_a?(Regexp) ? lap_label : Regexp.new(lap_label.to_s)
      end

      # The labels found in +block+ (Array<Line>): Array<Match>, sorted by level then left.
      def call(block)
        used = {}
        accepted = candidates(block).reject do |candidate|
          next true if candidate[:words].any? { |word| used[word] }

          candidate[:words].each { |word| used[word] = true }
          false
        end
        keyed(accepted.sort_by { |candidate| [candidate[:level], candidate[:words].map(&:left).min] })
      end

      private

      def add_spec(label, options)
        field = options[:field]&.to_sym
        align = options[:align]&.to_sym
        occurrence = label.match(/\A(.+)#(\d+)\z/)
        return @overrides[[self.class.normalize(occurrence[1]), occurrence[2].to_i]] = [field, align] if occurrence

        @specs << Spec.new(label:, norm: self.class.normalize(label), field:, align:)
      end

      # Every possible match in the block, longest label first.
      def candidates(block)
        runs_by_line = block.map { |line| runs(line) }
        found = []
        runs_by_line.each_with_index do |runs, level|
          runs.each do |run|
            found.concat(label_candidates(runs_by_line, level, run, run, 1))
            found << lap_candidate(run, level) if @lap_label && run.size <= MAX_LAP_WORDS
          end
        end
        found.compact.sort_by { |candidate| [-candidate[:length], candidate[:fragments], candidate[:level], candidate[:words].first.left] }
      end

      # Runs of adjacent words of a line (at most MAX_RUN words, no gap wider than WORD_GAP median heights).
      def runs(line)
        max_gap = WORD_GAP * LineBuilder.median_height(line.words)
        words = line.words
        words.each_index.flat_map do |first|
          last = first
          last += 1 while last + 1 < words.size && last - first + 1 < MAX_RUN && words[last + 1].left - words[last].right <= max_gap
          (first..last).map { |stop| words[first..stop] }
        end
      end

      # The labels matching +words+ (a run of line +level+ after the fragments above it, if any), then those going on with
      # the runs of the next line that overlap +last_run+, while some label still starts with the text so far.
      def label_candidates(runs_by_line, level, words, last_run, fragments)
        norm = self.class.normalize(words.map(&:text).join)
        found = @specs.select { |spec| spec.norm == norm }
                      .map { |spec| { spec:, words:, level: level - fragments + 1, length: norm.length, fragments: } }
        return found unless fragments < MAX_FRAGMENTS && prefix?(norm)

        Array(runs_by_line[level + 1]).select { |below| overlap?(last_run, below) }.each do |below|
          found.concat(label_candidates(runs_by_line, level + 1, words + below, below, fragments + 1))
        end
        found
      end

      def prefix?(norm) = @specs.any? { |spec| spec.norm.length > norm.length && spec.norm.start_with?(norm) }

      def overlap?(run, below) = run.last.right > below.first.left && below.last.right > run.first.left

      def lap_candidate(run, level)
        printed = run.map(&:text).join(' ')
        found = @lap_label.match(printed)
        return unless found&.names&.include?('len')

        { lap: printed, lap_length: found[:len].to_i, words: run, level:, length: self.class.normalize(printed).length, fragments: 1 }
      end

      # Builds the Matches, keying repeated labels 'LABEL#n' and applying the per-occurrence overrides.
      def keyed(candidates)
        seen = Hash.new(0)
        candidates.map do |candidate|
          label = candidate[:lap] || candidate[:spec].label
          count = (seen[self.class.normalize(label)] += 1)
          key = count > 1 ? "#{label}##{count}" : label
          candidate[:lap] ? lap_match(candidate, key) : label_match(candidate, key, count)
        end
      end

      def lap_match(candidate, key)
        Match.new(key:, field: LAP_FIELD, align: nil, forced: false, lap_length: candidate[:lap_length], words: candidate[:words],
                  level: candidate[:level])
      end

      def label_match(candidate, key, count)
        spec = candidate[:spec]
        field, align = @overrides.fetch([spec.norm, count], [])
        align ||= spec.align
        Match.new(key:, field: field || spec.field, align:, forced: !align.nil?, lap_length: nil, words: candidate[:words],
                  level: candidate[:level])
      end
    end
  end
end

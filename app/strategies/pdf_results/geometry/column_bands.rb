# frozen_string_literal: true

module PdfResults
  module Geometry
    #
    # = PdfResults::Geometry::ColumnBands
    #
    # The columns of a results table, found from its header row(s) and refined from its data rows.
    #
    # The header gives x, never y: each label seeds a Band from its extent (HeaderFinder finds the header lines,
    # LabelMatcher the labels in them, BandLayout holds the geometry rules). Labels stacked over two or more header lines
    # in the same x range share one column: #bands lists the top label of each column, #stack the whole column (name over
    # team: the record reader gives the first occupied line of a record to the upper label). Words go to the band they
    # overlap most (ties: the band whose significant edge is nearest); words overlapping no band are #unassigned (Niagara's
    # unlabelled delta column, page margins, section titles).
    #
    # Lap rows (#lap_row, LapRows tells them): the lines of lap labels Niagara prints under the header of its 800 and
    # 1500 m, starting under the year or the name, would cut those columns: their lap labels stay out of the columns (the
    # final time and the points they close with stay in), and the record lines of their lap level are read under the
    # bands of the lap row. Lap labels stacked in the lap columns (FIN, FICR 1500 m) give their lengths as before.
    #
    #   bands = ColumnBands.detect(lines, labels: { 'POS' => { field: :rank }, 'COGNOME E NOME' => { field: :name } },
    #                                     lap_label: /^(?<len>\d{2,4}) ?m$/)
    #   bands = bands.refine(lines_below_the_header)
    #   bands.assign(line) # => { Band => [Word] } for every band, left to right
    #
    class ColumnBands
      attr_reader :header_lines

      # The first header block of +lines+ (Array<Line>) as a ColumnBands (seeded, not yet refined), or nil.
      # (See LabelMatcher for +labels+ and +lap_label+.)
      def self.detect(lines, labels:, lap_label: nil)
        detect_all(lines, labels:, lap_label:).first
      end

      # Every header block of +lines+, top to bottom (Firenze repeats the header for each category, Niagara for each
      # event): Array<ColumnBands>.
      def self.detect_all(lines, labels:, lap_label: nil)
        HeaderFinder.new(labels:, lap_label:).call(lines).map { |header| from_header(header) }
      end

      # A ColumnBands seeded from a HeaderFinder::Header: every label of a column spans the whole column (the lap labels of
      # the lap rows stay out of the columns: LapRows).
      def self.from_header(header)
        in_rows, matches = LapRows.split(header.matches)
        lap_rows = LapRows.by_level(header.matches, in_rows).transform_values { |labels| labels.map { |found| band_of(found) } }
        new(columns: BandLayout.columns(matches).map { |column| column_of(column) }, header_lines: header.lines,
            forced: header.matches.select(&:forced).map(&:key), lap_rows:)
      end

      # The Bands of a column of labels (LabelMatcher::Match), each one spanning the whole column.
      def self.column_of(labels)
        left = labels.map(&:left).min
        right = labels.map(&:right).max
        labels.map { |found| band_of(found, left:, right:) }
      end

      def self.band_of(found, left: found.left, right: found.right)
        Band.new(key: found.key, field: found.field, left:, right:, align: found.align, lap_length: found.lap_length)
      end
      private_class_method :from_header, :column_of, :band_of

      # - <tt>columns</tt>: Array of stacks of Bands, top label first (laid out here: see BandLayout.layout; the bands of a
      #   stack take the geometry of the top one);
      # - <tt>forced</tt>: keys of the bands whose alignment comes from the profile;
      # - <tt>lap_rows</tt>: { lap level => [Band, ...] }, the lap labels of the lap rows (see #lap_row);
      # - <tt>lap_level</tt>: the lap level of the bands of a lap row (#lap_row), nil for those of the header.
      def initialize(columns:, header_lines:, forced: [], lap_rows: {}, lap_level: nil)
        @forced = forced.freeze
        @columns = lay_out(columns).map(&:freeze).freeze
        @header_lines = header_lines.freeze
        @bands = @columns.map(&:first).freeze
        @lap_rows = lap_rows.freeze
        @lap_level = lap_level
        @lap_row_bands = {}
      end

      # The bands, one per column (the top label of each stack), left to right, never overlapping.
      attr_reader :bands

      # The whole column of +band+, top label first.
      def stack(band) = @columns.find { |column| column.first == band } || [band]

      # Every label band, stacked ones included.
      def label_bands = @columns.flatten

      # The number of lap rows of the header.
      def lap_rows = @lap_rows.size

      # The ColumnBands the record lines of lap +level+ are read under when the header prints that level as a lap row
      # (one column per lap label, plus the columns of the header overlapping none of them: the final time, the points),
      # else nil.
      def lap_row(level)
        labels = @lap_rows[level]
        return unless labels

        @lap_row_bands[level] ||= begin
          others = @columns.reject { |column| labels.any? { |label| BandLayout.overlap([label], column.first).positive? } }
          self.class.new(columns: labels.zip + others, header_lines:, forced: @forced, lap_level: level)
        end
      end

      # The lap length +band+ gives at lap +level+: its own on the bands of a lap row, else that of the label stacked at
      # +level+ in its column (FIN and FICR 1500 m), or nil.
      def lap_length(band, level) = (@lap_level ? band : stack(band)[level])&.lap_length

      # A new ColumnBands refined from the data rows among +data_lines+ (those with a word in the first band; header lines
      # are skipped). A band with no word in those rows keeps its seed.
      def refine(data_lines)
        rows = data_rows(data_lines)
        return self if rows.empty?

        columns = @columns.map do |column|
          cells = rows.filter_map { |row| row[column.first] }
          cells.empty? ? column : [BandLayout.refined(column.first, cells, forced: @forced.include?(column.first.key))] + column.drop(1)
        end
        self.class.new(columns:, header_lines:, forced: @forced, lap_rows: @lap_rows)
      end

      # { Band => [Word] } for every band (left to right; empty arrays included), the words of +line+ sorted by left.
      def assign(line)
        result = bands.index_with { [] }
        line.words.each do |word|
          band = band_for(word)
          result[band] << word if band
        end
        result
      end

      # The words of +line+ that overlap no band.
      def unassigned(line) = line.words.reject { |word| band_for(word) }

      # The band +word+ overlaps most (ties: the nearest significant edge), or nil.
      def band_for(word)
        overlaps = bands.map { |band| [band, word.overlap(band.left, band.right)] }.select { |_band, size| size.positive? }
        return if overlaps.empty?

        best = overlaps.map(&:last).max
        overlaps.select { |_band, size| (best - size) < 0.01 }.map(&:first).min_by { |band| band.edge_distance(word) }
      end

      private

      # The cells ({ Band => [left, right] }, see BandLayout.cells) of the lines of +data_lines+ with a word in the first
      # band (#first_band_word?).
      def data_rows(data_lines)
        lines = (data_lines - header_lines).select { |line| line.words.any? { |word| first_band_word?(word) } }
        join_gap = BandLayout::JOIN_GAP * LineBuilder.median_height(lines.flat_map(&:words))
        lines.map { |line| BandLayout.cells(line, join_gap, text_after: method(:text_band_after)) { |word| band_for(word) } }
      end

      # True when +word+ lies in the first band and overlaps no lap row label more (the first timing of a Niagara 1500 m
      # lap row, printed under the 400m or 950m label, also overlaps Pos: its line is no data row).
      def first_band_word?(word)
        return false unless band_for(word) == bands.first

        size = word.overlap(bands.first.left, bands.first.right)
        @lap_rows.values.flatten.none? { |label| word.overlap(label.left, label.right) > size }
      end

      # The band right of +word+ (the nearest one starting after it) when it is a text band (aligned :left), else nil.
      def text_band_after(word)
        band = bands.select { |candidate| candidate.left >= word.right }.min_by(&:left)
        band if band&.text?
      end

      # The columns sorted by their top bands laid out (BandLayout.layout), the geometry copied down each stack (a stacked
      # band keeps the alignment the profile gives it).
      def lay_out(columns)
        BandLayout.layout(columns.map(&:first)).map do |top|
          lower = columns.find { |column| column.first.key == top.key }.drop(1)
          [top] + lower.map { |band| band.with(left: top.left, right: top.right, align: @forced.include?(band.key) ? band.align : top.align) }
        end
      end
    end
  end
end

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

      # A ColumnBands seeded from a HeaderFinder::Header: every label of a column spans the whole column.
      def self.from_header(header)
        columns = BandLayout.columns(header.matches).map do |column|
          left = column.map(&:left).min
          right = column.map(&:right).max
          column.map { |found| Band.new(key: found.key, field: found.field, left:, right:, align: found.align, lap_length: found.lap_length) }
        end
        new(columns:, header_lines: header.lines, forced: header.matches.select(&:forced).map(&:key))
      end
      private_class_method :from_header

      # - <tt>columns</tt>: Array of stacks of Bands, top label first (laid out here: see BandLayout.layout; the bands of a
      #   stack take the geometry of the top one);
      # - <tt>forced</tt>: keys of the bands whose alignment comes from the profile.
      def initialize(columns:, header_lines:, forced: [])
        @forced = forced.freeze
        @columns = lay_out(columns).map(&:freeze).freeze
        @header_lines = header_lines.freeze
        @bands = @columns.map(&:first).freeze
      end

      # The bands, one per column (the top label of each stack), left to right, never overlapping.
      attr_reader :bands

      # The whole column of +band+, top label first.
      def stack(band) = @columns.find { |column| column.first == band } || [band]

      # Every label band, stacked ones included.
      def label_bands = @columns.flatten

      # A new ColumnBands refined from the data rows among +data_lines+ (those with a word in the first band; header lines
      # are skipped). A band with no word in those rows keeps its seed.
      def refine(data_lines)
        rows = data_rows(data_lines)
        return self if rows.empty?

        columns = @columns.map do |column|
          cells = rows.filter_map { |row| row[column.first] }
          cells.empty? ? column : [BandLayout.refined(column.first, cells, forced: @forced.include?(column.first.key))] + column.drop(1)
        end
        self.class.new(columns:, header_lines:, forced: @forced)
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
      # band.
      def data_rows(data_lines)
        lines = (data_lines - header_lines).select { |line| line.words.any? { |word| band_for(word) == bands.first } }
        join_gap = BandLayout::JOIN_GAP * LineBuilder.median_height(lines.flat_map(&:words))
        lines.map { |line| BandLayout.cells(line, join_gap, text_after: method(:text_band_after)) { |word| band_for(word) } }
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

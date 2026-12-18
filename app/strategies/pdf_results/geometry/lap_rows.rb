# frozen_string_literal: true

module PdfResults
  module Geometry
    #
    # = PdfResults::Geometry::LapRows
    #
    # Tells the lap rows of a header block (used by ColumnBands, see ColumnBands#lap_row): the header lines below its
    # first line of lap labels made of lap labels (the labels of the final time and of the score may close them), one
    # of them at least under no lap label of that first line.
    #
    # Niagara prints the later lap labels of its 800 and 1500 m so, right-aligned on the lap grid: they start under the
    # year (800 m: "400m … 750m FINALE Punti") or under the name (1500 m: "400m … 900m", "950m … 1450m FINALE Punti").
    # FIN prints its second lap level on the team line, FICR its lap-only lines straight under the lap columns: no lap
    # row there.
    #
    module LapRows
      # The fields whose labels may close a lap row.
      CLOSING_FIELDS = %i[timing score].freeze

      module_function

      # [the lap labels of the lap rows, the other labels] of +matches+ (LabelMatcher::Match of one header block).
      def split(matches)
        levels = levels(matches)
        matches.partition { |found| found.lap? && levels.include?(found.level) }
      end

      # { lap level => [Match, ...] left to right } of the lap row labels +in_rows+ (from #split): the lap level of a row
      # is the position of its line among the header lines holding lap labels (the first one is level 0).
      def by_level(matches, in_rows)
        lap_levels = matches.select(&:lap?).map(&:level).uniq.sort
        in_rows.group_by(&:level).to_h { |level, labels| [lap_levels.index(level), labels.sort_by(&:left)] }
      end

      # The levels (header line indexes) of the lap rows among +matches+.
      def levels(matches)
        top = first_lap_line(matches)
        return [] if top.empty?

        matches.group_by(&:level).filter_map { |level, line| level if level > top.first.level && lap_row?(line, top) }
      end

      # The lap labels of the first header line holding lap labels.
      def first_lap_line(matches)
        laps = matches.select(&:lap?)
        first = laps.map(&:level).min
        laps.select { |found| found.level == first }
      end

      # True when +line+ (the labels of one header line) holds lap labels, and closing labels only besides them, one of
      # its lap labels under no label of +top+.
      def lap_row?(line, top)
        laps = line.select(&:lap?)
        return false if laps.empty? || line.any? { |found| !found.lap? && CLOSING_FIELDS.exclude?(found.field) }

        laps.any? { |found| top.none? { |other| BandLayout.overlap([other], found).positive? } }
      end
      private_class_method :levels, :first_lap_line, :lap_row?
    end
  end
end

# frozen_string_literal: true

module PdfResults
  class ProfileDraft
    #
    # = PdfResults::ProfileDraft::ColumnScan
    #
    # Reads the result rows under the draft labels (Geometry::ColumnBands, the bands of the engine) and checks the
    # labels against what their columns hold:
    # - a typed field whose cells mostly fail its type (RecordReader::FieldTypes) and an unknown label take the type of
    #   their cells (Tokens.type_of: a year, a timing, a score) when the profile has no column of that type yet, else
    #   'ignore' ('NAZ' stays 'nation_or_category' even when it prints nation codes only: as 'nation' its band no
    #   longer takes a code printed left of the label, Lalla Cecchi);
    # - the anchor: the rank, plus the lane when some row has a lane and no rank (FIN NON CLASSIFICATI rows);
    # - the continuation of a record: 'delta_row' when the lines under the rows print timings in the lap columns,
    #   packed lap tokens (LapTokens) when the lines under the rows are made of them; 'delta_row' too when the header
    #   has lap columns but the rows read (MAX_ROWS) show neither (a meeting of 50 m events first).
    #
    class ColumnScan
      MAX_ROWS = 600
      MIN_CELLS = 5
      MISMATCH_SHARE = 0.6
      MIN_DELTA_ROWS = 3
      TYPE_FIELDS = { year: :year, timing: :timing, score: :score }.freeze

      Scan = Data.define(:labels, :anchor, :laps, :notes)

      # - labels: { printed label => [field, align] }; lap_label: regexp source or nil.
      def initialize(lines_by_page, labels:, lap_label:)
        @lines_by_page = lines_by_page
        @labels = labels
        @lap_label = lap_label && Regexp.new(lap_label)
        @cells = Hash.new { |hash, key| hash[key] = [] }
        @rows = 0
        @lane_only = 0
        @delta_rows = 0
        @packed = []
      end

      def call
        @lines_by_page.each { |lines| read_page(lines) }
        notes = []
        labels = typed_labels(notes)
        Scan.new(labels:, anchor: anchor_fields(labels), laps: laps_rule(notes), notes:)
      end

      private

      def engine_labels = @labels.to_h { |label, (field, align)| [label, { field:, align: }.compact] }

      def read_page(lines)
        return if @rows >= MAX_ROWS

        headers = Geometry::ColumnBands.detect_all(lines, labels: engine_labels, lap_label: @lap_label)
        headers.each_with_index do |header, index|
          from = lines.index(header.header_lines.last) + 1
          upto = headers[index + 1] ? lines.index(headers[index + 1].header_lines.first) : lines.size
          read_rows(header.refine(lines[from...upto]), lines[from...upto])
        end
      end

      def read_rows(bands, lines)
        lines.each_with_index do |line, index|
          next unless RankLines.row?(line)

          @rows += 1
          cells = bands.assign(line)
          cells.each { |band, words| @cells[band.key] << words.map(&:text).join(' ') unless band.field == :lap }
          @lane_only += 1 if lane_only?(cells)
          follow(bands, lines[index + 1], cells)
        end
      end

      def lane_only?(cells)
        rank = cells.find { |band, _words| band.field == :rank }&.last
        lane = cells.find { |band, _words| band.field == :lane }&.last
        rank && rank.empty? && lane.present? && RecordReader::FieldTypes.accepts?(:lane, lane.first.text)
      end

      # The line under a row: a delta row (timings in the lap bands under a row with timings there too) or packed laps.
      def follow(bands, line, row_cells)
        return if line.nil? || RankLines.row?(line)

        @delta_rows += 1 if lap_timings(row_cells).positive? && lap_timings(bands.assign(line)).positive?
        @packed.concat(line.words.map(&:text)) if line.words.all? { |word| LapTokens.packed?(word.text) }
      end

      # The timings (bracketed deltas too) in the lap bands of a line's cells.
      def lap_timings(cells)
        cells.select { |band, _words| band.field == :lap }.values.flatten.count { |word| Tokens.timing?(word.text.delete('()')) }
      end

      # The labels with their fields checked against their cells.
      def typed_labels(notes)
        taken = @labels.values.to_set(&:first)
        @labels.to_h do |label, (field, align)|
          guess = guess_field(field, @cells[label], taken)
          if guess && guess != field
            notes << "column '#{label}': #{field} -> #{guess} (from its content)"
            taken << guess
          end
          [label, [guess || field, align]]
        end
      end

      # The field the cells of a column call for, or nil to keep +field+.
      def guess_field(field, cells, taken)
        cells = cells.reject(&:empty?)
        return unless retype?(field, cells)

        candidate = TYPE_FIELDS[cells.map { |cell| Tokens.type_of(cell) }.tally.max_by(&:last).first]
        candidate && taken.exclude?(candidate) ? candidate : :ignore
      end

      # True when the cells of a typed (or ignored) column mostly fail the type of +field+.
      def retype?(field, cells)
        return false if cells.size < MIN_CELLS || RecordReader::FieldTypes.text?(field)

        field == :ignore || cells.count { |cell| !RecordReader::FieldTypes.accepts?(field, cell) } >= MISMATCH_SHARE * cells.size
      end

      def anchor_fields(labels)
        fields = labels.values.map(&:first)
        anchor = fields.include?(:rank) ? [:rank] : []
        anchor << :lane if fields.include?(:lane) && @lane_only.positive?
        anchor.presence || [:rank]
      end

      def laps_rule(notes)
        return 'delta_row' if @delta_rows >= MIN_DELTA_ROWS

        token = LapTokens.source(@packed)
        notes << "packed lap tokens read as '#{token}'" if token
        return { 'token' => token } if token
        return unless @lap_label

        notes << "lap columns in the header but no lap rows among the rows read: 'delta_row' assumed"
        'delta_row'
      end
    end
  end
end

# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::PagePlan
    #
    # What can be said of the lines of one page before reading any record (used by PageWalker):
    #
    # - the kind of the lines recognised by text alone: :ignore (profile +ignore+), :section (category, heat, unranked
    #   rules), :meeting (a meeting name line of the first page printed again), :place (+meeting.place_date+), :header
    #   (the lines of a header block);
    # - the header blocks (ColumnBands.detect_all), each refined from the lines below it down to the next header,
    #   leaving out the lines of a known kind (a footer must not move a band); with a team ranking table in the profile
    #   (+sections.ranking.table+), the headers of its labels too (#ranking_at?).
    #
    class PagePlan
      Kind = Data.define(:type, :rule, :match)

      attr_reader :kinds

      def initialize(lines, profile:, meeting_texts: [])
        @lines = lines
        @profile = profile
        @meeting_texts = meeting_texts
        @kinds = lines.map { |line| static_kind(line.text) }
        @bands_at = {}
        @ranking_at = {}
        plan_headers
      end

      # Marks the lines of unknown kind whose text is one of +texts+ (the meeting name lines, once read) as :meeting.
      def meeting!(texts)
        @lines.each_with_index do |line, index|
          @kinds[index] = Kind.new(type: :meeting, rule: nil, match: nil) if @kinds[index].nil? && texts.include?(line.text)
        end
      end

      # The refined ColumnBands of the header block starting at line +index+, or nil.
      def bands_at(index) = @bands_at[index]

      def header_lines? = @bands_at.any?

      # True when the header block starting at line +index+ is a team ranking table.
      def ranking_at?(index) = @ranking_at.key?(index)

      private

      def static_kind(text)
        return Kind.new(type: :ignore, rule: nil, match: nil) if @profile.ignore.any? { |pattern| Profile.match(pattern, text) }

        @profile.sections.each do |rule|
          found = !rule.event_title? && Profile.match(rule.pattern, text)
          return Kind.new(type: :section, rule:, match: found) if found
        end
        return Kind.new(type: :meeting, rule: nil, match: nil) if @meeting_texts.include?(text)

        found = Profile.match(@profile.meeting_place_date, text)
        found && Kind.new(type: :place, rule: nil, match: found)
      end

      def plan_headers
        headers = detect_headers
        starts = headers.map { |header, _ranking| @lines.index(header.header_lines.first) } + [@lines.size]
        headers.each_with_index do |(header, ranking), position|
          first = starts[position]
          last = @lines.index(header.header_lines.last)
          (first..last).each { |index| @kinds[index] = Kind.new(type: :header, rule: nil, match: nil) }
          @bands_at[first] = header.refine(data_lines((last + 1)...starts[position + 1]))
          @ranking_at[first] = true if ranking
        end
      end

      # [[ColumnBands, ranking?], ...] top to bottom: the result headers, then the ranking table headers that share no
      # line with them.
      def detect_headers
        found = Geometry::ColumnBands.detect_all(@lines, labels: @profile.labels, lap_label: @profile.lap_label).map { |header| [header, false] }
        return found unless @profile.ranking_labels

        taken = found.flat_map { |header, _ranking| header.header_lines }
        Geometry::ColumnBands.detect_all(@lines, labels: @profile.ranking_labels).each do |header|
          found << [header, true] unless header.header_lines.intersect?(taken)
        end
        found.sort_by { |header, _ranking| @lines.index(header.header_lines.first) }
      end

      # The lines of +range+ whose kind is not known by their text.
      def data_lines(range) = range.select { |index| @kinds[index].nil? }.map { |index| @lines[index] }
    end
  end
end

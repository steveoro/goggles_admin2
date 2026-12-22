# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::MeetingReader
    #
    # The meeting header of the first page: the first +meeting.name_lines+ lines above the first header (ignored lines,
    # section headings and event titles left out: a page read on its own from the middle of a document, as a fixture,
    # has no meeting name) give the name, with the pool length (+meeting.pool+, named group +pool+, else Titles.pool_length) cut
    # out of it, and so the page number printed on the same line (+detect.footer_text+: NIAGARA "28° Trofeo delle
    # Dolomiti  Foglio n. 1"); the place and the date come from the first +meeting.place_date+ line of the document (named groups
    # +place+ and +date+; the date only when Titles.meeting_date reads it with the year printed). Fields the PDF does
    # not print stay nil.
    #
    class MeetingReader
      SEPARATORS = /\A[\s\-–|,]+|[\s\-–|,]+\z/

      attr_reader :meeting, :texts

      # +lines+: the lines of the first page; +first_header+: index of its first header line (nil: no header).
      def initialize(lines, profile:, first_header:)
        @profile = profile
        top = lines.first(first_header || lines.size).reject { |line| ignored?(line.text) || heading?(line.text) }
        @texts = top.first(profile.meeting_name_lines).map(&:text).freeze
        @meeting = Records::Meeting.new(name: name_of(@texts), pool_length: pool_of(@texts), place: nil, date: nil)
      end

      # Takes the place and the date from a +meeting.place_date+ MatchData (the first one only).
      def place!(match)
        return if @placed || match.nil?

        @placed = true
        names = match.names
        @meeting.place = match[:place].strip if names.include?('place')
        @meeting.date = date_of(match[:date]) if names.include?('date')
      end

      private

      def ignored?(text) = (@profile.ignore + @profile.page_text).any? { |pattern| Profile.match(pattern, text) }

      # True for a section heading (a section rule with a pattern) or an event title (when the profile reads them).
      def heading?(text)
        @profile.sections.any? do |rule|
          rule.event_title? ? Titles.event(text) : Profile.match(rule.pattern, text)
        end
      end

      def pool_of(texts)
        texts.each do |text|
          found = Profile.match(@profile.meeting_pool, text)
          return found[:pool] if found&.names&.include?('pool')

          pool = Titles.pool_length(text)
          return pool if pool
        end
        nil
      end

      def name_of(texts)
        parts = texts.map { |text| strip_footer(strip_pool(text)).gsub(SEPARATORS, '') }.reject(&:empty?)
        parts.join(' ').presence
      end

      def strip_footer(text)
        found = @profile.footer_text.lazy.filter_map { |pattern| Profile.match(pattern, text) }.first
        found ? text.sub(found[0], '') : text
      end

      def strip_pool(text)
        found = Profile.match(@profile.meeting_pool, text)
        found ? text.sub(found[0], '') : text
      end

      # Titles.meeting_date of +text+, kept only when its 4-digit year is printed: a day/month pair with no year
      # ("31-08/10-11", "1-2/11") would otherwise read as a 2-digit year (2010-08-31, 2011-02-01).
      def date_of(text)
        date = Titles.meeting_date(text)
        date if date && text.include?(date[0, 4])
      end
    end
  end
end

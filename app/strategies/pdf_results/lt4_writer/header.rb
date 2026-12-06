# frozen_string_literal: true

module PdfResults
  class Lt4Writer
    #
    # = PdfResults::Lt4Writer::Header
    #
    # The meeting header of the LT4 root: each value from the crawled FIN link data first (PdfResults::SourceLink),
    # then from the meeting header printed in the PDF (Records::Meeting), then (only 'dates') from +fallback_date+.
    # Keys without a value are left out.
    #
    # Read by Import::Solvers::Phase1Solver: 'meetingName', 'meetingURL' + 'manifestURL' (FIN event id, meeting
    # match), 'dates' ("YYYY-MM-DD[,YYYY-MM-DD]", split on the comma), 'venueName' / 'venueAddress' (else 'place'),
    # 'poolLength'; 'dates' is also the age reference of Phase5::DataIntegrator and DataFix::SourceResolver.
    #
    class Header
      KEYS = %w[meetingName meetingURL manifestURL resultsPdfURL dates place venueName venueAddress poolLength].freeze
      ISO_DATE_RE = /\A\d{4}-\d{2}-\d{2}(?:,\d{4}-\d{2}-\d{2})*\z/
      POOL_LENGTHS = %w[25 33 50].freeze

      # - meeting: Records::Meeting or nil; link: Hash with string keys (see PdfResults::SourceLink);
      # - fallback_date: "YYYY-MM-DD" or nil.
      def initialize(meeting, link, fallback_date: nil)
        @meeting = meeting
        @link = link
        @fallback_date = fallback_date.to_s[ISO_DATE_RE]
      end

      def to_h
        printed = {
          'meetingName' => Values.text(@meeting&.name), 'dates' => meeting_dates, 'place' => Values.text(@meeting&.place),
          'poolLength' => pool_length(@meeting&.pool_length)
        }
        KEYS.index_with { |key| linked(key) || printed[key] || (@fallback_date if key == 'dates') }.compact
      end

      private

      def linked(key)
        return pool_length(@link[key]) if key == 'poolLength'
        return @link[key].to_s.strip.presence if key.end_with?('URL') # (URLs as they are)

        value = Values.text(@link[key])
        return value unless key == 'dates' && value

        value.delete(' ').match?(ISO_DATE_RE) ? value.delete(' ') : nil
      end

      def meeting_dates
        text = Values.text(@meeting&.date)
        return unless text
        return text if text.match?(ISO_DATE_RE)

        Titles.meeting_date(text)
      end

      def pool_length(value)
        text = Values.text(value)
        return unless text
        return text if POOL_LENGTHS.include?(text)

        Titles.pool_length(text)
      end
    end
  end
end

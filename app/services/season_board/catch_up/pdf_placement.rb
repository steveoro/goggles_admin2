# frozen_string_literal: true

module SeasonBoard
  class CatchUp
    #
    # = SeasonBoard::CatchUp::PdfPlacement
    #
    # (0.20.53) Places a result PDF of a past season ('<YYYY-MM-DD>-<name>-res.pdf', the crawler's names) on its meeting:
    # the season's calendar rows (their ISO date, else the header date of their meeting) and the meetings no calendar
    # row links (their header date) dated as the PDF's name; one candidate is it; among several, the only one sharing a
    # name word with the PDF (ExternalWatch::Names tokens, without its stop words). Never a guess: a PDF without a date,
    # without a meeting that day, or with no single shared word is left unplaced (nil).
    #
    class PdfPlacement
      # - db_index: the SeasonBoard::DbIndex of the PDF's season.
      def initialize(db_index:)
        @db_index = db_index
      end

      # { meeting_id:, results:, cancelled:, fin_event_id: } of the meeting the PDF reports (+meeting_id+ nil for a
      # calendar row not imported yet), or nil.
      def meeting_for(pdf_path)
        base = File.basename(pdf_path.to_s, '.*')
        date = CatchUp.date_of(base)
        return nil unless date

        found = candidates_on(date)
        found = sharing_a_word(found, CatchUp.name_of(base)) if found.size > 1
        found.size == 1 ? found.first.last : nil
      end

      private

      # [[names], placement] of the meetings of the day, one per meeting.
      def candidates_on(date)
        (calendar_candidates(date) + meeting_candidates(date)).uniq { |_names, found| found[:meeting_id] || found.object_id }
      end

      def calendar_candidates(date)
        @db_index.calendars.select { |cal| on_date?(cal, date) }.map do |cal|
          meeting = cal.meeting
          [[cal.meeting_name, meeting&.description], placement(meeting, cancelled: cal.cancelled? || meeting&.cancelled?, fin_event_id: cal.fin_event_id)]
        end
      end

      def meeting_candidates(date)
        @db_index.meetings_without_calendar.select { |meeting| meeting.header_date == date }
                 .map { |meeting| [[meeting.description], placement(meeting, cancelled: meeting.cancelled?)] }
      end

      def on_date?(calendar, date) = Builder.calendar_date(calendar) == date || calendar.meeting&.header_date == date

      def sharing_a_word(candidates, name)
        words = significant_words(name)
        candidates.select { |names, _found| significant_words(names.compact.join(' ')).intersect?(words) }
      end

      def significant_words(text) = ExternalWatch::Names.tokens(text) - ExternalWatch::Names::STOP

      def placement(meeting, cancelled:, fin_event_id: nil)
        { meeting_id: meeting&.id, results: meeting&.results? || false, cancelled: cancelled || false, fin_event_id: }
      end
    end
  end
end

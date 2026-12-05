# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::EventBook
    #
    # The events of a document, in order of appearance, and their results.
    #
    # - An event title printed again (same length, stroke, gender and relay flag: a continuation page, or the
    #   "riepilogo" summary printed after the heat sheets) goes on filling the same Records::Event.
    # - A result of a later listing of an event that matches exactly one result of an earlier listing (same name and
    #   year, or same relay name, and the same timing or status) is merged into it rather than added twice: a summary
    #   listing (a header with a heat or heat-position column) gives the rank, heat, lane, heat position and points, the
    #   heat sheet keeps its laps and category (its position in the heat becomes the heat position when the summary
    #   prints none); every other field is filled where empty.
    # - Flags: :no_event (results before any event title), :heat_ranks (results of several heats with no summary
    #   listing: their ranks are positions within each heat).
    #
    class EventBook
      SUMMARY_FIELDS = %i[rank heat lane heat_rank score].freeze
      OWN_FIELDS = %i[page words flags laps swimmers].freeze

      attr_reader :events, :flags

      def initialize
        @events = []
        @flags = []
        @listing = {}.compare_by_identity
        @merged = {}.compare_by_identity
        @summarised = {}.compare_by_identity
      end

      # The event for a title (+info+: Titles.event) printed on +line_text+; starts a new listing of it.
      def open(line_text, info)
        event = @events.find { |known| same_event?(known, info) }
        event ||= Records::Event.new(title: line_text, length: info[:length], stroke: info[:stroke], gender: info[:gender],
                                     relay: info[:relay], results: []).tap { |created| @events << created }
        @listing[event] = event.results.size
        event
      end

      # True when +event+ (a Records::Event or nil) is the event of the title +info+ (same length, stroke, gender and
      # relay flag).
      def same_event?(event, info)
        !event.nil? && [event.length, event.stroke, event.gender, event.relay] == [info[:length], info[:stroke], info[:gender], info[:relay]]
      end

      # Adds +result+ to +event+ (or to a placeholder event when nil); +summary+: it comes from a summary listing.
      def add(event, result, summary:)
        event ||= orphan_event(result.page)
        @summarised[event] = true if summary
        match = earlier_match(event, result)
        match ? merge(match, result, summary) : event.results << result
      end

      # The :heat_ranks flags (call once, after the last page).
      def finish
        @events.each do |event|
          heats = event.results.filter_map(&:heat).uniq
          next if heats.size < 2 || @summarised[event]

          @flags << Records::Flag.new(code: :heat_ranks, message: "#{event.title}: ranks are positions within #{heats.size} heats",
                                      page: event.results.first.page, severity: :warn)
        end
        self
      end

      private

      def orphan_event(page)
        @orphan_event ||= begin
          @flags << Records::Flag.new(code: :no_event, message: 'results before any event title', page:, severity: :error)
          Records::Event.new(title: nil, results: []).tap { |event| @events.unshift(event) && (@listing[event] = 0) }
        end
      end

      def earlier_match(event, result)
        key = key_of(result)
        return unless key

        found = event.results.first(@listing.fetch(event, 0)).select { |other| !@merged[other] && key_of(other) == key }
        found.first if found.size == 1
      end

      # [relay name (or team), outcome] for a relay, [name, year, outcome] for a swimmer; nil when not comparable.
      def key_of(result)
        outcome = result.timing || result.status
        return unless outcome

        relay = result.relay_name || (result.team if result.swimmers.present?)
        return [relay, outcome] if relay

        [result.name, result.year, outcome] if result.name
      end

      def merge(existing, incoming, summary)
        @merged[existing] = true
        summary ? take_summary(existing, incoming) : existing.heat_rank ||= incoming.rank
        (Records::Result.members - OWN_FIELDS).each { |field| existing[field] = incoming[field] if existing[field].nil? }
        %i[laps swimmers].each { |field| existing[field] = incoming[field] if existing[field].blank? }
        existing.words += incoming.words
        existing.flags += incoming.flags
      end

      # The summary gives rank, heat, lane, heat position and points; the heat-sheet rank becomes the heat position.
      def take_summary(existing, incoming)
        heat_position = existing.rank
        SUMMARY_FIELDS.each { |field| existing[field] = incoming[field] unless incoming[field].nil? }
        existing.heat_rank ||= heat_position
      end
    end
  end
end

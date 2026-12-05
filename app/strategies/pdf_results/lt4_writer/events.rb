# frozen_string_literal: true

module PdfResults
  class Lt4Writer
    #
    # = PdfResults::Lt4Writer::Events
    #
    # The LT4 'events' array: the results of the Records::Event list grouped by event code + event gender (as the
    # crawlers and Import::Adapters::Layout2To4 do), events in order of first appearance, results in document order:
    #
    #   { 'eventCode' => '100SL' | '4X50SL', 'eventGender' => 'F' | 'M' | 'X' (relays) | '', 'eventLength' => '100' |
    #     '4X50', 'eventStroke' => 'SL', 'eventDescription' => '100m Stile Libero', 'relay' => Boolean, 'results' => [] }
    #
    # 'eventGender' is the gender of the printed title; without one, the results are split by their own gender, and
    # those without any go to an event with an empty 'eventGender' (Phase 5 then leaves their program gender-less for
    # the operator, instead of reading a wrong one: an individual 'X' event would make every gender-less row 'X').
    # Relay keys: Phase 4 and Phase 5 build 'S<code>' for 'F'/'M'/'' and 'M<code>' for 'X'.
    #
    # The flags of each record are copied to the warnings with their context.
    #
    class Events
      def initialize(document:, context:, swimmers:, teams:, warnings:)
        @document = document
        @warnings = warnings
        @individual = IndividualRows.new(context:, swimmers:, teams:, warnings:)
        @relay = RelayRows.new(context:, swimmers:, teams:, warnings:)
      end

      def build
        remember_genders
        groups = {}
        Array(@document.events).each do |event|
          info = Values.event_info(event)
          next skip(event) unless info

          label = Values.event_label(event)
          Array(event.results).each { |result| add(groups, info, label, result) }
        end
        groups.values
      end

      private

      # First pass: the printed genders of every swimmer identity (see Swimmers#remember_gender).
      def remember_genders
        Array(@document.events).each do |event|
          info = Values.event_info(event)
          next unless info

          Array(event.results).each { |result| builder(info).remember(result, info) }
        end
      end

      def add(groups, info, label, result)
        Array(result.flags).each { |flag| @warnings.flag(flag, event: label, who: who(result)) }
        row, gender = builder(info).build(result, info, label)
        return unless row

        event_gender = info[:gender] || gender || ''
        (groups[[info[:code], event_gender]] ||= event_hash(info, event_gender))['results'] << row
      end

      def builder(info)
        info[:relay] ? @relay : @individual
      end

      def event_hash(info, gender)
        {
          'eventCode' => info[:code], 'eventGender' => gender, 'eventLength' => info[:length], 'eventStroke' => info[:stroke],
          'eventDescription' => info[:description], 'relay' => info[:relay], 'results' => []
        }
      end

      def skip(event)
        results = Array(event.results)
        return if results.empty?

        results.each { |result| Array(result.flags).each { |flag| @warnings.flag(flag, event: Values.text(event.title), who: who(result)) } }
        @warnings.add("event without a distance or a stroke: #{results.size} result(s) left out",
                      page: results.first.page, event: Values.text(event.title))
      end

      def who(result)
        Values.text(result.name) || Values.text(result.relay_name) || Values.text(result.team)
      end
    end
  end
end

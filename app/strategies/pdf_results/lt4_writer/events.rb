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
    # Ranks: 'ranking' is the rank within category + gender, as Data-Fix stores it. When the printed ranks of an event
    # count something else (PdfResults::Validation::RankScope: :heat, the position in the heat; :event, the position
    # across the categories of the event), its rows leave the printed rank out (a heat position goes to
    # 'heat_position' when the row has none) and the event gets "ranks" => "heat" | "event": Import::Phase5Populator
    # then ranks the staged rows of each program by timing. A row of a :category event with no printed rank and no
    # status, right after a ranked row of the same category and gender with the same timing, takes its ranking: a tie
    # whose rank is printed once (FICR leaves the rank of the second swimmer blank).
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
          scope = Validation::RankScope.call(event)
          Array(event.results).each { |result| add(groups, info, label, result, scope) }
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

      def add(groups, info, label, result, scope)
        Array(result.flags).each { |flag| @warnings.flag(flag, event: label, who: who(result)) }
        row, gender = builder(info).build(result, info, label)
        return unless row

        event_gender = info[:gender] || gender || ''
        group = (groups[[info[:code], event_gender]] ||= event_hash(info, event_gender))
        group['results'] << (scope == :category ? tie_rank!(row, group['results'].last) : computed_rank!(row, scope))
        group['ranks'] = scope.to_s unless scope == :category
      end

      # A row of an event whose printed ranks are not category ranks: no 'ranking' (Phase 5 computes it), the heat
      # position kept as 'heat_position'.
      def computed_rank!(row, scope)
        return row if scope == :category

        printed = row.delete('ranking')
        row['heat_position'] ||= printed if scope == :heat && printed
        row
      end

      # The ranking of +previous+ for an unranked +row+ tied with it (see the class notes).
      def tie_rank!(row, previous)
        return row unless previous && row['ranking'].nil? && previous['ranking'] && row['timing'] && !row['disqualified']

        tied = %w[timing category gender].all? { |key| previous[key] == row[key] }
        row['ranking'] = previous['ranking'] if tied
        row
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

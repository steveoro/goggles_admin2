# frozen_string_literal: true

module PdfResults
  class Validation
    #
    # = PdfResults::Validation::RankOrder
    #
    # 'rank_order': within an event (code + gender) and a category, a result with a better (lower) rank must not have
    # a slower time; equal times are fine, whatever their ranks. When the ranks restart in each heat (rank 1 in more
    # than one heat of the group), each heat is checked on its own. Results with a status, or without a readable rank
    # or time, are left out. The flag goes to the result ranked worse with a faster time.
    #
    class RankOrder
      Values = Lt4Writer::Values

      def initialize(document)
        @document = document
      end

      def call
        groups.each_value do |entries|
          if per_heat?(entries)
            entries.group_by { |entry| entry[:heat] }.each_value { |heat| check(heat) }
          else
            check(entries)
          end
        end
      end

      private

      def groups
        Array(@document.events).each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |event, memo|
          info = Values.event_info(event)
          Array(event.results).each do |result|
            entry = entry_for(result)
            memo[group_key(event, info, result)] << entry if entry
          end
        end
      end

      def entry_for(result)
        rank = Tokens.rank(result.rank)
        time = Tokens.timing_hundredths(result.timing)
        return unless rank && time && Values.status(result).nil?

        { rank:, time:, heat: Values.text(result.heat), result: }
      end

      def group_key(event, info, result)
        relay = info ? info[:relay] : false
        category, category_gender = Tokens.category_and_gender(result.category.to_s, relay:)
        gender = Values.gender(result.gender, relay:) || Values.gender(category_gender, relay:) || info&.dig(:gender)
        [info ? info[:code] : Values.text(event.title), gender, category || Values.text(result.category)]
      end

      def per_heat?(entries)
        entries.select { |entry| entry[:rank] == 1 }.filter_map { |entry| entry[:heat] }.uniq.size > 1
      end

      # Ranks in order: every entry must be at least as slow as the slowest entry of the better ranks.
      def check(entries)
        slowest = nil
        entries.group_by { |entry| entry[:rank] }.sort.each do |_rank, same_rank|
          same_rank.each { |entry| flag(entry, slowest) if slowest && entry[:time] < slowest[:time] }
          slowest = [slowest, *same_rank].compact.max_by { |entry| entry[:time] }
        end
      end

      def flag(entry, slower)
        result = entry[:result]
        message = "rank #{entry[:rank]} (#{fmt(entry[:time])}) is faster than rank #{slower[:rank]} (#{fmt(slower[:time])})"
        Validation.flag!(result, 'rank_order', message, page: result.page, severity: :warn)
      end

      def fmt(hundredths)
        Lt4Writer::Laps.format_hundredths(hundredths)
      end
    end
  end
end

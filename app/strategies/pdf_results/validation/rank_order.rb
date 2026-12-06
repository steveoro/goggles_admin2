# frozen_string_literal: true

module PdfResults
  class Validation
    #
    # = PdfResults::Validation::RankOrder
    #
    # 'rank_order': within the scope the printed ranks count in (Validation::RankScope), a result with a better (lower)
    # rank must not have a slower time; equal times are fine, whatever their ranks. Scopes: category + gender of each
    # event (:category), each heat of the event (:heat: positions in the heat, every category), the whole event
    # (:event). Results with a status, or without a readable rank or time, are left out. The flag goes to the result
    # ranked worse with a faster time.
    #
    class RankOrder
      def initialize(document)
        @document = document
      end

      def call
        Array(@document.events).each do |event|
          entries = RankScope.ranked_entries(event)
          RankScope.partition(entries, RankScope.call(event, entries:)).each { |part| check(part) }
        end
      end

      private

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

# frozen_string_literal: true

module PdfResults
  class Validation
    #
    # = PdfResults::Validation::LapChecks
    #
    # 'lap_sum' and 'lap_order' for the laps of one result (individual or relay), with 0 hundredths of tolerance and
    # only where the values are printed and readable (junk such as "(116,30)" is skipped).
    #
    # - a cumulative minus the previous one must equal the printed delta: checked only between consecutive laps (the
    #   lap step is the smallest gap between two printed lengths; the first lap counts from the start only when its
    #   length is that step);
    # - a cumulative at the final distance must equal the final time; the deltas of a complete list (from the first
    #   step to the final distance) must add up to it;
    # - cumulative times must increase, the final time being the last one.
    #
    class LapChecks
      Values = Lt4Writer::Values

      # - add: callable (code, severity, message) appending a flag to the result.
      def initialize(result, info, add)
        @laps = Values.sorted_laps(result).map do |length, lap|
          [length, Tokens.timing_hundredths(lap.timing), Tokens.timing_hundredths(lap.delta)]
        end
        @final = Tokens.timing_hundredths(result.timing)
        @total = info[:total]
        @add = add
      end

      def call
        return if @laps.empty?

        sums = delta_mismatches + final_mismatches
        @add.call('lap_sum', :warn, "lap times do not add up: #{sums.join('; ')}") if sums.any?
        order = order_breaks
        @add.call('lap_order', :warn, "cumulative times not increasing at #{order.join(', ')}") if order.any?
      end

      private

      def step
        @step ||= ([@laps.first.first] + @laps.each_cons(2).map { |(one, *), (two, *)| two - one }).select(&:positive?).min
      end

      def delta_mismatches
        previous = [0, 0] # [length, cumulative]
        @laps.filter_map do |length, cum, delta|
          start_length, start = previous
          previous = [length, cum]
          next unless cum && delta && start && length - start_length == step && cum - start != delta

          "#{length}m #{fmt(cum)} - #{fmt(start)} is not #{fmt(delta)}"
        end
      end

      def final_mismatches
        return [] unless @final

        length, cum = @laps.last
        list = []
        list << "#{length}m #{fmt(cum)} is not the final time #{fmt(@final)}" if length == @total && cum && cum != @final
        list << "deltas add up to #{fmt(delta_sum)}, not to the final time #{fmt(@final)}" if delta_sum && delta_sum != @final
        list
      end

      # Sum of the deltas of a complete lap list covering the whole distance, else nil.
      def delta_sum
        lengths = @laps.map(&:first)
        complete = @laps.all? { |_length, _cum, delta| delta } && lengths.last == @total &&
                   lengths == (1..lengths.size).map { |idx| idx * step }
        complete ? @laps.sum(&:last) : nil
      end

      def order_breaks
        timeline = @laps.filter_map { |length, cum, _delta| [length, cum] if cum }
        timeline << [@total, @final] if @final && timeline.none? { |length, _cum| length >= @total }
        timeline.each_cons(2).filter_map { |(_one, earlier), (length, later)| "#{length}m" if later <= earlier }
      end

      def fmt(hundredths)
        Lt4Writer::Laps.format_hundredths(hundredths)
      end
    end
  end
end

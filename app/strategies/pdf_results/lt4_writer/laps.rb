# frozen_string_literal: true

module PdfResults
  class Lt4Writer
    #
    # = PdfResults::Lt4Writer::Laps
    #
    # Lap rows in the crawler's LT4 formats (all timings as Tokens.timing_lt4 prints them).
    #
    # Individual results: <tt>[{ 'distance' => '50m', 'timing' => "1'04.93", 'delta' => '33.55' }, ...]</tt>; 'timing'
    # is the cumulative time (the only lap value Import::Phase5Populator reads), the final distance is left out (it is
    # the result itself), as in the crawler files.
    #
    # Relay results: one row per swimmer leg, <tt>{ 'distance' => '<leg end>m', 'timing' => cumulative (only when
    # known), 'delta' => leg time or '', 'swimmer' => key }</tt>. Phase 5 stages one relay swimmer and one relay lap per
    # row (relay order = row index), reading 'delta' and falling back to 'timing' only when 'delta' is nil: so 'delta'
    # is always present ('' when unknown) and a cumulative time is never read as a leg time.
    #
    # Missing values are derived by arithmetic only (cumulative = previous cumulative + delta, delta = cumulative -
    # previous cumulative). +notes+ collects readable messages about the data that could not be written.
    #
    module Laps
      module_function

      # Rows of an individual result (+laps+: [[length, Records::Lap], ...] sorted by length, see Values.sorted_laps).
      # A lap whose cumulative time stays unknown is dropped (Phase 5 would read it as 0).
      def individual(laps, total:, notes:)
        rows = []
        cumulatives(laps).each do |length, cum, delta|
          next if length >= total

          if cum
            rows << { 'distance' => "#{length}m", 'timing' => format_hundredths(cum), 'delta' => format_hundredths(delta) }.compact
          else
            notes << "lap #{length}m left out (no cumulative time)"
          end
        end
        rows
      end

      # Rows of a relay result, one per key of +swimmer_keys+ (nil keys give a row without 'swimmer').
      # +final+: the relay time in hundredths (the cumulative of the last leg when the relay is complete).
      # +info+: the Values.event_info of the relay event (its 'phase_length' and 'total').
      def relay(laps, swimmer_keys:, info:, final:, notes:)
        phase_length = info[:phase_length]
        times = cumulatives(laps)
        cums = times.to_h { |length, cum, _delta| [length, cum] }.merge(0 => 0)
        cums[info[:total]] ||= final if final
        notes << 'relay sub-lap times left out (one row per leg only)' if times.any? { |length, *| (length % phase_length).nonzero? }

        previous_end = 0
        swimmer_keys.each_with_index.map do |key, idx|
          leg_end = (idx + 1) * phase_length
          row = relay_row(leg_end, previous_end, times, cums).merge('swimmer' => key).compact
          previous_end = leg_end
          row
        end
      end

      # => [[length, cumulative, delta], ...] in hundredths (nil when unknown), with the derivable values filled in.
      def cumulatives(laps)
        previous = 0
        laps.map do |length, lap|
          cum, delta = derive(Tokens.timing_hundredths(lap.timing), Tokens.timing_hundredths(lap.delta), previous)
          previous = cum
          [length, cum, delta]
        end
      end

      # Fills a missing cumulative (previous + delta) or delta (cumulative - previous) when the previous cumulative
      # is known. => [cumulative, delta]
      def derive(cum, delta, previous)
        return [cum, delta] unless previous

        cum ||= previous + delta if delta
        delta ||= cum - previous if cum && cum > previous
        [cum, delta]
      end

      def relay_row(leg_end, previous_end, times, cums)
        delta = leg_delta(leg_end, previous_end, times, cums)
        { 'distance' => "#{leg_end}m", 'timing' => format_hundredths(cums[leg_end]), 'delta' => format_hundredths(delta) || '' }
      end

      # The leg time: the difference of the cumulatives at both ends of the leg, else the delta of the lap ending the
      # leg when that lap starts where the leg starts (a delta runs from the previous printed lap: a "100 m" split of a
      # 4x50 relay printed without its 50 m one covers two legs, so it is no leg time).
      def leg_delta(leg_end, previous_end, times, cums)
        span = difference(cums[previous_end], cums[leg_end])
        return span if span

        index = times.index { |length, *| length == leg_end }
        return unless index

        lap_start = index.zero? ? 0 : times[index - 1].first
        times[index].last if lap_start == previous_end
      end

      def difference(start, finish)
        finish - start if start && finish && finish > start
      end

      # "4'43.38" / "34.18" from hundredths (nil for nil).
      def format_hundredths(value)
        return unless value

        minutes, rest = value.divmod(6000)
        seconds, hundredths = rest.divmod(100)
        if minutes.zero?
          format('%<s>02d.%<h>02d', s: seconds, h: hundredths)
        else
          format("%<m>d'%<s>02d.%<h>02d", m: minutes, s: seconds, h: hundredths)
        end
      end
    end
  end
end

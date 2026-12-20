# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::FiftySplits
    #
    # 0.20.41 (Steve's ruling of 2026-12-20). Some meetings take their splits every 50 m only, also in a 25 m pool (the
    # timing plates on one side: the Emilia-Romagna 2025 regionals); the longer swims already get 50 m laps (Laps
    # #respace!: a 100 m printing one split gets it at 50 m). A 50 m swim of such a meeting has no split (its 50 m time
    # is the final), so a value printed on it is not a lap (Emilia 2025: 9 rows of 50 m butterfly, each a little faster
    # than the final, which ranks and points follow; the DBMEETING PDFs: the rank points "10,00", "8,00", ... printed
    # between the time and the score, read into the lap band): it is dropped from the laps and named in a
    # :lap_not_a_split warning. Measured on the PDFs of seasons 182-262 (0.20.41): 319 values dropped in 7 PDFs, none
    # plausible as a 25 m split.
    #
    # The evidence comes from the document itself: at least MIN_EVIDENCE individual 100 m results holding laps, every
    # one of them exactly one lap at 50 m. Without it (no 100 m event, a 100 m swim printing its splits every 25 m, too
    # few rows) nothing changes. Relays are never touched. In practice the evidence holds in most PDFs of every profile
    # (no PDF on disk prints more than one split on a 100 m swim, 0.20.41): what decides is a value on a 50 m swim, so
    # a new profile whose 50 m swims print real 25 m splits while its 100 m swims print only the 50 m one would lose
    # them (none among the 387 PDFs read).
    #
    # The row flags sit far down the LT4 warnings and the report's flagged rows (both cut): one document flag
    # (:fifty_splits), put first, sums the rows, their pages and the values up (final review of 0.20.41).
    #
    module FiftySplits
      MIN_EVIDENCE = 5
      FLAG = :lap_not_a_split
      SUMMARY = :fifty_splits
      SUMMARY_VALUES = 12

      module_function

      # +events+: the Records::Event list of the document; => +events+, the 50 m results settled in place. +flags+: the
      # document flags, the summary put first.
      def settle(events, flags: nil)
        return events unless fifty_meter_splits?(events)

        dropped = individual(events, '50').select { |result| Array(result.laps).any? }.map { |result| drop_laps(result) }
        flags&.unshift(summary(dropped)) if dropped.any?
        events
      end

      # True when at least MIN_EVIDENCE individual 100 m results hold laps, each exactly one at 50 m.
      def fifty_meter_splits?(events)
        lapped = individual(events, '100').select { |result| Array(result.laps).any? }
        lapped.size >= MIN_EVIDENCE && lapped.all? { |result| result.laps.size == 1 && result.laps.first.length.to_i == 50 }
      end

      def individual(events, length)
        events.reject(&:relay).select { |event| event.length.to_s == length }.flat_map(&:results)
      end

      # => [page, values printed]
      def drop_laps(result)
        times = result.laps.filter_map { |lap| lap.timing || lap.delta }.join(', ')
        result.laps = []
        result.flags = Array(result.flags) + [
          Records::Flag.new(code: FLAG, severity: :warn, page: result.page,
                            message: "value printed on a 50 m swim of a meeting with 50 m splits: #{times} (not a lap)")
        ]
        [result.page, times]
      end

      # One flag for the document: how many values, on which pages, which ones (the most frequent first).
      def summary(dropped)
        pages = dropped.filter_map(&:first).minmax.uniq.join('-')
        values = dropped.map(&:last).tally.sort_by { |value, count| [-count, value] }
        shown = values.first(SUMMARY_VALUES).map { |value, count| count > 1 ? "#{value} ×#{count}" : value }
        shown << "#{values.size - SUMMARY_VALUES} more" if values.size > SUMMARY_VALUES
        Records::Flag.new(code: SUMMARY, severity: :warn, page: nil,
                          message: "#{dropped.size} values printed on 50 m swims of a meeting with 50 m splits, not stored as laps " \
                                   "(pages #{pages}): #{shown.join(', ')}")
      end
    end
  end
end

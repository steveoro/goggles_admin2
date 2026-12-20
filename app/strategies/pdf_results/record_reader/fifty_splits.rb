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
    # few rows) nothing changes. Relays are never touched.
    #
    module FiftySplits
      MIN_EVIDENCE = 5
      FLAG = :lap_not_a_split

      module_function

      # +events+: the Records::Event list of the document; => +events+, the 50 m results settled in place.
      def settle(events)
        return events unless fifty_meter_splits?(events)

        individual(events, '50').each { |result| drop_laps(result) if Array(result.laps).any? }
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

      def drop_laps(result)
        times = result.laps.filter_map { |lap| lap.timing || lap.delta }.join(', ')
        result.laps = []
        result.flags = Array(result.flags) + [
          Records::Flag.new(code: FLAG, severity: :warn, page: nil,
                            message: "value printed on a 50 m swim of a meeting with 50 m splits: #{times} (not a lap)")
        ]
      end
    end
  end
end

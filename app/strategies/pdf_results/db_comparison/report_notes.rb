# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::ReportNotes
    #
    # The readable remarks of a Report: a meeting check that failed, the events whose ranks were not compared, the
    # events present on one side only, the paired relays without relay swimmers in the DB.
    #
    module ReportNotes
      module_function

      # +meeting+, +summary+: as in the Report; +individual+, +relays+: Pairing::Result.
      def call(meeting, summary, individual, relays)
        list = []
        list << mismatch(meeting) if meeting[:check] == 'mismatch'
        scopes = summary[:rank_scopes]
        list << ranks(scopes) if scopes.any?
        list.concat(one_sided_events(individual) + one_sided_events(relays))
        bare = relays.pairs.count { |pair| pair.db[:legs].empty? && pair.pdf[:legs].any? }
        list << "#{bare} paired relay(s) without relay swimmers in the DB: their members and leg times are only in the PDF" if bare.positive?
        list
      end

      def mismatch(meeting)
        "WARNING: the LT4 does not look like this meeting (LT4: FIN id #{meeting[:lt4_fin_id].inspect}, #{meeting[:lt4_date].inspect}; " \
          "DB: calendar #{meeting[:results_code].inspect}, #{meeting[:date].inspect})"
      end

      def ranks(scopes)
        "ranks not compared in #{scopes.size} event(s) whose printed ranks are not category ranks: " \
          "#{scopes.map { |event, scope| "#{event} (#{scope})" }.join(', ')}"
      end

      def one_sided_events(result)
        paired = result.pairs.to_set { |pair| pair.db[:event] }
        { 'PDF' => result.only_pdf, 'DB' => result.only_db }.filter_map do |side, entries|
          events = entries.pluck(:event).uniq.reject { |event| paired.include?(event) }
          "events only in the #{side} (no row of them paired): #{events.join(', ')}" if events.any?
        end
      end
    end
  end
end

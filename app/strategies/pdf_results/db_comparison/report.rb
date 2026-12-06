# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::Report
    #
    # The outcome of a comparison (plain data, symbol keys; #to_h is ready for JSON):
    #
    # - +meeting+: the DB meeting (+:id+, +:description+, +:date+, +:results_code+: the FIN event id of its calendar)
    #   and what the LT4 says (+:lt4_name+, +:lt4_date+, +:lt4_fin_id+ from 'meetingURL'), +:check+ ('ok' | 'mismatch'
    #   | 'unknown');
    # - +summary+: +:individual+ and +:relays+ ({ pdf:, db:, paired:, paired_by_time:, paired_by_name_prefix:,
    #   only_pdf:, only_db: }), +:fields+ and +:items+ (Tally#fields, Tally#details), +:rank_scopes+ ({ "50SL F" =>
    #   'event' }: the events whose ranks were not compared);
    # - +differences+: Tally#differences;
    # - +only_in_pdf+ / +only_in_db+: one row each ({ type:, event:, gender:, category:, name: / relay_name:, year:,
    #   team:, time:, rank:, dsq:; +swimmer_key:+ (the LT4 key) on the PDF side of an individual result, mir_id: /
    #   mrr_id:, program_id: and session_order: on the DB side });
    # - +notes+: readable remarks (ReportNotes);
    # - +pairs+: one entry per paired row, with the DB id it is paired with, how, and the fields that differ
    #   (ReportPairs; read by DataFix::CorrectionGate; the last key, so that the older keys keep their order).
    #
    Report = Data.define(:meeting, :summary, :differences, :only_in_pdf, :only_in_db, :notes, :pairs) do
      # Builds the report of one comparison.
      # +parts+: { meeting: (DbRows#meeting), lt4:, pdf: PdfRows, individual: / relays: Pairing::Result, tally: Tally }
      def self.build(**parts)
        individual = parts[:individual]
        relays = parts[:relays]
        meeting = meeting_check(parts[:meeting], parts[:lt4])
        summary = summary(parts[:pdf], individual, relays, parts[:tally])
        differences = parts[:tally].differences
        new(meeting:, summary:, differences:, only_in_pdf: rows(individual.only_pdf + relays.only_pdf),
            only_in_db: rows(individual.only_db + relays.only_db), notes: ReportNotes.call(meeting, summary, individual, relays),
            pairs: ReportPairs.call(individual.pairs + relays.pairs, differences))
      end

      def self.rows(entries) = entries.map { |entry| row(entry) }

      def self.summary(pdf, individual, relays, tally)
        { individual: counts(pdf.individuals, individual), relays: counts(pdf.relays, relays), fields: tally.fields, items: tally.details,
          rank_scopes: pdf.rank_scopes }
      end

      def self.counts(pdf_entries, result)
        pairs = result.pairs
        {
          pdf: pdf_entries.size, db: pairs.size + result.only_db.size, paired: pairs.size,
          paired_by_time: pairs.count { |pair| pair.by == :time }, paired_by_name_prefix: pairs.count { |pair| pair.name_match == :prefix },
          only_pdf: result.only_pdf.size, only_db: result.only_db.size
        }
      end

      def self.meeting_check(meeting, lt4)
        fin_id = lt4['meetingURL'].to_s[%r{risultati/(\d+)}, 1]
        lt4_date = lt4['dates'].to_s[0, 10].presence
        checks = [(fin_id == meeting[:results_code].to_s if fin_id && meeting[:results_code]), (lt4_date == meeting[:date] if lt4_date)].compact
        check = if checks.empty? then 'unknown'
                else checks.all? ? 'ok' : 'mismatch'
                end
        meeting.merge(lt4_name: lt4['meetingName'], lt4_date:, lt4_fin_id: fin_id, check:)
      end

      def self.row(entry)
        relay = entry[:relay]
        head = { type: relay ? 'relay' : 'individual', event: entry[:event], gender: entry[:gender], category: entry[:category] }
        who = relay ? { relay_name: entry[:relay_name] || entry[:relay_code] } : { name: entry[:name], year: entry[:year] }
        outcome = { team: entry[:team], time: Lt4Writer::Laps.format_hundredths(entry[:time]), rank: entry[:rank], dsq: entry[:dsq],
                    out_of_race: (true if entry[:out_of_race]) }
        head.merge(who, outcome, db_ids(entry), swimmer_key: entry[:swimmer_key]).compact
      end

      def self.db_ids(entry)
        return {} unless entry[:side] == :db

        { (entry[:relay] ? :mrr_id : :mir_id) => entry[:id], program_id: entry[:program_id], session_order: entry[:session_order] }
      end

      private_class_method :summary, :counts, :meeting_check, :row, :db_ids
    end
  end
end

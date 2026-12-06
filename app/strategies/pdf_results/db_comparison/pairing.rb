# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::Pairing
    #
    # Pairs PDF entries with DB entries of the same event code, one to one (a row is never used twice):
    #
    # 1. identity: every (PDF, DB) couple the +scorer+ accepts gets a score (a scorer returns nil, or
    #    <tt>[score, name_match]</tt>); couples are taken best score first (ties: document order, then DB id), skipping
    #    any couple whose PDF or DB row is already taken. Rows without a time pair here as any other.
    # 2. time: among the rows left, a PDF row and a DB row with the same final time pair when that time is unique on
    #    both sides of the event and their genders (when both are known) agree. Such a pair is flagged
    #    <tt>by: :time</tt> so that the report shows both identities.
    #
    # Returns a Result: +pairs+ (Pair: +pdf+, +db+, +by+ (:identity | :time), +name_match+ (:exact | :prefix | nil)),
    # +only_pdf+, +only_db+ (entries, in their original order).
    #
    class Pairing
      Pair = Data.define(:pdf, :db, :by, :name_match)
      Result = Data.define(:pairs, :only_pdf, :only_db)

      def self.call(pdf_entries, db_entries, scorer)
        new(scorer).call(pdf_entries, db_entries)
      end

      def initialize(scorer)
        @scorer = scorer
      end

      def call(pdf_entries, db_entries)
        pdf_by_event = pdf_entries.group_by { |entry| entry[:event] }
        db_by_event = db_entries.group_by { |entry| entry[:event] }
        pairs = (pdf_by_event.keys | db_by_event.keys).flat_map do |event|
          pair_event(pdf_by_event.fetch(event, []), db_by_event.fetch(event, []))
        end
        Result.new(pairs:, only_pdf: left_over(pdf_entries, pairs), only_db: left_over(db_entries, pairs))
      end

      private

      # The +entries+ that no pair of +pairs+ uses.
      def left_over(entries, pairs)
        used = pairs.to_set { |pair| pair.pdf[:uid] } | pairs.to_set { |pair| pair.db[:uid] }
        entries.reject { |entry| used.include?(entry[:uid]) }
      end

      def pair_event(pdf_rows, db_rows)
        pairs = by_identity(pdf_rows, db_rows)
        pairs + by_time(left_over(pdf_rows, pairs), left_over(db_rows, pairs))
      end

      def by_identity(pdf_rows, db_rows)
        candidates = []
        pdf_rows.each_with_index do |pdf, pdf_idx|
          db_rows.each_with_index do |db, db_idx|
            score, name_match = @scorer.call(pdf, db)
            candidates << [-score, pdf_idx, db_idx, name_match] if score
          end
        end
        assign(candidates.sort_by { |neg_score, pdf_idx, db_idx, _| [neg_score, pdf_idx, db_idx] }, pdf_rows, db_rows)
      end

      def assign(candidates, pdf_rows, db_rows)
        used_pdf = Set.new
        used_db = Set.new
        candidates.filter_map do |_score, pdf_idx, db_idx, name_match|
          next if used_pdf.include?(pdf_idx) || used_db.include?(db_idx)

          used_pdf << pdf_idx
          used_db << db_idx
          Pair.new(pdf: pdf_rows[pdf_idx], db: db_rows[db_idx], by: :identity, name_match:)
        end
      end

      def by_time(pdf_rows, db_rows)
        db_times = unique_times(db_rows)
        unique_times(pdf_rows).filter_map do |time, pdf|
          db = db_times[time]
          Pair.new(pdf:, db:, by: :time, name_match: nil) if db && genders_agree?(pdf, db)
        end
      end

      # { time => row } of the rows whose time no other row of +rows+ has.
      def unique_times(rows)
        rows.select { |row| row[:time] }.group_by { |row| row[:time] }.filter_map { |time, list| [time, list.first] if list.one? }.to_h
      end

      def genders_agree?(pdf, db)
        pdf[:gender].nil? || db[:gender].nil? || pdf[:gender] == db[:gender]
      end
    end
  end
end

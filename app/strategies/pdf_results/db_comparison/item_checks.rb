# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::ItemChecks
    #
    # The per-item comparisons of a pair, summarised as one difference per result (with the differing items in
    # +:details+) and counted per item in Tally#details:
    #
    # - laps (individual results): the cumulative time at each distance shorter than the event (the LT4 leaves the
    #   final distance out; a DB lap at the full distance is ignored); a lap on one side only is :only_pdf / :only_db;
    # - relay_swimmers: who swam each leg (relay order = position of the LT4 leg row), by name (Names.match) and
    #   year; a member on one side only is :only_pdf / :only_db;
    # - relay_legs: the leg time of each order present on both sides (the LT4 'delta' against the MRS time); a leg
    #   time the PDF does not print is not compared, one the DB lacks is :only_pdf.
    #
    class ItemChecks
      def initialize(tally)
        @tally = tally
      end

      def call(pair, context)
        if pair.db[:relay]
          relay_swimmers(pair, context)
          relay_legs(pair, context)
        else
          laps(pair, context)
        end
      end

      private

      def laps(pair, context)
        pdf_laps = intermediate(pair.pdf[:laps], pair.db[:event])
        db_laps = intermediate(pair.db[:laps], pair.db[:event])
        return @tally.skip(:laps) if pdf_laps.empty? && db_laps.empty?

        issues = (pdf_laps.keys | db_laps.keys).sort.filter_map { |length| lap_issue(length, pdf_laps[length], db_laps[length]) }
        @tally.compare_items(:laps, context, issues, pdf: pdf_laps.size, db: db_laps.size, hint: laps_hint(pdf_laps, db_laps))
      end

      # The laps of +laps+ shorter than the distance of +event+ (every lap when the distance is unknown).
      def intermediate(laps, event)
        total = event.to_s[/\A\d+/].to_i
        total.positive? ? laps.select { |length, _| length < total } : laps
      end

      def laps_hint(pdf_laps, db_laps)
        return 'the DB has no laps for this result' if db_laps.empty?

        'the PDF prints no laps for this result' if pdf_laps.empty?
      end

      def lap_issue(length, pdf_cum, db_lap)
        outcome = item_outcome(pdf_cum, db_lap && db_lap[:cum], present: [!pdf_cum.nil?, !db_lap.nil?])
        @tally.item(:laps, outcome)
        return if outcome == :equal

        { distance: length, pdf: time(pdf_cum), db: time(db_lap&.dig(:cum)), lap_id: db_lap&.dig(:id) }.compact
      end

      def relay_swimmers(pair, context)
        pdf_legs = pair.pdf[:legs]
        db_legs = pair.db[:legs]
        return @tally.skip(:relay_swimmers) if pdf_legs.empty? && db_legs.empty?

        orders = (pdf_legs.pluck(:order) | db_legs.pluck(:order)).sort
        issues = orders.filter_map { |order| member_issue(order, leg_at(pdf_legs, order), leg_at(db_legs, order)) }
        @tally.compare_items(:relay_swimmers, context, issues, pdf: pdf_legs.size, db: db_legs.size, hint: members_hint(pdf_legs, db_legs, issues))
      end

      def member_issue(order, pdf_leg, db_leg)
        outcome = if pdf_leg && db_leg then same_swimmer?(pdf_leg, db_leg) ? :equal : :different
                  else pdf_leg ? :only_pdf : :only_db
                  end
        @tally.item(:relay_swimmers, outcome)
        return if outcome == :equal

        { order:, pdf: member(pdf_leg), db: member(db_leg), mrs_id: db_leg&.dig(:id) }.compact
      end

      def members_hint(pdf_legs, db_legs, issues)
        return if issues.empty?
        return 'the DB has no relay swimmers for this relay' if db_legs.empty?

        'the same swimmers in another order' if pdf_legs.size == db_legs.size && pdf_legs.all? { |leg| db_legs.any? { |other| same_swimmer?(leg, other) } }
      end

      def relay_legs(pair, context)
        legs = pair.pdf[:legs].filter_map { |pdf_leg| (db_leg = leg_at(pair.db[:legs], pdf_leg[:order])) && [pdf_leg, db_leg] }
        legs = legs.select { |pdf_leg, _db_leg| pdf_leg[:delta] }
        return @tally.skip(:relay_legs) if legs.empty?

        issues = legs.filter_map { |pdf_leg, db_leg| leg_issue(pdf_leg, db_leg) }
        @tally.compare_items(:relay_legs, context, issues, pdf: legs.size, db: legs.count { |_pdf_leg, db_leg| db_leg[:delta] })
      end

      def leg_issue(pdf_leg, db_leg)
        outcome = item_outcome(pdf_leg[:delta], db_leg[:delta], present: [true, !db_leg[:delta].nil?])
        @tally.item(:relay_legs, outcome)
        return if outcome == :equal

        { order: pdf_leg[:order], swimmer: member(db_leg), pdf: time(pdf_leg[:delta]), db: time(db_leg[:delta]), mrs_id: db_leg[:id] }.compact
      end

      # :equal | :different | :only_pdf | :only_db (+present+: [on the PDF side, on the DB side]).
      def item_outcome(pdf_value, db_value, present:)
        on_pdf, on_db = present
        return on_pdf ? :only_pdf : :only_db unless on_pdf && on_db

        pdf_value == db_value ? :equal : :different
      end

      def same_swimmer?(pdf_leg, db_leg)
        return false unless Names.match(pdf_leg[:name], db_leg[:names])

        pdf_leg[:year].nil? || db_leg[:year].nil? || pdf_leg[:year] == db_leg[:year]
      end

      def leg_at(legs, order) = legs.find { |leg| leg[:order] == order }

      def member(leg) = leg && "#{leg[:name]} #{leg[:year]}".strip

      def time(hundredths) = Lt4Writer::Laps.format_hundredths(hundredths)
    end
  end
end

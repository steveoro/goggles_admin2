# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::Checks
    #
    # Compares the fields of one pair (Pairing::Pair) into the Tally:
    #
    # - identity: a pair made by time is a difference (both identities shown);
    # - category: the PDF row's code against the DB program's category code (not compared without a PDF category);
    # - gender: the PDF row's gender against the DB program's gender (not compared when the PDF prints none);
    # - rank: not compared in an event marked "ranks": "heat" | "event" (the PDF printed no category ranks there);
    #   else the PDF ranking against the DB rank, a missing rank counting as 0 on both sides;
    # - timing, disqualified, out_of_race: always compared (no time = nil; the PDF side as Data-Fix stores it: a
    #   no-show is not disqualified, so a no-show stored as disqualified by an older import is a difference the
    #   re-import corrects);
    # - dsq_notes: only when the PDF row has a note (a DSQ label, or the marker of a no-show such as "NP"), as a 'note'
    #   when the DB has none or another one;
    # - standard_points: only when both sides have some (0.01 tolerance);
    # - team: TeamMap#verdict; an unverified team is a 'note';
    # - laps / relay members and legs: ItemChecks.
    #
    # Known conventions get a +:hint+ (they stay differences: the PDF is the source of truth).
    #
    class Checks
      UNRANKED = 'the PDF prints no rank for this row (%<why>s); the DB ranks it'
      TEAM_UNVERIFIED = 'team named otherwise in the DB and no other swimmer of this PDF team to confirm it'

      def initialize(tally, team_map)
        @tally = tally
        @team_map = team_map
        @items = ItemChecks.new(tally)
      end

      def call(pair)
        context = self.class.context(pair)
        pdf = pair.pdf
        db = pair.db
        identity(pair, context)
        optional(:category, context, pdf[:category], db[:category])
        optional(:gender, context, pdf[:gender], db[:gender])
        rank(pdf, db, context)
        outcome(pdf, db, context)
        team(pair, context)
        @items.call(pair, context)
      end

      # The description of a pair shared by its differences.
      def self.context(pair)
        pdf = pair.pdf
        db = pair.db
        relay = db[:relay]
        head = { type: relay ? 'relay' : 'individual', event: db[:event], gender: db[:gender], category_pdf: pdf[:category],
                 category_db: db[:category] }
        who = relay ? { relay_name: pdf[:relay_name], team: pdf[:team] } : { name: pdf[:name], year: pdf[:year] || db[:year], team: pdf[:team] }
        ids = relay ? { mrr_id: db[:id] } : { mir_id: db[:id] }
        head.merge(who, ids, paired_by: (pair.by.to_s if pair.by == :time))
      end

      private

      def identity(pair, context)
        equal = pair.by == :identity
        pdf = pair.pdf
        db = pair.db
        @tally.compare(:identity, context, equal:, pdf: label(pdf), db: label(db),
                                           hint: ('paired by final time: the names (or years) do not match' unless equal))
      end

      def label(entry)
        entry[:relay] ? (entry[:team] || entry[:relay_name]).to_s : "#{entry[:name]} #{entry[:year]}".strip
      end

      def optional(field, context, pdf_value, db_value)
        return @tally.skip(field) if pdf_value.nil?

        @tally.compare(field, context, pdf: pdf_value, db: db_value)
      end

      def rank(pdf, db, context)
        return @tally.skip(:rank) if pdf[:ranks]

        pdf_rank = pdf[:rank] || 0
        db_rank = db[:rank] || 0
        @tally.compare(:rank, context, pdf: pdf[:rank], db: db_rank, equal: pdf_rank == db_rank, hint: rank_hint(pdf, pdf_rank, db_rank))
      end

      def rank_hint(pdf, pdf_rank, db_rank)
        return unless pdf_rank.zero? && db_rank.positive?

        format(UNRANKED, why: if pdf[:dsq] then 'DSQ'
                              elsif pdf[:time].nil? then 'no time'
                              elsif pdf[:out_of_race] then 'out of race'
                              else 'blank rank'
                              end)
      end

      def outcome(pdf, db, context)
        @tally.compare(:timing, context, pdf: format_time(pdf[:time]), db: format_time(db[:time]))
        @tally.compare(:disqualified, context, pdf: pdf[:dsq], db: db[:dsq])
        @tally.compare(:out_of_race, context, pdf: pdf[:out_of_race], db: db[:out_of_race])
        notes(pdf, db, context)
        points(pdf, db, context)
      end

      def notes(pdf, db, context)
        return @tally.skip(:dsq_notes) unless pdf[:notes]

        @tally.compare(:dsq_notes, context, pdf: pdf[:notes], db: db[:notes], equal: Names.norm(pdf[:notes]) == Names.norm(db[:notes]),
                                            kind: 'note')
      end

      def points(pdf, db, context)
        return @tally.skip(:standard_points) unless pdf[:points] && db[:points]

        @tally.compare(:standard_points, context, pdf: pdf[:points], db: db[:points], equal: (pdf[:points] - db[:points]).abs < 0.01)
      end

      def team(pair, context)
        return @tally.skip(:team) unless pair.pdf[:team]

        verdict = @team_map.verdict(pair.pdf[:team], pair.db, own_vote: pair.by == :identity && !pair.db[:relay])
        @tally.compare(:team, context, pdf: pair.pdf[:team], db: pair.db[:team], equal: verdict == :equal,
                                       kind: verdict == :unverified ? 'note' : 'difference',
                                       hint: (TEAM_UNVERIFIED if verdict == :unverified), db_team_id: pair.db[:team_id])
      end

      def format_time(hundredths) = Lt4Writer::Laps.format_hundredths(hundredths)
    end
  end
end

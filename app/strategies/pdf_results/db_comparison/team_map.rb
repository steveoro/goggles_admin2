# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::TeamMap
    #
    # Which DB team each PDF team name stands for, learnt from the individual results paired by identity: every such
    # pair is one vote "PDF team name => DB team id". A PDF and a DB team name rarely differ in more than their
    # casing, but Data-Fix may have bound a printed team to an existing team named otherwise.
    #
    # #verdict tells whether a paired row is filed under the right team:
    # - :equal when the names match (Names.team_match?), or when the other rows of the same PDF team are filed, by a
    #   strict majority, under the same DB team (the row's own vote left out);
    # - :different when that majority is another DB team;
    # - :unverified when the names differ and no other row of the PDF team confirms or contradicts the DB team.
    #
    class TeamMap
      # +pairs+: Pairing::Pair list of individual results.
      def initialize(pairs)
        @votes = Hash.new { |hash, key| hash[key] = Hash.new(0) }
        pairs.each do |pair|
          next unless pair.by == :identity && pair.pdf[:team] && pair.db[:team_id]

          @votes[Names.norm(pair.pdf[:team])][pair.db[:team_id]] += 1
        end
      end

      # The DB team id most rows of +pdf_team+ are filed under (nil without a strict majority).
      def team_id_for(pdf_team)
        majority(@votes.fetch(Names.norm(pdf_team), {}))
      end

      # :equal | :different | :unverified (see the class notes). +own_vote+: the row voted (an identity pair).
      def verdict(pdf_team, db_entry, own_vote:)
        return :equal if Names.team_match?(pdf_team, db_entry[:team_names])

        votes = @votes.fetch(Names.norm(pdf_team), {}).dup
        votes[db_entry[:team_id]] -= 1 if own_vote && votes[db_entry[:team_id]].to_i.positive?
        votes = votes.select { |_id, count| count.positive? }
        return :unverified if votes.empty?

        team_id = majority(votes)
        return :equal if team_id == db_entry[:team_id]

        team_id ? :different : :unverified
      end

      private

      def majority(votes)
        return if votes.empty?

        team_id, count = votes.max_by { |_id, total| total }
        team_id if count * 2 > votes.values.sum
      end
    end
  end
end

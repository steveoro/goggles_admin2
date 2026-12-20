# frozen_string_literal: true

module DataFix
  module Verdicts
    #
    # = DataFix::Verdicts::Phase2 (teams)
    #
    # Review: any team per DataFix::ReviewRules.team_needs_review?; more than 25% new teams.
    # Blocked: (F5, 0.20.36) a team printed two ways that needs the operator's answer (DataFix::TeamAliases#twin_pairs).
    # Confidently-new teams are listed in +new_entities['teams']+; an alias key (one team with another key) is not a
    # new team.
    #
    class Phase2 < Base
      PHASE = 2

      protected

      def check
        teams = Array(data['teams'])
        check_team_twins(teams)
        review_rows = teams.select { |team| DataFix::ReviewRules.team_needs_review?(team) }
        review!(:teams_review, count: review_rows.size, details: review_rows.pluck('key'))
        review!(:too_many_new_teams) if DataFix::ReviewRules.too_many_new_teams?(teams)
        count_teams(teams, review_rows)
      end

      private

      # The counts and the new teams; (F5, 0.20.36) an alias key is one team with another key, not a new team.
      def count_teams(teams, review_rows) # rubocop:disable Metrics/AbcSize
        aliases = DataFix::TeamAliases.aliases(teams)
        new_rows = teams.select { |team| team['team_id'].blank? && !aliases.key?(team['key']) }
        counts.merge!('teams' => teams.size, 'matched' => teams.count { |team| team['team_id'].present? }, 'new' => new_rows.size,
                      'review' => review_rows.size, 'confirmed' => teams.count { |team| DataFix::ReviewRules.confirmed?(team) },
                      'team_scores' => Array(data['team_scores']).size)
        counts['aliases'] = aliases.size if aliases.any?
        new_entities['teams'] = new_rows.select { |team| DataFix::ReviewRules.confidently_new_team?(team) }
                                        .map { |team| DataFix::ReviewRules.new_team_entry(team) }
      end

      # (F5, 0.20.36) a team printed two ways that needs the operator's answer
      def check_team_twins(teams)
        twins = DataFix::TeamAliases.twin_pairs(teams).map { |team_a, team_b| "#{team_a['key']} + #{team_b['key']}" }
        blocked!(:team_twins, count: twins.size, details: twins)
      end
    end
  end
end

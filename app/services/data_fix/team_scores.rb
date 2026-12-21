# frozen_string_literal: true

module DataFix
  #
  # = DataFix::TeamScores
  #
  # (0.20.49) The team scores of Step 2 (Phase 2 'team_scores') as the commit stores them: one score per team, the first
  # one (Import::Committers::Main#commit_team_scores). A team is its Phase 2 team id, else its key, an alias key taking
  # the team of its canonical key (DataFix::TeamAliases.aliases of the raw Phase 2 entries, as the commit derives
  # them; the page's in-memory 'same_team_as' too): a team printed two ways, or two keys bound to one DB team, is one
  # team. A score whose key has no Phase 2 entry is kept as it is (the commit skips it).
  # Read by the Step 2 card and the commit summary.
  #
  class TeamScores
    # One score: its Phase 2 team (nil when missing) and the key of the first score of the same team (nil when kept).
    Row = Data.define(:score, :team, :same_as) do
      def kept? = same_as.nil?
    end

    def initialize(team_scores, teams)
      @team_scores = Array(team_scores)
      @teams_by_key = Array(teams).index_by { |team| team['key'] }
      @aliases = DataFix::TeamAliases.aliases(Array(teams))
    end

    def rows
      @rows ||= begin
        first_by_team = {}
        @team_scores.map do |score|
          team = team_of(score['team_key'])
          identity = identity_of(team)
          first = identity && first_by_team[identity]
          first_by_team[identity] ||= score if identity
          Row.new(score:, team:, same_as: first&.dig('team_key'))
        end
      end
    end

    # Scores printed.
    delegate :size, to: :@team_scores

    # Scores the commit stores.
    def kept_count = rows.count(&:kept?)

    private

    def team_of(key)
      team = @teams_by_key[key]
      canonical = @aliases[key] || team&.dig('same_team_as')
      canonical.present? ? @teams_by_key.fetch(canonical, team) : team
    end

    def identity_of(team)
      return unless team

      team['team_id'].to_i.positive? ? [:id, team['team_id'].to_i] : [:key, team['key']]
    end
  end
end

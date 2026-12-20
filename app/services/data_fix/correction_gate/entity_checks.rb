# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::EntityChecks
    #
    # The checks of the entities a commit creates or moves before the results, read from the Phase 2-3 files the way
    # the Phase 6 committers decide (Import::Committers::Team, TeamAffiliation, Swimmer, Badge; nothing is run):
    #
    # - 'new_teams': a Phase 2 team without 'team_id' is created; an affiliation without 'team_affiliation_id' is
    #   created unless its team already has one for the season;
    # - 'badge_moves': every badge team change of DataFix::BadgeTeamChange (an old badge moved to the import's team,
    #   or a new badge created next to a badge of another team);
    # - 'new_swimmers': a Phase 3 swimmer without 'swimmer_id' is created, and so is a badge without 'badge_id' unless
    #   the swimmer already has one for the team and season (or it is a badge team change: 'badge_moves'); both only
    #   for swimmers whose every staged row is a row only in the PDF (a created individual result matched by
    #   CreateMatch, or a created relay leg).
    #
    class EntityChecks
      # +allowed_keys+: the swimmer keys of the staged rows only in the PDF (see CorrectionGate#allowed_swimmer_keys);
      # +staged_keys+: the swimmer keys of every staged individual row and relay leg.
      def initialize(pipeline:, allowed_keys:, staged_keys:)
        @pipeline = pipeline
        @allowed = allowed_keys.to_set
        @staged = staged_keys.to_set
      end

      def call
        [Problem.check('new_teams', new_teams + new_affiliations), Problem.check('badge_moves', badge_moves),
         Problem.check('new_swimmers', new_swimmers + new_badges)]
      end

      # { new_teams:, new_affiliations:, new_swimmers:, new_badges:, badge_team_changes: } counts.
      def counts
        { 'new_teams' => new_teams.size, 'new_affiliations' => new_affiliations.size, 'new_swimmers' => swimmer_rows.size,
          'new_badges' => badge_rows.size, 'badge_team_changes' => badge_moves.size }
      end

      private

      def phase2 = @pipeline.phase_data(2)

      def phase3 = @pipeline.phase_data(3)

      # (F5, 0.20.36: a key that is one team with another key creates nothing, DataFix::TeamAliases)
      def team_aliases = @team_aliases ||= DataFix::TeamAliases.aliases(phase2['teams'])

      def new_teams
        @new_teams ||= Array(phase2['teams']).reject { |team| team['team_id'].to_i.positive? || team_aliases.key?(team['key']) }
                                             .map { |team| Problem.row(:new_team, staged: { team_key: team['key'] }, detail: team['name']) }
      end

      def new_affiliations
        @new_affiliations ||= Array(phase2['team_affiliations']).filter_map do |row|
          next if row['team_affiliation_id'].to_i.positive? || team_aliases.key?(row['team_key']) || existing_affiliation?(row)

          Problem.row(:new_affiliation, staged: { team_key: row['team_key'] }, detail: row['season_id'].to_s)
        end
      end

      def existing_affiliation?(row)
        row['team_id'].to_i.positive? && GogglesDb::TeamAffiliation.unscoped.exists?(team_id: row['team_id'].to_i, season_id: season_id(row))
      end

      def badge_moves
        @badge_moves ||= detections.values.grep(Hash).map do |detection|
          problem = detection['action'] == 'move' ? :badge_team_move : :badge_team_create
          Problem.row(problem, staged: { swimmer_key: detection['swimmer_key'] },
                               detail: "#{detection['from_team_id']} → #{detection['to_team_id'] || detection['team_key']}")
        end
      end

      def swimmer_rows
        @swimmer_rows ||= Array(phase3['swimmers']).reject { |swimmer| swimmer['swimmer_id'].to_i.positive? }
      end

      def badge_rows
        @badge_rows ||= Array(phase3['badges']).reject { |badge| badge['badge_id'].present? || existing_badge?(badge) }
      end

      def new_swimmers
        swimmer_rows.filter_map { |swimmer| outside_pdf_only(:new_swimmer, swimmer['key']) }
      end

      def new_badges
        badge_rows.filter_map { |badge| outside_pdf_only(:new_badge, badge['swimmer_key'], badge['team_key']) }
      end

      # A problem row unless +key+ is a swimmer whose staged rows are all only in the PDF ('<problem>_unstaged' when
      # no staged row names the swimmer at all).
      def outside_pdf_only(problem, key, team_key = nil)
        return if @allowed.include?(key)

        Problem.row(@staged.include?(key) ? problem : :"#{problem}_unstaged", staged: { swimmer_key: key, team_key: })
      end

      # (a badge of a badge team change, moved or created next to the old one, is listed by 'badge_moves')
      def existing_badge?(badge)
        return true if detections.key?(DataFix::BadgeTeamChange.key_for(badge))
        return false unless badge['swimmer_id'].to_i.positive? && badge['team_id'].to_i.positive?

        GogglesDb::Badge.unscoped.exists?(season_id: season_id(badge), swimmer_id: badge['swimmer_id'].to_i, team_id: badge['team_id'].to_i)
      end

      def detections
        @detections ||= DataFix::BadgeTeamChange.for_pipeline(@pipeline)
      end

      def season_id(row)
        [row['season_id'], phase3['season_id'], @pipeline.phase_data(1)['season_id']].map(&:to_i).find(&:positive?)
      end
    end
  end
end

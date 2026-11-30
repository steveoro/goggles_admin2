# frozen_string_literal: true

module Maintenance
  #
  # = Maintenance::BadgeReferences
  #
  # The one rule saying whether a badge can be deleted (used by the 'badges.duplicate.*' health checks, by the
  # 'badge.delete' operation and by the guard of its DELETE). A badge is deletable when:
  # 1. no row of TABLES (every table with a badge_id column, see db/structure.sql) points to it;
  # 2. no Data-Fix staging row (STAGING_TABLES) points to it: an import in progress is about to use it (local only);
  # 3. no GoggleCup of the badge's team enlists its swimmer (goggle_cups.swimmers_ids) for a championship year whose
  #    MASFIN season (GogglesDb::GogglesCup::BadgeProvisioner.target_season) is the badge's season: the provisioner
  #    would create the badge again at the next cup save. No table links a cup to a badge row: this is the only tie.
  #
  # Raw SQL counts throughout (swimmer_season_scores has no model); every id is cast to Integer.
  #
  # == Usage
  #   Maintenance::BadgeReferences.counts([12, 34])     # => { 12 => { 'meeting_entries' => 2 } } (non-zero only)
  #   Maintenance::BadgeReferences.cups_for(badge)      # => [GogglesDb::GoggleCup] enlisting the badge's swimmer
  #   Maintenance::BadgeReferences.deletable_ids(badges) # => [34]
  #   Maintenance::BadgeReferences.guard_sql(badge)     # => ["  AND NOT EXISTS (SELECT 1 FROM ...)", ...]
  #
  module BadgeReferences
    # Every table with a badge_id column (spec/services/maintenance/badge_references_spec.rb compares the list with
    # db/structure.sql).
    TABLES = %w[
      meeting_individual_results meeting_relay_swimmers meeting_entries meeting_reservations
      meeting_event_reservations meeting_relay_reservations badge_payments swimmer_season_scores
    ].freeze

    # The Data-Fix staging tables with a badge_id column (local only: never part of the SQL guard).
    STAGING_TABLES = %w[data_import_meeting_individual_results data_import_meeting_relay_swimmers].freeze

    # Ids per grouped query.
    SLICE_SIZE = 1000

    module_function

    # { badge_id => { table => count } } for the given ids, non-zero counts only (TABLES first, then STAGING_TABLES:
    # a staging table is told apart with STAGING_TABLES.include?(table)). One grouped query per table.
    def counts(badge_ids)
      ids = Array(badge_ids).map(&:to_i).select(&:positive?).uniq
      return {} if ids.empty?

      (TABLES + STAGING_TABLES).each_with_object({}) do |table, result|
        ids.each_slice(SLICE_SIZE) do |slice|
          grouped_counts(table, slice).each { |badge_id, count| (result[badge_id] ||= {})[table] = count }
        end
      end
    end

    # [[badge_id, count], ...] of +table+ for the given Integer ids (positive counts only).
    def grouped_counts(table, ids)
      sql = "SELECT badge_id, COUNT(*) FROM #{connection.quote_table_name(table)} WHERE badge_id IN (#{ids.join(',')}) GROUP BY badge_id"
      connection.select_rows(sql).map { |badge_id, count| [badge_id.to_i, count.to_i] }.select { |_id, count| count.positive? }
    end

    # The GoggleCups of the badge's team enlisting its swimmer for a championship year whose MASFIN season is the
    # badge's season (by id). +seasons+: optional cache { year => target season id } shared across calls.
    def cups_for(badge, seasons: {})
      years = cup_years(badge, seasons:)
      return [] if years.empty?

      GogglesDb::GoggleCup.where(team_id: badge.team_id, season_year: years).involving_swimmer(badge.swimmer_id).order(:id).to_a
    end

    # The ids of the given badges (GogglesDb::Badge rows) that nothing references, sorted. The cup lookup runs only
    # for the badges without counts.
    def deletable_ids(badges)
      list = Array(badges).compact.uniq(&:id)
      return [] if list.empty?

      referenced = counts(list.map(&:id))
      seasons = {}
      list.reject { |badge| referenced.key?(badge.id) }.select { |badge| cups_for(badge, seasons:).empty? }.map(&:id).sort
    end

    # The conditions appended to "DELETE FROM `badges` WHERE `id` = <id>": one NOT EXISTS per table of TABLES (not
    # the staging tables, local only) plus, when a cup year maps to the badge's season, the GoggleCup enlistment.
    # A remote replay then deletes nothing when production gained a reference after the local copy was taken.
    def guard_sql(badge)
      id = badge.id.to_i
      lines = TABLES.map { |table| "  AND NOT EXISTS (SELECT 1 FROM `#{table}` WHERE `badge_id` = #{id})" }
      years = cup_years(badge)
      return lines if years.empty?

      lines + ["  AND NOT EXISTS (SELECT 1 FROM `goggle_cups` WHERE `team_id` = #{badge.team_id.to_i} " \
               "AND `season_year` IN (#{years.map(&:to_i).join(', ')}) AND FIND_IN_SET(#{badge.swimmer_id.to_i}, `swimmers_ids`))"]
    end

    # The cup championship years whose target MASFIN season is the badge's season: the championship year of that
    # season when BadgeProvisioner.target_season of it is that season, else none (a cup can't provision the badge).
    def cup_years(badge, seasons: {})
      year = badge.season&.championship_year
      return [] unless year

      target_id = seasons.fetch(year) { seasons[year] = GogglesDb::GogglesCup::BadgeProvisioner.target_season(year)&.id }
      target_id == badge.season_id ? [year] : []
    end

    def connection = GogglesDb::Badge.connection

    private_class_method :grouped_counts, :connection
  end
end

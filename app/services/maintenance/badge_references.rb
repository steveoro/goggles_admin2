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
  # The same references decide whether a badge can change team in place during a Data-Fix commit
  # (DataFix::BadgeTeamChange, "move"): only the results of the meeting being imported (and the staging rows of that
  # source) may use it, and no cup may enlist its swimmer on the old team. #move_guard_sql is the replay guard of
  # that move.
  #
  # == Usage
  #   Maintenance::BadgeReferences.counts([12, 34])     # => { 12 => { 'meeting_entries' => 2 } } (non-zero only)
  #   Maintenance::BadgeReferences.cups_for(badge)      # => [GogglesDb::GoggleCup] enlisting the badge's swimmer
  #   Maintenance::BadgeReferences.deletable_ids(badges) # => [34]
  #   Maintenance::BadgeReferences.guard_sql(badge)     # => ["  AND NOT EXISTS (SELECT 1 FROM ...)", ...]
  #   Maintenance::BadgeReferences.meeting_mir_counts([12], meeting_id: 20144)  # => { 12 => 2 }
  #   Maintenance::BadgeReferences.outside_meeting([12], meeting_id: 20144, phase_file_path: source_path)
  #   Maintenance::BadgeReferences.move_guard_sql(badge, meeting_id: 20144, from_team_id: 1691) # => "SET @badge_move_guard = (...);"
  #
  module BadgeReferences # rubocop:disable Metrics/ModuleLength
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

    # From a result to its meeting (meeting_sessions aliased ms).
    MIR_MEETING_JOINS = 'JOIN `meeting_programs` mp ON mp.`id`=mir.`meeting_program_id` ' \
                        'JOIN `meeting_events` me ON me.`id`=mp.`meeting_event_id` ' \
                        'JOIN `meeting_sessions` ms ON ms.`id`=me.`meeting_session_id`'

    # Session variable assigned by #move_guard_sql.
    MOVE_GUARD_VARIABLE = '@badge_move_guard'

    module_function

    # { badge_id => { table => count } } for the given ids, non-zero counts only (TABLES first, then STAGING_TABLES:
    # a staging table is told apart with STAGING_TABLES.include?(table)). One grouped query per table.
    def counts(badge_ids)
      ids = normalized_ids(badge_ids)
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

    # { badge_id => [GogglesDb::GoggleCup] } as #cups_for gives them, for many badges with at most one cup query
    # (non-empty lists only). The badges only need id, swimmer_id, team_id, season_id and season.
    def cups_by_badge(badges, seasons: {})
      years_by_badge = cup_years_by_badge(badges, seasons)
      return {} if years_by_badge.empty?

      cups = GogglesDb::GoggleCup.where(team_id: years_by_badge.keys.map(&:team_id).uniq, season_year: years_by_badge.values.flatten.uniq)
                                 .order(:id).to_a
      years_by_badge.each_with_object({}) do |(badge, years), result|
        list = cups.select { |cup| cup_enlists?(cup, badge, years) }
        result[badge.id] = list if list.any?
      end
    end

    # { badge => cup_years } of the badges with at least one cup year.
    def cup_years_by_badge(badges, seasons)
      Array(badges).compact.uniq(&:id).index_with { |badge| cup_years(badge, seasons:) }.reject { |_badge, years| years.empty? }
    end

    # True when +cup+ (of the badge's team, for one of +years+) enlists the badge's swimmer (FIND_IN_SET semantics: an
    # exact element of the comma-separated swimmers_ids).
    def cup_enlists?(cup, badge, years)
      cup.team_id == badge.team_id && years.include?(cup.season_year) && cup.swimmers_ids.to_s.split(',').include?(badge.swimmer_id.to_s)
    end

    # { badge_id => count } of the meeting_individual_results of +meeting_id+ using each badge (non-zero only; empty
    # without a meeting). One grouped query (per SLICE_SIZE ids).
    def meeting_mir_counts(badge_ids, meeting_id:)
      ids = normalized_ids(badge_ids)
      return {} if ids.empty? || meeting_id.to_i <= 0

      ids.each_slice(SLICE_SIZE).with_object({}) do |slice, result|
        sql = GogglesDb::Badge.sanitize_sql_array(
          ["SELECT mir.badge_id, COUNT(*) FROM `meeting_individual_results` mir #{MIR_MEETING_JOINS} " \
           'WHERE mir.badge_id IN (?) AND ms.meeting_id = ? GROUP BY mir.badge_id', slice, meeting_id.to_i]
        )
        connection.select_rows(sql).each { |badge_id, count| result[badge_id.to_i] = count.to_i if count.to_i.positive? }
      end
    end

    # { badge_id => { table => count } } like #counts, minus what a Data-Fix import of +meeting_id+ from the source
    # +phase_file_path+ is allowed to use: the results of that meeting (a result without a reachable meeting counts
    # as elsewhere) and the staging rows of that source. Without a meeting every result counts; without a source
    # every staging row counts. Non-zero counts only.
    def outside_meeting(badge_ids, meeting_id:, phase_file_path: nil)
      ids = normalized_ids(badge_ids)
      return {} if ids.empty?

      (TABLES + STAGING_TABLES).each_with_object({}) do |table, result|
        ids.each_slice(SLICE_SIZE) do |slice|
          outside_counts(table, slice, meeting_id:, phase_file_path:).each { |badge_id, count| (result[badge_id] ||= {})[table] = count }
        end
      end
    end

    # The guard written before the UPDATE moving +badge+ (still on +from_team_id+) to another team: ONE statement that
    # raises on the production replay when the move is no longer safe there, i.e. when the badge is gone or on
    # another team, or anything but the results of +meeting_id+ uses it (every table of TABLES; without a meeting
    # any result), or a cup of the old team enlists the swimmer (see #cup_years). The replay runs in one transaction
    # through the mariadb client, which stops at the first error and rolls back: a WHERE-filtered no-op would leave
    # the results inconsistent, so the condition turns a one-row scalar subquery into a two-row one (error 1242,
    # "Subquery returns more than 1 row"). The subquery is assigned to a session variable: MariaDB turns the errors
    # of a DO statement into warnings, a SET raises them (and prints nothing, unlike a SELECT).
    def move_guard_sql(badge, meeting_id:, from_team_id:)
      id = badge.id.to_i
      conditions = ["NOT EXISTS (SELECT 1 FROM `badges` WHERE `id`=#{id} AND `swimmer_id`=#{badge.swimmer_id.to_i} " \
                    "AND `season_id`=#{badge.season_id.to_i} AND `team_id`=#{from_team_id.to_i})"]
      conditions << move_guard_mir_condition(id, meeting_id)
      conditions.concat((TABLES - ['meeting_individual_results']).map { |table| "EXISTS (SELECT 1 FROM `#{table}` WHERE `badge_id`=#{id})" })
      years = cup_years(badge)
      if years.any?
        conditions << "EXISTS (SELECT 1 FROM `goggle_cups` WHERE `team_id`=#{from_team_id.to_i} " \
                      "AND `season_year` IN (#{years.map(&:to_i).join(', ')}) AND FIND_IN_SET(#{badge.swimmer_id.to_i}, `swimmers_ids`))"
      end
      "SET #{MOVE_GUARD_VARIABLE} = (SELECT 1 UNION ALL SELECT 1 FROM DUAL WHERE\n  #{conditions.join("\n  OR ")});"
    end

    def move_guard_mir_condition(id, meeting_id)
      return "EXISTS (SELECT 1 FROM `meeting_individual_results` WHERE `badge_id`=#{id})" unless meeting_id.to_i.positive?

      "EXISTS (SELECT 1 FROM `meeting_individual_results` mir #{MIR_MEETING_JOINS} " \
        "WHERE mir.`badge_id`=#{id} AND ms.`meeting_id`<>#{meeting_id.to_i})"
    end

    # [[badge_id, count], ...] of +table+ minus the rows allowed by #outside_meeting.
    def outside_counts(table, ids, meeting_id:, phase_file_path:)
      if table == 'meeting_individual_results' && meeting_id.to_i.positive?
        sql = "SELECT mir.badge_id, COUNT(*) FROM `meeting_individual_results` mir #{MIR_MEETING_JOINS.gsub('JOIN', 'LEFT JOIN')} " \
              "WHERE mir.badge_id IN (#{ids.join(',')}) AND (ms.meeting_id IS NULL OR ms.meeting_id <> #{meeting_id.to_i}) GROUP BY mir.badge_id"
      elsif STAGING_TABLES.include?(table) && phase_file_path.present?
        sql = "SELECT badge_id, COUNT(*) FROM #{connection.quote_table_name(table)} WHERE badge_id IN (#{ids.join(',')}) " \
              "AND (phase_file_path IS NULL OR phase_file_path <> #{connection.quote(phase_file_path.to_s)}) GROUP BY badge_id"
      else
        return grouped_counts(table, ids)
      end
      connection.select_rows(sql).map { |badge_id, count| [badge_id.to_i, count.to_i] }.select { |_id, count| count.positive? }
    end

    def normalized_ids(badge_ids)
      Array(badge_ids).map(&:to_i).select(&:positive?).uniq
    end

    def connection = GogglesDb::Badge.connection

    private_class_method :grouped_counts, :connection, :move_guard_mir_condition, :outside_counts, :normalized_ids, :cup_enlists?, :cup_years_by_badge
  end
end

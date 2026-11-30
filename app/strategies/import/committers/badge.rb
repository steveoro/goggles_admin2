# frozen_string_literal: true

module Import
  module Committers
    #
    # = Badge
    #
    # Commits Badge entities to the production DB, mirroring the behavior
    # previously implemented inside Import::Committers::Main#commit_badge,
    # including matching semantics and detailed validation logging.
    #
    # Maintains an internal ID mapping (swimmer_id|team_id → badge_id) for efficient
    # lookups during Phase 5/6 commit, avoiding repeated DB queries within a transaction.
    #
    # Uses a reference to TeamAffiliation committer for affiliation ID lookups,
    # avoiding unreliable DB queries for uncommitted data.
    #
    class Badge
      include LegacyPersistence

      BOOLEAN_TYPE = ActiveModel::Type::Boolean.new

      attr_accessor :season_id, :meeting_id
      attr_reader :stats, :logger, :sql_log, :id_by_key

      # Creates a new Badge committer instance.
      #
      # == Options:
      # @param stats [Hash] statistics hash for tracking commit metrics
      # @param logger [Logger] logger instance for detailed logging
      # @param sql_log [Logger] logger instance for SQL query logging
      # @param swimmer_committer [Import::Committers::SwimmerAffiliation] for swimmer affiliation ID lookups
      # @param team_committer [Import::Committers::Team] for team ID lookups
      # @param team_affiliation_committer [Import::Committers::TeamAffiliation] for affiliation ID lookups
      # @param categories_cache [PdfResults::CategoriesCache] for category lookups during on-demand creation
      # @param season_id [Integer] season ID for badge creation
      # @param meeting [GogglesDb::Meeting] Meeting instance referencing meeting dates for age computation
      #
      def initialize(opts = {})
        raise 'You must specify a valid Import::Committers::Swimmer instance!' unless opts[:swimmer_committer].is_a?(Import::Committers::Swimmer)
        raise 'You must specify a valid Import::Committers::Team instance!' unless opts[:team_committer].is_a?(Import::Committers::Team)
        unless opts[:team_affiliation_committer].is_a?(Import::Committers::TeamAffiliation)
          raise 'You must specify a valid Import::Committers::TeamAffiliation instance!'
        end
        raise 'You must specify a valid PdfResults::CategoriesCache!' unless opts[:categories_cache].is_a?(PdfResults::CategoriesCache)
        raise 'You must specify a valid season_id! (Season must be already existing)' unless opts[:season_id].to_i.positive?
        raise 'You must specify a valid instance of Meeting!' unless opts[:meeting].is_a?(GogglesDb::Meeting)

        @stats = opts[:stats]
        @logger = opts[:logger]
        @sql_log = opts[:sql_log]
        @team_committer = opts[:team_committer]
        @swimmer_committer = opts[:swimmer_committer]
        @team_affiliation_committer = opts[:team_affiliation_committer]
        @categories_cache = opts[:categories_cache]
        @season_id = opts[:season_id]
        @meeting = opts[:meeting]
        @id_by_key = {} # "swimmer_key|team_key" → badge_id mapping
      end
      # -----------------------------------------------------------------------

      # Set season_id (can be set after initialization when known)
      attr_writer :categories_cache, :team_affiliation_committer

      # Generate consistent badge key for mapping
      def badge_key(swimmer_key, team_key)
        "#{swimmer_key}|#{team_key}"
      end
      # -----------------------------------------------------------------------

      # Store badge_id in mapping for later lookup using combined keys as reference
      def store_id(swimmer_key, team_key, badge_id)
        return unless swimmer_key && team_key && badge_id

        @id_by_key[badge_key(swimmer_key, team_key)] = badge_id
      end
      # -----------------------------------------------------------------------

      # Resolve badge_id from swimmer_key and team_key
      # First checks mapping, then falls back to DB query
      def resolve_id(swimmer_key, team_key)
        return nil unless swimmer_key && team_key && @season_id

        # 1. Check mapping first (populated during Phase 3 badge commit)
        cached_id = @id_by_key[badge_key(swimmer_key, team_key)]
        return cached_id if cached_id

        # 2. Fallback to DB query (for pre-existing badges)
        badge = GogglesDb::Badge.find_by(
          swimmer_id: @swimmer_committer.resolve_id(swimmer_key),
          team_id: @team_committer.resolve_id(team_key),
          season_id: @season_id
        )
        if badge
          store_id(swimmer_key, team_key, badge.id)
          return badge.id
        end

        nil
      end
      # -----------------------------------------------------------------------

      # Returns the category_type_id for the given swimmer_key based on their age.
      # Assumes all swimmers have been already committed by the Swimmer committer.
      # Uses the categories cache to find the appropriate category type.
      def resolve_category_type_id(swimmer_key)
        swimmer_id = @swimmer_committer.resolve_id(swimmer_key)
        swimmer = GogglesDb::Swimmer.find_by(id: swimmer_id)
        raise "Swimmer not found for key '#{swimmer_key}'" unless swimmer

        age = Import::CategoryComputer.individual_age(
          year_of_birth: swimmer.year_of_birth,
          meeting_date: @meeting.header_date,
          season: @categories_cache.season
        )
        raise "Unable to compute category age for swimmer '#{swimmer_key}' (header_date: #{@meeting.header_date})" unless age

        _category_code, category_type = @categories_cache.find_category_for_age(age, relay: false)
        raise "Unable to retrieve category type for swimmer '#{swimmer_key}' (age: #{age})" unless category_type

        category_type.id
      end
      # -----------------------------------------------------------------------

      # Commit a Badge entity from Phase 3 data and store ID in mapping.
      # Uses TeamAffiliation committer's mapping for affiliation ID (no DB query).
      # Returns the committed row ID or raises an error.
      def commit(badge_hash)
        swimmer_key = badge_hash['swimmer_key']
        team_key = badge_hash['team_key']
        badge_id = badge_hash['badge_id']
        # Prevent invalid mappings due to nil key components:
        raise StandardError, 'Null swimmer_key or team_key in datafile object!' if swimmer_key.blank? || team_key.blank?

        # If badge_id was resolved in previous phases, keep every existing field
        # except the MAS-FIN category. FIN Master categories are season-fixed and
        # Phase 3 is authoritative when it computed a different one.
        if badge_id.present?
          existing_badge = GogglesDb::Badge.find_by(id: badge_id.to_i)
          raise StandardError, "Badge ID=#{badge_id} from datafile not found" unless existing_badge

          correct_category_in_mas_fin_badge!(existing_badge, badge_hash, swimmer_key)
          store_id(swimmer_key, team_key, badge_id.to_i)
          return badge_id.to_i
        end

        attributes = normalize_attributes(badge_hash)

        # Search #2: even if not set/recognized during phase 3, look for an existing row by season, swimmer and team ids:
        existing_row = if attributes['swimmer_id'].to_i.positive? && attributes['team_id'].to_i.positive?
                         GogglesDb::Badge.find_by(
                           season_id: attributes['season_id'] || @season_id,
                           swimmer_id: attributes['swimmer_id'].to_i,
                           team_id: attributes['team_id'].to_i
                         )
                       end

        if existing_row
          changes = changes_for_update(existing_row, attributes)
          if changes.any?
            existing_row.assign_attributes(changes)
            existing_row.save!
            sql_log << SqlMaker.new(row: existing_row).log_update(changes)
            stats[:badges_updated] += 1
            logger.log_success(entity_type: 'Badge', entity_id: existing_row.id, action: 'updated')
            Rails.logger.info("[Badge] Updated ID=#{existing_row.id}, swimmer_id=#{attributes['swimmer_id']}, team_id=#{attributes['team_id']}")
          end
          store_id(swimmer_key, team_key, existing_row.id)
          return existing_row.id
        end

        # Create new row:
        model_row = GogglesDb::Badge.new(attributes)

        # Check validation before saving
        unless model_row.valid?
          error_details = GogglesDb::ValidationErrorTools.recursive_error_for(model_row)
          stats[:errors] << "Badge error (swimmer_id=#{attributes['swimmer_id']}, swimmer_key=#{swimmer_key}, " \
                            "team_id=#{attributes['team_id']}, team_key=#{team_key}): #{error_details}"
          logger.log_validation_error(
            entity_type: 'Badge',
            entity_key: "swimmer_id=#{attributes['swimmer_id']}, swimmer_key=#{swimmer_key}, " \
                        "team_id=#{attributes['team_id']}, team_key=#{team_key}",
            entity_id: model_row&.id,
            model_row: model_row,
            error: error_details
          )
          Rails.logger.error("[Badge] ERROR creating: #{error_details}")
          raise StandardError, "Invalid #{model_row.class} row: #{error_details}"
        end

        model_row.save!
        sql_log << SqlMaker.new(row: model_row).log_insert
        stats[:badges_created] += 1
        store_id(swimmer_key, team_key, model_row.id)
        logger.log_success(entity_type: 'Badge', entity_id: model_row.id, action: 'created')
        Rails.logger.info("[Badge] Created ID=#{model_row.id}, swimmer_id=#{model_row.swimmer_id}, team_id=#{model_row.team_id}")
        model_row.id
      end
      # -----------------------------------------------------------------------

      def correct_category_in_mas_fin_badge!(existing_badge, badge_hash, swimmer_key)
        changes = mas_fin_category_change(existing_badge, badge_hash, swimmer_key)
        return if changes.empty?

        existing_badge.update!(changes)
        sql_log << SqlMaker.new(row: existing_badge).log_update(changes)
        stats[:badges_updated] += 1
        increment_stat!(:badge_categories_updated)
        logger.log_success(entity_type: 'Badge', entity_id: existing_badge.id, action: 'category corrected')
      end
      # -----------------------------------------------------------------------

      # { 'category_type_id' => id } when +badge+ (of a FIN Master season) needs the category Phase 3 computed for
      # the swimmer (the entry's category_type_id, else the season age), {} otherwise. FIN Master categories are
      # season-fixed: Phase 3 is authoritative when it computed a different one.
      def mas_fin_category_change(badge, badge_hash, swimmer_key)
        return {} unless @categories_cache.season.season_type_id == GogglesDb::SeasonType::MAS_FIN_ID

        correct_category_id = badge_hash['category_type_id'].to_i
        correct_category_id = resolve_category_type_id(swimmer_key) unless correct_category_id.positive?
        return {} unless correct_category_id.positive? && badge.category_type_id.to_i != correct_category_id

        { 'category_type_id' => correct_category_id }
      end
      # -----------------------------------------------------------------------

      # Moves the swimmer's old season badge (+detection+, a DataFix::BadgeTeamChange detection whose effective
      # action is 'move') to the team of +badge_hash+ IN PLACE: same id, new team and team affiliation (plus the FIN
      # Master category when due). The result rows of the swimmer then use it through the id mapping.
      #
      # Everything is checked again on the locked row inside the commit transaction: the badge still exists for the
      # same swimmer and season, still on the old team; the target team and its affiliation are resolved (committed
      # by Phase 2) and differ from the old ones; no badge of the swimmer is already on the target team; nothing but
      # the results of +meeting_id+ (and the staging rows of +phase_file_path+) uses the badge; no GoggleCup of the
      # old team enlists the swimmer. Any failure is recorded in the stats and raised (the commit rolls back).
      #
      # SQL log (replayed on production): a comment, the replay guard (Maintenance::BadgeReferences.move_guard_sql,
      # which raises there when the move is no longer safe) and the UPDATE.
      # Returns the badge id.
      def move_team!(badge_hash, detection:, meeting_id:, phase_file_path: nil)
        swimmer_key = badge_hash['swimmer_key']
        team_key = badge_hash['team_key']
        raise StandardError, 'Null swimmer_key or team_key in datafile object!' if swimmer_key.blank? || team_key.blank?

        badge = GogglesDb::Badge.unscoped.lock.find_by(id: detection['from_badge_id'].to_i)
        from_team_id = detection['from_team_id'].to_i
        target = move_target!(badge, badge_hash, detection)
        check_move_references!(badge, badge_hash, detection, meeting_id:, phase_file_path:)

        changes = { 'team_id' => target[:team_id], 'team_affiliation_id' => target[:team_affiliation_id] }
        category_change = mas_fin_category_change(badge, badge_hash, swimmer_key)
        changes.merge!(category_change)
        guard_sql = Maintenance::BadgeReferences.move_guard_sql(badge, meeting_id:, from_team_id:)

        badge.update!(changes)
        sql_log << sql_comment("Badge team change (move): badge #{badge.id} (swimmer #{badge.swimmer_id}, season #{badge.season_id}), " \
                               "team #{from_team_id} -> #{target[:team_id]} ('#{team_key}'), meeting #{meeting_id.to_i}")
        sql_log << guard_sql
        sql_log << SqlMaker.new(row: badge).log_update(changes)
        increment_stat!(:badges_team_moved)
        stats[:badges_updated] += 1
        increment_stat!(:badge_categories_updated) if category_change.any?
        logger.log_success(entity_type: 'Badge', entity_id: badge.id, action: "moved from team #{from_team_id} to team #{target[:team_id]}",
                           entity_key: badge_key(swimmer_key, team_key))
        Rails.logger.info("[Badge] Moved ID=#{badge.id}, swimmer_id=#{badge.swimmer_id}: team #{from_team_id} -> #{target[:team_id]}")
        store_id(swimmer_key, team_key, badge.id)
        badge.id
      end
      # -----------------------------------------------------------------------

      private

      # The row checks of #move_team! on the locked +badge+ (same swimmer and season, still on the old team) and its
      # target: { team_id:, team_affiliation_id: }, or a refusal.
      def move_target!(badge, badge_hash, detection)
        refuse = ->(reason) { refuse_move!(badge_hash, detection, reason) }
        refuse.call('badge not found') unless badge

        swimmer_id = @swimmer_committer.resolve_id(badge_hash['swimmer_key']) || detection['swimmer_id'].to_i
        unless badge.swimmer_id == swimmer_id && swimmer_id == detection['swimmer_id'].to_i
          refuse.call("badge of swimmer #{badge.swimmer_id}, not of swimmer #{swimmer_id}")
        end
        refuse.call("badge of season #{badge.season_id}, not of season #{@season_id}") unless badge.season_id == @season_id.to_i
        from_team_id = detection['from_team_id'].to_i
        refuse.call("badge no longer on team #{from_team_id} (now on team #{badge.team_id})") unless from_team_id.positive? && badge.team_id == from_team_id

        team_id = @team_committer.resolve_id(badge_hash['team_key']).to_i
        refuse.call("target team '#{badge_hash['team_key']}' not resolved") unless team_id.positive?
        expected_team_id = detection['to_team_id'].to_i
        refuse.call("target team #{team_id} differs from the detected team #{expected_team_id}") if expected_team_id.positive? && expected_team_id != team_id
        refuse.call("target team #{team_id} is the old team") if team_id == from_team_id

        affiliation_id = @team_affiliation_committer.resolve_id(badge_hash['team_key'], team_id:, season_id: @season_id).to_i
        refuse.call("team affiliation of team #{team_id} in season #{@season_id} not resolved") unless affiliation_id.positive?
        if GogglesDb::Badge.unscoped.where(season_id: badge.season_id, swimmer_id: badge.swimmer_id, team_id:).where.not(id: badge.id).exists?
          refuse.call("swimmer #{badge.swimmer_id} already has a badge on team #{team_id} in season #{badge.season_id}")
        end

        { team_id:, team_affiliation_id: affiliation_id }
      end
      # -----------------------------------------------------------------------

      # The reference checks of #move_team!: nothing but the results of +meeting_id+ (and the staging rows of
      # +phase_file_path+) uses +badge+, and no GoggleCup of its team enlists the swimmer; else a refusal.
      def check_move_references!(badge, badge_hash, detection, meeting_id:, phase_file_path:)
        references = Maintenance::BadgeReferences.outside_meeting([badge.id], meeting_id:, phase_file_path:)[badge.id]
        if references.present?
          used = references.map { |table, count| "#{table}=#{count}" }.join(', ')
          refuse_move!(badge_hash, detection, "badge used outside meeting #{meeting_id.to_i}: #{used}")
        end
        cups = Maintenance::BadgeReferences.cups_for(badge)
        refuse_move!(badge_hash, detection, "swimmer enlisted in GoggleCup #{cups.map(&:id).join(', ')} of team #{badge.team_id}") if cups.any?
      end
      # -----------------------------------------------------------------------

      def refuse_move!(badge_hash, detection, reason)
        message = "Badge team move refused (badge #{detection['from_badge_id'].inspect}, swimmer_key=#{badge_hash['swimmer_key']}, " \
                  "team_key=#{badge_hash['team_key']}): #{reason}"
        stats[:errors] << message
        logger.log_error(message:, entity_type: 'Badge', entity_key: badge_key(badge_hash['swimmer_key'], badge_hash['team_key']))
        Rails.logger.error("[Badge] #{message}")
        raise StandardError, message
      end
      # -----------------------------------------------------------------------

      # One SQL comment line (line breaks of the interpolated keys removed).
      def sql_comment(text)
        "-- #{text.to_s.gsub(/[\r\n]+/, ' ')}"
      end

      def increment_stat!(key)
        stats[key] = stats[key].to_i + 1
      end
      # -----------------------------------------------------------------------

      def normalize_attributes(badge_hash)
        normalized = badge_hash.deep_dup.with_indifferent_access
        swimmer_key = normalized['swimmer_key']

        # Strict mode: resolve from current mappings only when payload is blank;
        # if payload is present and mismatched, fail fast.
        resolved_swimmer_id = @swimmer_committer.resolve_id(swimmer_key)
        if resolved_swimmer_id
          if normalized['swimmer_id'].to_i.positive? && normalized['swimmer_id'].to_i != resolved_swimmer_id
            raise StandardError,
                  "Badge swimmer mismatch for swimmer_key='#{swimmer_key}': payload swimmer_id=#{normalized['swimmer_id']} " \
                  "differs from resolved swimmer_id=#{resolved_swimmer_id}"
          end
          normalized['swimmer_id'] ||= resolved_swimmer_id
        else
          normalized['swimmer_id'] ||= nil
        end

        # Same strict rule for team links.
        team_key = normalized['team_key']
        resolved_team_id = @team_committer.resolve_id(team_key)
        if resolved_team_id
          if normalized['team_id'].to_i.positive? && normalized['team_id'].to_i != resolved_team_id
            raise StandardError,
                  "Badge team mismatch for team_key='#{team_key}': payload team_id=#{normalized['team_id']} " \
                  "differs from resolved team_id=#{resolved_team_id}"
          end
          normalized['team_id'] ||= resolved_team_id
        else
          normalized['team_id'] ||= nil
        end

        normalized['category_type_id'] ||= resolve_category_type_id(swimmer_key)

        # team_affiliation_id must be coherent with resolved team+season links.
        resolved_ta_id = @team_affiliation_committer.resolve_id(
          team_key,
          team_id: normalized['team_id'],
          season_id: @season_id
        )
        if resolved_ta_id
          if normalized['team_affiliation_id'].to_i.positive? && normalized['team_affiliation_id'].to_i != resolved_ta_id
            raise StandardError,
                  "Badge affiliation mismatch for team_key='#{team_key}': payload team_affiliation_id=#{normalized['team_affiliation_id']} " \
                  "differs from resolved team_affiliation_id=#{resolved_ta_id}"
          end
          normalized['team_affiliation_id'] ||= resolved_ta_id
        end
        normalized['team_affiliation_id'] ||= nil

        normalized['season_id'] = @season_id
        normalized['entry_time_type_id'] ||= GogglesDb::EntryTimeType::LAST_RACE_ID

        %w[off_gogglecup fees_due badge_due relays_due].each do |flag|
          next unless normalized.key?(flag)

          normalized[flag] = BOOLEAN_TYPE.cast(normalized[flag])
        end

        sanitize_attributes(normalized, GogglesDb::Badge)
      end
      # -----------------------------------------------------------------------

      def sanitize_attributes(attributes, model_class)
        column_names = model_class.column_names.map(&:to_s)
        attributes.stringify_keys.slice(*column_names)
      end
      # -----------------------------------------------------------------------

      def attributes_changed?(model, new_attributes)
        changes_for_update(model, new_attributes).any?
      end
      # -----------------------------------------------------------------------
    end
  end
end

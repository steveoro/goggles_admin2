# frozen_string_literal: true

module Import
  module Committers
    #
    # = Swimmer
    #
    # Commits Swimmer entities to the production DB, mirroring the behavior
    # previously implemented inside Import::Committers::Main#commit_swimmer
    # (including matching semantics against name + year).
    #
    # Maintains an internal ID mapping (swimmer_key → swimmer_id) for efficient
    # lookups during Phase 5/6 commit, avoiding repeated DB queries.
    #
    # A matched swimmer's stored names are never replaced by a shorter version of themselves (a source that prints
    # names cut at a fixed width: "MONDINELLI ALESSAND" for MONDINELLI ALESSANDRO; same test as
    # Import::Solvers::MeetingRoster.shortened?): the three name columns are then left as they are, any other change
    # (and any other name correction, "ROSI" => "ROSSI") still applies.
    #
    # One source swimmer may come under several keys (DataFix::SharedSwimmerIds#same_swimmer?: a team name cut at two
    # widths, "All Round Sport & Wellne" on the relay rows and "All Round Sport & Wellnes" on the individual ones, both
    # bound to one team in Phase 2). A new swimmer (no id) that is the same swimmer as a key already committed in this
    # run (same names and year, a compatible gender, teams resolved to the same id by +team_committer+) is not
    # inserted again: it takes that key's id ('swimmers_same_as'). The second insert used to fail on the DB key
    # 'name_and_year' and roll the whole commit back (meeting 20186, CASSANELLI DANIELA 2006).
    #
    class Swimmer # rubocop:disable Metrics/ClassLength
      include LegacyPersistence

      BOOLEAN_TYPE = ActiveModel::Type::Boolean.new
      NAME_COLUMNS = %w[last_name first_name complete_name].freeze

      attr_reader :stats, :logger, :sql_log, :id_by_key

      # +team_committer+ (Committers::Team, its teams already committed): resolves the team of a swimmer key for the
      # same-swimmer check; without it two keys match on equal team names only.
      def initialize(stats:, logger:, sql_log:, team_committer: nil)
        @stats = stats
        @logger = logger
        @sql_log = sql_log
        @team_committer = team_committer
        @id_by_key = {} # swimmer_key → swimmer_id mapping
        @gender_by_key = {} # swimmer_key → gender_type_id committed (nil when unknown)
        @created_ids = Set.new # (0.20.35) ids of the rows inserted in this run (the only ones a cut name may complete)
        @apart_by_key = {} # (0.20.35) swimmer_key → the keys its card calls other swimmers ('not_twin_of')
        @year_by_key = {} # (0.20.44) swimmer_key → year of birth committed (the card's, not the key's)
      end
      # -----------------------------------------------------------------------

      # Store swimmer_id in mapping for later lookup
      def store_id(swimmer_key, swimmer_id)
        return unless swimmer_key.present? && swimmer_id

        @id_by_key[swimmer_key] = swimmer_id
      end
      # -----------------------------------------------------------------------

      # Resolve swimmer_id from swimmer_key using mapping
      # Tries partial key matching if direct lookup fails
      def resolve_id(swimmer_key)
        return nil if swimmer_key.blank?

        # 1. Direct lookup from commit mapping
        swimmer_id = @id_by_key[swimmer_key]
        return swimmer_id if swimmer_id

        # 2. Try partial key matching (without gender prefix)
        # Keys format: "F|ROSSI|Maria|1959"
        partial_key = swimmer_key.split('|')[1..].join('|')

        @id_by_key.each do |key, id|
          key_partial = key.split('|')[1..].join('|')
          return id if key_partial == partial_key
        end

        nil
      end
      # -----------------------------------------------------------------------

      # Commit a Swimmer entity and store ID in mapping.
      # Returns the committed row ID or raises an error.
      def commit(swimmer_hash)
        swimmer_key = swimmer_hash['key'] || swimmer_hash['swimmer_key']
        # Prevent invalid mappings due to nil key components:
        raise StandardError, 'Null swimmer_key found in datafile object!' if swimmer_key.blank?

        swimmer_id = swimmer_hash['swimmer_id']
        attributes = normalize_attributes(swimmer_hash)
        @apart_by_key[swimmer_key] = Array(swimmer_hash['not_twin_of']) if swimmer_hash['not_twin_of'].present?

        # Reuse existing row:
        existing_row = GogglesDb::Swimmer.find_by(id: swimmer_id) if swimmer_id.to_i.positive?

        if existing_row
          # (0.20.44) a card saved with its year field blank holds 0: never a year written onto a DB swimmer
          updates = attributes['year_of_birth'].to_i.positive? ? attributes : attributes.except('year_of_birth')
          changes = changes_for_update(existing_row, keep_full_names(existing_row, updates, swimmer_key))
          if changes.any?
            existing_row.assign_attributes(changes)
            existing_row.save!
            sql_log << SqlMaker.new(row: existing_row).log_update(changes)
            stats[:swimmers_updated] += 1
            logger.log_success(entity_type: 'Swimmer', entity_id: swimmer_id, action: 'updated',
                               entity_key: swimmer_key)
            Rails.logger.info("[Swimmer] Updated ID=#{swimmer_id}")
          end
          store_id(swimmer_key, swimmer_id.to_i)
          @gender_by_key[swimmer_key] = existing_row.gender_type_id
          @year_by_key[swimmer_key] = existing_row.year_of_birth
          return swimmer_id.to_i
        end

        same_key = same_swimmer_key(swimmer_key, attributes, swimmer_hash['alias_of'])
        return reuse_same_swimmer!(swimmer_key, same_key, attributes) if same_key

        # Create new row:
        model_row = GogglesDb::Swimmer.new(attributes)

        # Check validation before saving
        unless model_row.valid?
          error_details = GogglesDb::ValidationErrorTools.recursive_error_for(model_row)
          stats[:errors] << "Swimmer error (swimmer_key=#{swimmer_key}): #{error_details}"
          logger.log_validation_error(
            entity_type: 'Swimmer',
            entity_key: "swimmer_key=#{swimmer_key}",
            entity_id: model_row&.id,
            model_row: model_row,
            error: error_details
          )
          Rails.logger.error("[Swimmer] ERROR creating: #{error_details}")
          raise StandardError, "Invalid #{model_row.class} row: #{error_details}"
        end

        model_row.save!
        @created_ids << model_row.id
        sql_log << SqlMaker.new(row: model_row).log_insert
        stats[:swimmers_created] += 1
        logger.log_success(entity_type: 'Swimmer', entity_id: model_row.id, action: 'created',
                           entity_key: model_row.complete_name)
        Rails.logger.info("[Swimmer] Created ID=#{model_row.id}, #{model_row.complete_name}")
        store_id(swimmer_key, model_row.id)
        @gender_by_key[swimmer_key] = model_row.gender_type_id
        @year_by_key[swimmer_key] = model_row.year_of_birth
        model_row.id
      end
      # -----------------------------------------------------------------------

      private

      # The key committed in this run that is the same swimmer as +swimmer_key+ (card +attributes+: gender and year), or
      # nil: the operator's answer first (+alias_of+, the Phase 3 card 'alias_of', 0.20.35), then
      # DataFix::SharedSwimmerIds with the years committed and on the card (0.20.44: a yearless relay key the operator
      # gave another year is another swimmer), never a key either card calls another swimmer ('not_twin_of'), and by
      # the cut rule only a row inserted in this run (a DB swimmer takes a cut name's key on the operator's answer only).
      def same_swimmer_key(swimmer_key, attributes, alias_of = nil)
        return alias_of if alias_of.present? && alias_of != swimmer_key && @id_by_key.key?(alias_of)

        gender_type_id = attributes['gender_type_id']
        team_ids = ->(team_key) { @team_committer&.resolve_id(team_key) }
        @id_by_key.find do |key, committed_id|
          committed_gender = @gender_by_key[key]
          !apart?(key, swimmer_key) && (committed_gender.nil? || gender_type_id.nil? || committed_gender == gender_type_id.to_i) &&
            DataFix::SharedSwimmerIds.same_swimmer?(key, swimmer_key, team_ids:, cut: @created_ids.include?(committed_id),
                                                                      years: [@year_by_key[key], attributes['year_of_birth']])
        end&.first
      end

      def apart?(key_a, key_b)
        Array(@apart_by_key[key_a]).include?(key_b) || Array(@apart_by_key[key_b]).include?(key_a)
      end

      # +swimmer_key+ takes the id committed for +same_key+ (no insert); logged and counted.
      # (0.20.35) When the row was created in this run under a name cut by the column width and +attributes+ carry the
      # whole one, the row takes the whole names (the update goes in the SQL log after the insert); a DB swimmer the
      # run did not insert is never renamed.
      def reuse_same_swimmer!(swimmer_key, same_key, attributes = {})
        swimmer_id = @id_by_key[same_key]
        complete_names!(swimmer_id, attributes)
        store_id(swimmer_key, swimmer_id)
        @gender_by_key[swimmer_key] = @gender_by_key[same_key]
        @year_by_key[swimmer_key] = @year_by_key[same_key]
        stats[:swimmers_same_as] = stats[:swimmers_same_as].to_i + 1
        sql_log << "-- Swimmer ID=#{swimmer_id}: '#{swimmer_key}' is the same swimmer as '#{same_key}' (not inserted twice)".gsub(/[\r\n]+/, ' ')
        logger.log_success(entity_type: 'Swimmer', entity_id: swimmer_id, action: 'same swimmer as another key', entity_key: swimmer_key)
        Rails.logger.info("[Swimmer] '#{swimmer_key}' is the same swimmer as '#{same_key}' -> ID=#{swimmer_id}")
        swimmer_id
      end

      # Gives the swimmer +swimmer_id+ the names of +attributes+ when its stored "LAST FIRST" is them cut short.
      def complete_names!(swimmer_id, attributes)
        return unless @created_ids.include?(swimmer_id)

        row = GogglesDb::Swimmer.find_by(id: swimmer_id)
        return unless row && attributes['complete_name'].present? &&
                      Import::Solvers::MeetingRoster.shortened?("#{row.last_name} #{row.first_name}", attributes['complete_name'])

        changes = attributes.slice(*NAME_COLUMNS).compact_blank.reject { |column, value| row[column] == value }
        return if changes.empty?

        row.update!(changes)
        sql_log << SqlMaker.new(row:).log_update(changes)
        Rails.logger.info("[Swimmer] ID=#{swimmer_id} takes the whole name '#{row.complete_name}' (was cut short)")
      end

      # +attributes+ without the name columns when one of the new names (or the new complete name against the stored
      # "LAST FIRST") is the stored one cut short.
      def keep_full_names(existing_row, attributes, swimmer_key)
        return attributes unless shortened_name?(existing_row, attributes)

        Rails.logger.info("[Swimmer] ID=#{existing_row.id} keeps its names: '#{attributes['complete_name']}' is " \
                          "'#{existing_row.complete_name}' cut short (#{swimmer_key})")
        attributes.except(*NAME_COLUMNS)
      end

      def shortened_name?(existing_row, attributes)
        NAME_COLUMNS.any? { |column| Import::Solvers::MeetingRoster.shortened?(attributes[column], existing_row.public_send(column)) } ||
          Import::Solvers::MeetingRoster.shortened?(attributes['complete_name'], "#{existing_row.last_name} #{existing_row.first_name}")
      end

      def normalize_attributes(swimmer_hash)
        normalized = swimmer_hash.deep_dup.with_indifferent_access
        gender_code = normalized.delete('gender_type_code') || normalized.delete(:gender_type_code)
        normalized['gender_type_id'] ||= gender_type_id_by_code[gender_code] if gender_code.present?
        normalized['last_name'] = upcase_name(normalized['last_name'])
        normalized['first_name'] = upcase_name(normalized['first_name'])
        normalized['complete_name'] = build_complete_name(normalized)
        normalized['year_guessed'] = BOOLEAN_TYPE.cast(normalized['year_guessed']) if normalized.key?('year_guessed')

        sanitize_attributes(normalized, GogglesDb::Swimmer)
      end
      # -----------------------------------------------------------------------

      # Tiny immutable lookup table: code => gender_type_id (nil-cached for unknown codes)
      def gender_type_id_by_code
        @gender_type_id_by_code ||= GogglesDb::GenderType.all.to_h do |gender_type|
          [gender_type.code, gender_type.id]
        end
      end
      # -----------------------------------------------------------------------

      def build_complete_name(swimmer_hash)
        upcased_complete_name = upcase_name(swimmer_hash['complete_name'])
        return upcased_complete_name if upcased_complete_name.present?

        [swimmer_hash['last_name'], swimmer_hash['first_name']].compact_blank.join(' ')
      end
      # -----------------------------------------------------------------------

      def upcase_name(value)
        value&.mb_chars&.upcase&.to_s # rubocop:disable Style/SafeNavigationChainLength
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

# frozen_string_literal: true

module Import
  module Committers
    #
    # = RelayPrograms
    #
    # Phase 6 collaborator of Import::Committers::Main resolving the category and gender of a relay program at commit:
    # - the relay category of a source code (#category_type_for: DB code, else the age of a simplified code such
    #   as "M120" mapped to its age range);
    # - for a relay program whose category or gender can't be resolved, the values computed from the staged relay
    #   swimmers (#complete_types, #compute_relay_category_from_swimmers, #compute_relay_gender_from_swimmers).
    #
    # Built by Main for each use with the state of the commit at that moment (season, meeting and categories cache are
    # known only after Phase 1).
    #
    # @author Steve A.
    #
    class RelayPrograms # rubocop:disable Metrics/ClassLength
      # Extract age from relay category code (e.g., "M100" → 100, "M80" → 80)
      def self.extract_relay_age_from_code(category_code)
        return nil if category_code.blank?

        # Match codes like "M100", "M80", "M120", etc.
        match = category_code.match(/^M?(\d+)$/i)
        match ? match[1].to_i : nil
      end

      # Extracts year of birth from swimmer_key.
      # Handles optional trailing team token: "GENDER|LAST|FIRST|YOB|TEAM" or "|LAST|FIRST|YOB|TEAM".
      # YOB is always at offset 2 (after LAST, FIRST), regardless of gender prefix.
      #
      # == Returns:
      # Integer year of birth or nil
      #
      def self.extract_yob_from_swimmer_key(swimmer_key)
        return nil if swimmer_key.blank?

        tokens = swimmer_key.split('|')
        return nil if tokens.size < 3

        offset = tokens[0].to_s.match?(/\A[MF]\z/i) ? 1 : 0
        yob_idx = offset + 2
        return nil if tokens.size <= yob_idx

        yob = tokens[yob_idx].to_i
        yob.positive? && yob > 1900 && yob < 2100 ? yob : nil
      end

      # Extracts gender code from swimmer_key if present as first token.
      # Handles optional trailing team token: "GENDER|LAST|FIRST|YOB|TEAM".
      #
      # == Returns:
      # 'M' or 'F' if found, nil otherwise
      #
      def self.extract_gender_from_swimmer_key(swimmer_key)
        return nil if swimmer_key.blank?

        tokens = swimmer_key.split('|')
        return nil if tokens.size < 3

        gender_code = tokens[0].to_s.strip.upcase
        %w[M F].include?(gender_code) ? gender_code : nil
      end

      # Normalizes swimmer_key to partial key format (|LAST|FIRST|YOB) for matching.
      # Strips gender prefix if present.
      # Swimmer keys are either 3-token (LAST|FIRST|YEAR) or 4-token (GENDER|LAST|FIRST|YEAR).
      # Team is never included in swimmer keys (stored as separate field in phase3 data).
      #
      def self.normalize_to_partial_key(swimmer_key)
        return nil if swimmer_key.blank?

        tokens = swimmer_key.split('|')
        if tokens.size >= 4
          # 4-token: "GENDER|LAST|FIRST|YEAR" -> "|LAST|FIRST|YEAR"
          "|#{tokens[1]}|#{tokens[2]}|#{tokens[3]}"
        elsif tokens.size == 3
          # 3-token: "LAST|FIRST|YEAR" -> "|LAST|FIRST|YEAR"
          "|#{tokens[0]}|#{tokens[1]}|#{tokens[2]}"
        end
      end

      # Normalizes gender code to M/F
      def self.normalize_gender_code(gender_code)
        return nil if gender_code.blank?

        code = gender_code.to_s.strip.upcase
        return 'M' if code.start_with?('M')
        return 'F' if code.start_with?('F')

        nil
      end

      # == Params:
      # - season_id: the season of the committed meeting
      # - meeting: the committed GogglesDb::Meeting (nil before Phase 1)
      # - categories_cache: the PdfResults::CategoriesCache of the season (or nil)
      # - phase3_data: the Phase 3 payload (swimmers with their gender), or nil
      def initialize(season_id:, meeting:, categories_cache:, phase3_data:)
        @season_id = season_id
        @meeting = meeting
        @categories_cache = categories_cache
        @phase3_data = phase3_data
      end

      # The relay CategoryType of a source code not found in the categories cache (the relay part of
      # Main#resolve_category_type). Relay categories in source data use simplified codes like "M100", "M120",
      # but DB stores them as age ranges like "100-119", "120-159": the age is extracted from the code and
      # looked up with find_category_for_age.
      def category_type_for(category_code)
        # RELAYS: Direct DB lookup by code
        category_type = GogglesDb::CategoryType.find_by(code: category_code, season_id: @season_id, relay: true)
        return category_type if category_type

        # Fallback: extract age from simplified code (e.g., "M100" → 100) and find by age range
        age = self.class.extract_relay_age_from_code(category_code)
        if age && @categories_cache
          _category_code, category_type = @categories_cache.find_category_for_age(age, relay: true)
          return category_type
        end

        # Fallback: try direct DB lookup with age-range pattern
        if age
          category = GogglesDb::CategoryType.where(season_id: @season_id, relay: true)
                                            .where('age_begin <= ? AND age_end >= ?', age, age)
                                            .first
          return category if category
        end

        # Fallback to DB query

        nil
      end

      # For a relay program with an unknown category or gender, the values computed from swimmer data: returns
      # [category_type, gender_type], each one unchanged when already resolved or when the computation fails.
      # The block maps a computed gender code ('M', 'F', 'X') to its GenderType.
      def complete_types(program_key, category_type:, gender_type:, category_code:, gender_code:)
        # Auto-compute category if resolution failed (e.g., 'N/A' or unrecognized code)
        if category_type.nil?
          computed_category = compute_relay_category_from_swimmers(program_key)
          if computed_category
            Rails.logger.info("[Main] Auto-computed relay category: #{computed_category.code} (was: #{category_code})")
            category_type = computed_category
          end
        end

        # Auto-compute gender if resolution failed
        if gender_type.nil?
          computed_gender_code = compute_relay_gender_from_swimmers(program_key)
          if computed_gender_code
            Rails.logger.info("[Main] Auto-computed relay gender: #{computed_gender_code} (was: #{gender_code})")
            gender_type = yield(computed_gender_code)
          end
        end

        [category_type, gender_type]
      end

      # (Post-)Computes relay category from swimmer ages when category_code is unknown ('N/A' or nil).
      # Queries data_import_meeting_relay_swimmers for the program's relay results,
      # extracts YOBs from swimmer_keys, sums ages, and finds matching relay category.
      #
      # Note that data_import_* tables won't be updated with the new correct key, code and ID:
      # only the SQL script will contain the proper values.
      #
      # == Params:
      # - program_key: program key pattern (e.g., "1-M4X50SL-N/A-X")
      #
      # == Returns:
      # GogglesDb::CategoryType instance or nil if computation fails
      #
      def compute_relay_category_from_swimmers(program_key)
        return nil unless @meeting && @categories_cache

        # Query MRRs for this program pattern (may have 'N/A' or other unknown category)
        mrrs = GogglesDb::DataImportMeetingRelayResult.where('meeting_program_key LIKE ?', "#{program_key.split('-')[0..1].join('-')}-%")
        return nil if mrrs.empty?

        meeting_year = @meeting.header_date&.year || Date.current.year

        # Collect all swimmer ages from all MRS records
        swimmer_ages = []
        mrrs.each do |mrr|
          mrr.data_import_meeting_relay_swimmers.order(:relay_order).each do |mrs|
            yob = self.class.extract_yob_from_swimmer_key(mrs.swimmer_key)
            next unless yob&.positive?

            age = meeting_year - yob
            swimmer_ages << age
          end
        end

        return nil if swimmer_ages.empty?

        # For relay category, sum ages of first complete relay team (4 swimmers)
        # If we have multiple relays, use the first one as reference
        relay_size = 4 # Standard relay team size
        return nil if swimmer_ages.size < relay_size

        overall_age = swimmer_ages.first(relay_size).sum
        Rails.logger.info("[Main] Computed relay overall_age=#{overall_age} from #{relay_size} swimmers")

        # Find matching relay category by age
        _code, category_type = @categories_cache.find_category_for_age(overall_age, relay: true)
        category_type
      end

      # (Post-)Computes relay gender from swimmer genders when gender_code is unknown.
      # Queries data_import_meeting_relay_swimmers for the program's relay results,
      # extracts gender codes from swimmer_keys or phase3 data.
      #
      # Note that data_import_* tables won't be updated with the new correct key, code and ID:
      # only the SQL script will contain the proper values.
      #
      # == Params:
      # - program_key: program key pattern (e.g., "1-4X50SL-M120-X")
      #
      # == Returns:
      # 'M', 'F', or 'X' based on swimmer composition, or nil if computation fails
      #
      def compute_relay_gender_from_swimmers(program_key)
        # Query MRRs for this program pattern
        mrrs = GogglesDb::DataImportMeetingRelayResult.where('meeting_program_key LIKE ?', "#{program_key.split('-')[0..1].join('-')}-%")
        return nil if mrrs.empty?

        # Collect all swimmer genders from MRS records
        gender_codes = []
        mrrs.each do |mrr|
          mrr.data_import_meeting_relay_swimmers.each do |mrs|
            gender = self.class.extract_gender_from_swimmer_key(mrs.swimmer_key)
            gender ||= lookup_swimmer_gender_from_phase3(mrs.swimmer_key)
            gender_codes << gender if gender.present?
          end
        end

        return nil if gender_codes.empty?

        unique_genders = gender_codes.compact.uniq
        return 'F' if unique_genders == ['F']
        return 'M' if unique_genders == ['M']

        'X' # Mixed or indeterminate
      end

      # Looks up swimmer gender from phase3 data using swimmer_key.
      # Handles partial key matching (ignoring gender prefix).
      #
      # == Returns:
      # 'M' or 'F' if found, nil otherwise
      #
      def lookup_swimmer_gender_from_phase3(swimmer_key)
        return nil unless @phase3_data && swimmer_key.present?

        swimmers = @phase3_data.dig('data', 'swimmers') || []

        # Try exact match first
        swimmer = swimmers.find { |s| s['key'] == swimmer_key }
        return self.class.normalize_gender_code(swimmer['gender_type_code']) if swimmer&.dig('gender_type_code')

        # Build partial key for matching (|LAST|FIRST|YOB or LAST|FIRST|YOB)
        partial_key = self.class.normalize_to_partial_key(swimmer_key)
        return nil if partial_key.blank?

        # Find swimmers with matching partial key
        matching = swimmers.select do |s|
          s_partial = self.class.normalize_to_partial_key(s['key'])
          s_partial == partial_key
        end

        matching.find { |s| s['gender_type_code'].present? }&.dig('gender_type_code')&.then { |g| self.class.normalize_gender_code(g) }
      end
    end
  end
end

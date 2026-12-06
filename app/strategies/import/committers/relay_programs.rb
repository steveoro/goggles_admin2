# frozen_string_literal: true

module Import
  module Committers
    #
    # = RelayPrograms
    #
    # Phase 6 collaborator of Import::Committers::Main for the relay programs: the relay CategoryType of a staged
    # program code (#category_type_for) and the check of every relay program of the phase 5 file before the commit
    # writes anything (#preflight_errors).
    #
    # Phase 5 resolves the category and the gender of every relay (Import::RelayCategory, Import::RelayGender) and
    # stages it under a relay category code of the season; the commit never guesses them (no computation from the
    # staged relay swimmers): a relay program whose category is not a relay category of the season, or whose gender
    # is not 'M' / 'F' / 'X', refuses the commit.
    #
    # Built by Main for each use with the state of the commit at that moment (season and categories cache are known
    # only after Phase 1; the preflight builds the cache of the Phase 1 season).
    #
    # @author Steve A.
    #
    class RelayPrograms
      GENDER_CODES = %w[M F X].freeze
      # Relay programs named in the preflight error message.
      LISTED_PROGRAMS = 5

      # == Params:
      # - season_id: the season of the committed meeting
      # - categories_cache: the PdfResults::CategoriesCache of the season (or nil: built from season_id on demand)
      def initialize(season_id:, categories_cache:)
        @season_id = season_id
        @categories_cache = categories_cache
      end

      # The relay CategoryType (or cache snapshot, see PdfResults::CategoriesCache) of a staged program code: a relay
      # category code of the season, or a printed shorthand read the way Phase 5 reads it (Import::RelayCategory.code_for:
      # "M120", "80X"..., as older phase 5 files may hold); nil otherwise (never an individual category).
      def category_type_for(category_code)
        cache = categories_cache
        code, = Import::RelayCategory.code_for(category_code, cache) if cache
        code.present? ? cache[code] : nil
      end

      # Messages of the relay programs of +programs+ (the phase 5 'programs') that can't be committed: category not
      # a relay category of the season (see #category_type_for), gender not 'M' / 'F' / 'X'. Empty when all are fine.
      def preflight_errors(programs)
        failing = Array(programs).select { |program| program['relay'] == true }.reject { |program| committable?(program) }
        return [] if failing.empty?

        keys = failing.map { |program| program_key(program) }
        listed = keys.first(LISTED_PROGRAMS).join(', ')
        listed += " (and #{keys.size - LISTED_PROGRAMS} more)" if keys.size > LISTED_PROGRAMS
        ["#{failing.size} relay program(s) without a relay category or gender of season #{@season_id}: #{listed}. " \
         'Relay category unknown: use the result PDF or set the category in the source, then rebuild Phase 5']
      end

      private

      def categories_cache
        return @categories_cache if @categories_cache || defined?(@cache_built)

        @cache_built = true
        season = GogglesDb::Season.find_by(id: @season_id)
        @categories_cache = season ? PdfResults::CategoriesCache.cached_for(season) : nil
      end

      def committable?(program)
        GENDER_CODES.include?(program['gender_code'].to_s.strip.upcase) && category_type_for(program['category_code']).present?
      end

      def program_key(program)
        "#{program['session_order']}-#{program['event_code']}-#{program['category_code']}-#{program['gender_code']}"
      end
    end
  end
end

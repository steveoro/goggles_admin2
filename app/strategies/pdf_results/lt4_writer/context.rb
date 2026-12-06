# frozen_string_literal: true

module PdfResults
  class Lt4Writer
    #
    # = PdfResults::Lt4Writer::Context
    #
    # The season-dependent part of the writer: years of birth and category codes.
    #
    # - <tt>season_id</tt>: the season of the meeting;
    # - <tt>meeting_date</tt>: "YYYY-MM-DD" or +nil+ (the age reference of the computed categories);
    # - <tt>categories</tt>: a PdfResults::CategoriesCache (or any object answering #key?(code) and
    #   #find_category_for_age(age, relay:), and optionally #season); +nil+ builds the cache of the season lazily.
    #
    # A printed category is kept only when it is a code of the season; otherwise the category is computed from the
    # year(s) of birth, the same way Data-Fix does it (Import::CategoryComputer: individual ages use the FIN reference
    # year of the season, relay age sums the year of the race). +nil+ means "unresolved": never a guess.
    #
    class Context
      attr_reader :season_id, :meeting_date

      def initialize(season_id:, meeting_date:, categories: nil)
        @season_id = season_id
        @meeting_date = meeting_date
        @categories = categories
      end

      def season
        return @season if defined?(@season)

        @season = (@categories.season if @categories.respond_to?(:season)) || GogglesDb::Season.find_by(id: season_id)
      end

      def categories
        return @categories if @categories || defined?(@categories_built)

        @categories_built = true
        @categories = season ? PdfResults::CategoriesCache.cached_for(season) : nil
      end

      # Reference year for two-digit years of birth (the season's first year, as L2Converter#adjust_2digit_year).
      def reference_year
        @reference_year ||= season&.begin_date&.year || meeting_date.to_s[0, 4].to_i.nonzero? || Date.current.year
      end

      # Year of birth (Integer) from the printed text, or +nil+.
      def year(text)
        Tokens.year(text.to_s, reference_year:)
      end

      # [code, printed gender] of an individual result: the printed code when it belongs to the season, else the
      # category computed from +year+; code +nil+ when neither works.
      def individual_category(printed, year)
        code, gender = Tokens.category_and_gender(printed)
        code = nil unless code && valid?(code)
        [code || computed_individual(year), gender]
      end

      # [code, printed gender] of a relay result: the printed code (or age sum) when it belongs to the season, else
      # the category of the swimmers' age sum (+swimmer_keys+ carry the years); code +nil+ when neither works.
      def relay_category(printed, swimmer_keys)
        # "M120" / "M 80" (age sums printed with an 'M') read as the sums "120" / "80":
        code, gender = Tokens.category_and_gender(printed.to_s.strip.sub(/\AM\s?(?=\d{2,3}X?\z)/i, ''), relay: true)
        code = nil unless code && valid?(code)
        [code || computed_relay(swimmer_keys), gender]
      end

      private

      # Without the season's categories a code can't be checked: the printed (normalised) code is kept.
      def valid?(code)
        categories.nil? || categories.key?(code)
      end

      def computed_individual(year)
        return unless year && meeting_date && season && categories

        age = Import::CategoryComputer.individual_age(year_of_birth: year, meeting_date:, season:)
        age && categories.find_category_for_age(age, relay: false)&.first
      end

      def computed_relay(swimmer_keys)
        return unless swimmer_keys.any? && meeting_date && season && categories

        Import::CategoryComputer.compute_relay_category(swimmer_keys:, meeting_date:, season:, categories_cache: categories).last
      end
    end
  end
end

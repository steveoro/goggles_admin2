# frozen_string_literal: true

require 'tmpdir'

module PdfResults
  class CrawlComparison
    #
    # = PdfResults::CrawlComparison::Imported
    #
    # The crawl side of `rake pdf_results:compare_crawl imported=1`: a copy of a crawl LT4 as Data-Fix would store
    # it (backlog K5), so the comparison measures what an import from the crawl gives, not the raw crawl:
    # - the individual categories rewritten as DataFix::SourceResolver#normalize_lt4_result_categories would (the
    #   same DataFix::CategoryRecomputer options: a FICR crawl recomputed from the year of birth, blanks filled);
    #   (.categories_rule: the crawl's own are kept without a meeting date, or with no swimmers to recompute from);
    # - the individual ranks computed per event, category and gender by the one rank rule
    #   (Recompute::CompetitionRanking, Import::ResultOutcome for disqualified, out-of-race and no-show rows), as
    #   Phase 5 does (Import::Phase5Steps::ProgramRanks); a row without a valid time, or whose category is still blank
    #   (Phase 5 computes it from the year of birth), gets no rank (nil).
    # Relays are left as crawled. The given Hash is never changed.
    #
    module Imported
      module_function

      def call(crawl_lt4, season:)
        data = crawl_lt4.deep_dup
        data = with_categories(data, season) if categories_rule(data, season) == :recomputed
        Array(data['events']).reject { |event| event['relay'] == true }.each { |event| rank!(event, data['swimmers']) }
        data
      end

      # How .call sets the individual categories of +crawl_lt4+: :recomputed (by the season's rule, as Data-Fix
      # would), else why the crawl's own are kept: :no_swimmers (a crawl of relays only), :no_rule (nothing to
      # rewrite), :no_meeting_date.
      def categories_rule(crawl_lt4, season)
        return :no_swimmers unless DataFix::CategoryRecomputer.swimmers?(crawl_lt4)
        return :no_rule unless DataFix::SourceResolver.new.category_recompute_options(crawl_lt4, PdfResults::CategoriesCache.cached_for(season))

        meeting_date_of(crawl_lt4) ? :recomputed : :no_meeting_date
      end

      # The Season of a crawl: +season_id+ when given, else the name of the crawl's folder (results.*/<season id>/);
      # nil when none exists.
      def season_for(crawl_path, season_id = nil)
        id = season_id.presence || File.basename(File.dirname(File.expand_path(crawl_path.to_s)))
        GogglesDb::Season.find_by(id: id.to_i) if id.to_s.match?(/\A\d+\z/)
      end

      def with_categories(data, season)
        cache = PdfResults::CategoriesCache.cached_for(season)
        options = DataFix::SourceResolver.new.category_recompute_options(data, cache)
        meeting_date = meeting_date_of(data)
        Dir.mktmpdir('crawl_imported') do |dir|
          path = File.join(dir, 'crawl-lt4.json')
          File.write(path, JSON.generate(data))
          DataFix::CategoryRecomputer.new(source_path: path, season:, meeting_date:, categories_cache: cache, **options).call
          JSON.parse(File.read(path))
        end
      end

      def rank!(event, swimmers)
        blank, placed = Array(event['results']).partition { |result| result['category'].blank? }
        blank.each { |result| result['ranking'] = nil }
        placed.group_by { |result| [result['category'], gender_of(result, swimmers)] }.each_value { |rows| rank_group!(rows) }
      end

      def rank_group!(rows)
        ranks = Recompute::CompetitionRanking.call(rows.each_with_index.map { |row, index| entry(row, index) })
        rows.each_with_index { |row, index| row['ranking'] = ranks[index].to_i.positive? ? ranks[index] : nil }
      end

      def entry(row, index)
        time = PdfResults::Tokens.timing_hundredths(row['timing']).to_i
        outcome = Import::ResultOutcome.new(row, timed: time.positive?)
        [index, time, !outcome.disqualified? && !outcome.out_of_race? && time.positive?]
      end

      def gender_of(result, swimmers)
        gender = result['gender'].presence
        gender ||= swimmers[result['swimmer']]&.dig('gender') if swimmers.is_a?(Hash)
        gender.to_s.upcase.first
      end

      def meeting_date_of(data)
        raw = data['dates'].to_s.split(',').first.presence || data['meeting_date']
        Date.parse(raw.to_s) if raw.present?
      rescue Date::Error
        nil
      end
    end
  end
end

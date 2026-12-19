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
    # - the individual ranks computed per event, category and gender by the one rank rule
    #   (Recompute::CompetitionRanking, Import::ResultOutcome for disqualified, out-of-race and no-show rows), as
    #   Phase 5 does (Import::Phase5Steps::ProgramRanks); a row without a valid time gets no rank (nil).
    # Relays are left as crawled. The given Hash is never changed.
    #
    module Imported
      module_function

      def call(crawl_lt4, season:)
        data = with_categories(crawl_lt4.deep_dup, season)
        Array(data['events']).reject { |event| event['relay'] == true }.each { |event| rank!(event, data['swimmers']) }
        data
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
        return data unless options && meeting_date

        Dir.mktmpdir('crawl_imported') do |dir|
          path = File.join(dir, 'crawl-lt4.json')
          File.write(path, JSON.generate(data))
          DataFix::CategoryRecomputer.new(source_path: path, season:, meeting_date:, categories_cache: cache, **options).call
          JSON.parse(File.read(path))
        end
      end

      def rank!(event, swimmers)
        results = Array(event['results'])
        results.group_by { |result| [result['category'], gender_of(result, swimmers)] }.each_value do |rows|
          ranks = Recompute::CompetitionRanking.call(rows.each_with_index.map { |row, index| entry(row, index) })
          rows.each_with_index { |row, index| row['ranking'] = ranks[index].to_i.positive? ? ranks[index] : nil }
        end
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

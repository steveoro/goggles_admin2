# frozen_string_literal: true

module ExternalWatch
  module Sites
    #
    # = ExternalWatch::Sites::GoAndSwim
    #
    # The Go&Swim public event list (https://risultati.goandswim.it/GasRestApi/publicevent/geteventlist, behind the
    # site's home page): one request answers every event since 2016, each with its season ('26-27'); only those of
    # the season are kept. The list has no place ('location' is '-'). Seasons 24-25 and 25-26 held exactly 100 events
    # in December 2026: the list may be capped (ExternalWatch::Run notes a season with exactly CAP_HINT events).
    # (0.20.40) An empty list, or one whose season keys all have another format, is an error (the site changed): never
    # a quiet season with no events.
    #
    class GoAndSwim
      SITE = 'goandswim'
      LIST_URL = 'https://risultati.goandswim.it/GasRestApi/publicevent/geteventlist'
      RESULTS_URL = 'https://risultati.goandswim.it/evento/%<id>s'
      CAP_HINT = 100
      SEASON_KEY = /\A\d{2}-\d{2}\z/

      def initialize(http: Http)
        @http = http
      end

      # The season key of +season+ ('26-27' for 2026-27).
      def self.season_key(season)
        format('%<from>02d-%<to>02d', from: season.begin_date.year % 100, to: season.end_date.year % 100)
      end

      def listings(season)
        json, error = @http.get_json(LIST_URL)
        return SiteResult.failed("Go&Swim: #{error}") if error
        return SiteResult.failed('Go&Swim: unexpected answer (not a list)') unless json.is_a?(Array)

        entries = json.grep(Hash)
        problem = list_problem(entries)
        return SiteResult.failed("Go&Swim: #{problem}") if problem

        key = self.class.season_key(season)
        SiteResult.new(listings: entries.select { |entry| entry['swimSeasonId'].to_s == key }.filter_map { |entry| listing_of(entry, key) }
                                        .uniq(&:external_id), error: nil)
      end

      private

      def list_problem(entries)
        return 'empty list' if entries.empty?

        'unexpected season keys (none like 26-27)' if entries.none? { |entry| entry['swimSeasonId'].to_s.match?(SEASON_KEY) }
      end

      def listing_of(entry, key)
        id = entry['eventId'].to_s.strip
        title = entry['eventDescription'].to_s.strip
        first = parse_date(entry['startDate'])
        return unless id.match?(/\A\w+\z/) && title.present? && first

        last = parse_date(entry['endDate'])
        Listing.new(site: SITE, external_id: id, title:, first_date: first, last_date: last && last >= first ? last : first,
                    town: nil, url: format(RESULTS_URL, id:), season_key: key)
      end

      def parse_date(text)
        Date.iso8601(text.to_s[0, 10])
      rescue ArgumentError, TypeError
        nil
      end
    end
  end
end

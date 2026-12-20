# frozen_string_literal: true

module ExternalWatch
  module Sites
    #
    # = ExternalWatch::Sites::Ficr
    #
    # The FICR swimming schedule (the list behind https://nuoto.ficr.it/#/NUO/generalschedule/<year>/*/*): one request
    # per publication year, the two years of the season (2026 and 2027 for 2026-27), every event of every organiser
    # (lifesaving and youth meets too: the matcher drops what has no FIN row). An event keeps its place in the season
    # when its first day falls between the season's begin and end dates.
    #
    # The titles and places come double-encoded (UTF-8 read as Latin-1: '25Â°Trofeo Master CittÃ  di ...'): they are
    # decoded once more when that gives valid UTF-8. The place line holds the town and both dates
    # ('Noci,  Dal 22/11/2026 al 22/11/2026'); without them, the first date ('Data') is both. (0.20.40) When 'Data' falls
    # outside the place dates, the listing spans both (the matcher then sees either day; a span longer than
    # Matcher::MAX_SURE_DAYS is never sure).
    #
    class Ficr
      SITE = 'ficr'
      LIST_URL = 'https://apinuoto.ficr.it/NUO/mpcache-30/get/schedule/%<year>d/*/*'
      RESULTS_URL = 'https://nuoto.ficr.it/#/NUO/programma/%<title>s/%<year>s/%<team>s/%<meeting>s'
      DATES = %r{Dal (\d{2}/\d{2}/\d{4}) al (\d{2}/\d{2}/\d{4})}

      # The text decoded once more when it reads as UTF-8 seen through Latin-1 ('CittÃ ' => 'Città'); else as it is.
      def self.decoded(text)
        value = text.to_s
        return value unless value.match?(/[ÃÂ]/)

        again = value.encode('ISO-8859-1').force_encoding('UTF-8')
        again.valid_encoding? ? again : value
      rescue EncodingError
        value
      end

      def initialize(http: Http)
        @http = http
      end

      # SiteResult of the +season+ (begin_date, end_date): every year answered, or an error naming the year.
      def listings(season)
        years = [season.begin_date.year, season.end_date.year].uniq
        listings = []
        years.each do |year|
          entries, error = entries_of(year)
          return SiteResult.failed("FICR #{year}: #{error}") if error

          listings.concat(entries.filter_map { |entry| listing_of(entry, season) })
        end
        SiteResult.new(listings: listings.uniq(&:external_id), error: nil)
      end

      private

      def entries_of(year)
        json, error = @http.get_json(format(LIST_URL, year:))
        return [nil, error] if error
        return [nil, 'unexpected answer (no data list)'] unless json.is_a?(Hash) && json['data'].is_a?(Array)

        [json['data'].grep(Hash), nil]
      end

      # The Listing of +entry+, nil when unreadable or out of the +season+ (told by the place's first date, or 'Data'
      # without place dates: a 'Data' outside the place dates only widens the listing, final review of 0.20.40).
      def listing_of(entry, season) # rubocop:disable Metrics/AbcSize
        year, team, meeting = entry.values_at('Year', 'TeamCode', 'ID').map { |value| value.to_s.strip }
        return unless [year, team, meeting].all? { |value| value.match?(/\A\d+\z/) }

        title = self.class.decoded(entry['Description']).strip
        place = self.class.decoded(entry['Place'])
        first, last, held_from = dates_of(place, entry['Data'])
        return if title.empty? || first.nil? || !held_from.between?(season.begin_date, season.end_date)

        Listing.new(site: SITE, external_id: "#{year}/#{team}/#{meeting}", title:, first_date: first, last_date: last,
                    town: place.split(',').first.to_s.strip.presence, season_key: year,
                    url: format(RESULTS_URL, title: ERB::Util.url_encode(title), year:, team:, meeting:))
      end

      # [first, last, held_from]: the listing's span (the place dates widened to 'Data') and the place's first date.
      def dates_of(place, first_text)
        match = place.match(DATES)
        first = parse_date(match ? match[1] : first_text)
        last = match ? parse_date(match[2]) : first
        last = first unless last && first && last >= first
        data = parse_date(first_text)
        return [first, last, first] unless data && first

        [[first, data].min, [last, data].max, first]
      end

      def parse_date(text)
        Date.strptime(text.to_s.strip, '%d/%m/%Y')
      rescue ArgumentError, TypeError
        nil
      end
    end
  end
end

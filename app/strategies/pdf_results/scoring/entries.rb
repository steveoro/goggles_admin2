# frozen_string_literal: true

module PdfResults
  module Scoring
    #
    # = PdfResults::Scoring::Entries
    #
    # Flattens the results of an LT4 hash into what the comparer needs (used by Scoring): one Hash per result, grouped by
    # event code only ('100SL', '4X50MI'; the length and stroke when the code is missing). The gender bucket of the
    # event is kept on each entry (+:bucket+) but is no part of the key: the crawlers file every FICR event as 'X'
    # while an extraction splits a mixed event by the gender of its swimmers.
    #
    # Entry keys: +:raw+, +:relay+, +:name+ (normalised "last first"), +:year+, +:gender+ ('F' | 'M' | nil), +:team+,
    # +:relay_key+ (a relay: its relay name, else its team; normalised as the team), +:category+, +:time+ (hundredths),
    # +:rank+ (an Integer when printed as digits), +:dsq+, +:laps+ ({ metres => hundredths }), +:bucket+, +:label+.
    #
    # The normalisers are local, deliberately independent of PdfResults::Tokens (the scoring must not share the
    # extractor's reading of a value).
    #
    module Entries
      GENDERS = %w[F M].freeze

      module_function

      # { code => [entry, ...] } of the results of +lt4+ (a parsed LT4 hash with string keys).
      def by_code(lt4)
        dict = lt4['swimmers'].is_a?(Hash) ? lt4['swimmers'] : {}
        Array(lt4['events']).each_with_object({}) do |event, memo|
          code = event_code(event)
          bucket = event['eventGender'].to_s.strip.upcase
          Array(event['results']).each do |result|
            (memo[code] ||= []) << describe(result, dict, relay: relay?(event, result), bucket:)
          end
        end
      end

      def event_code(event)
        code = event['eventCode'].to_s.strip.upcase
        code.empty? ? "#{event['eventLength']}#{event['eventStroke']}".upcase.delete(' ') : code
      end

      def relay?(event, result)
        event['relay'] == true || result['relay'] == true || (result['swimmer'].nil? && !result['relay_name'].nil?)
      end

      def describe(result, dict, relay:, bucket:)
        info = relay ? {} : swimmer_info(result['swimmer'], dict)
        team = result['team'].to_s.presence || result['relay_name'].to_s
        identity(result, info, relay).merge(
          raw: result, relay:, bucket:, team: norm_team(team), category: result['category'].to_s.strip.upcase,
          relay_key: (relay_key(result, team) if relay), time: norm_timing(result['timing']), rank: norm_rank(result['ranking']),
          dsq: result['disqualified'] == true, laps: laps_of(result), label: label_for(result, info, team, relay)
        )
      end

      def identity(result, info, relay)
        { name: norm_name("#{info[:last]} #{info[:first]}"), year: info[:year], gender: (gender_of(result, info) unless relay) }
      end

      # The relay name when one is printed, else the team (normalised as a team).
      def relay_key(result, team) = norm_team(result['relay_name'].to_s.strip.presence || team)

      def label_for(result, info, team, relay)
        who = relay ? "relay #{result['relay_name'].to_s.strip.presence || team} #{result['category']}" : "#{info[:last]} #{info[:first]} #{info[:year]} #{team}"
        "#{who.squeeze(' ').strip} #{result['timing']}".strip
      end

      # { last:, first:, year:, gender: } from the dictionary entry or, failing that, from the key 'G|LAST|FIRST|YEAR|TEAM'
      # (the gender part may be empty or missing altogether on the candidate side; an LT2 dictionary converted to LT4,
      # the FIN crawl working copies, has no 'lastName': 'complete_name', 'year_of_birth', 'gender_type').
      def swimmer_info(key, dict)
        entry = dict[key]
        key_gender = key.to_s.split('|', -1).first if key.to_s.count('|') >= 4
        return key_info(key, key_gender) unless entry.is_a?(Hash) && entry.key?('lastName')

        { last: entry['lastName'], first: entry['firstName'], year: entry['year']&.to_i, gender: entry['gender'] || key_gender }
      end

      # { last:, first:, year:, gender: } parsed from the key alone.
      def key_info(key, key_gender)
        parts = key.to_s.split('|', -1)
        parts.shift if parts.size >= 5 || (parts.size == 4 && parts.first.to_s.match?(/\A[MFX]?\z/) && parts[3].to_s !~ /\A\d{4}\z/)
        { last: parts[0], first: parts[1], year: parts[2].to_s[/\A\d{4}\z/]&.to_i, gender: key_gender }
      end

      # 'F' | 'M' from the result, else the swimmer entry or key; nil when neither says.
      def gender_of(result, info)
        [result['gender'], info[:gender]].map { |value| value.to_s.strip.upcase }.find { |value| GENDERS.include?(value) }
      end

      def laps_of(result)
        Array(result['laps']).each_with_object({}) do |lap, memo|
          length = lap['distance'].to_s[/\d+/]
          memo[length.to_i] = norm_timing(lap['timing']) if length
        end
      end

      def norm_name(text)
        text.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').downcase.gsub(/[^a-z0-9]+/, ' ').strip
      end

      # A rank printed as a string ("1": the FIN crawl working copies) as an Integer; any other value as it is.
      def norm_rank(value) = value.is_a?(String) && value.strip.match?(/\A\d+\z/) ? value.strip.to_i : value

      # Case and whitespace only (the PDF prints teams in capitals, the site in its own casing).
      def norm_team(text)
        text.to_s.downcase.gsub(/\s+/, ' ').strip
      end

      # '4'43.38', '1:09.97', '01:34.51', '34.18' => hundredths as Integer; unparsable text is returned stripped.
      def norm_timing(text)
        str = text.to_s.strip
        return nil if str.empty?

        m = str.match(/\A(?:(\d+)\s*[':.]\s*)?(\d{1,2})\s*[.,]\s*(\d{1,2})\z/)
        return str unless m

        hundredths = m[3].ljust(2, '0').to_i
        (((m[1].to_i * 60) + m[2].to_i) * 100) + hundredths
      end
    end
  end
end

# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::PdfRows
    #
    # The results of an LT4 hash (the output of PdfResults::Extraction, string keys) as comparison entries (Hashes with
    # symbol keys), individual results and relays apart, in document order.
    #
    # Common keys: +:side+ (:pdf), +:uid+, +:relay+, +:event+ (the event code: '100SL', '4X50SL'; the gender is no part
    # of it), +:ranks+ (the event's "ranks" marker: 'heat' | 'event' | nil), +:gender+ ('F' | 'M' | 'X' for relays |
    # nil), +:team+, +:category+ (code or nil), +:time+ (hundredths or nil), +:rank+ (Integer or nil), +:dsq+,
    # +:notes+ (the printed DSQ label, or the printed marker of a no-show), +:out_of_race+ (the last three as Data-Fix
    # stores them: Import::ResultOutcome), +:points+ (standard points or nil).
    #
    # Individual results add +:name+ ("LAST FIRST" as printed), +:year+, +:swimmer_key+ (the LT4 swimmer key of the
    # row) and +:laps+ ({ metres => cumulative hundredths }); relays add +:relay_name+ and +:legs+ ([{ order:, name:,
    # year:, delta:, cum: }], one per printed member, in relay order).
    #
    class PdfRows
      attr_reader :individuals, :relays, :rank_scopes

      # +lt4+: the parsed LT4 hash.
      def initialize(lt4)
        @dict = lt4['swimmers'].is_a?(Hash) ? lt4['swimmers'] : {}
        @individuals = []
        @relays = []
        @rank_scopes = {}
        Array(lt4['events']).each { |event| add_event(event) }
      end

      private

      def add_event(event)
        code = Scoring::Entries.event_code(event)
        ranks = event['ranks'].presence&.to_s
        @rank_scopes["#{code} #{event['eventGender']}".strip] = ranks if ranks
        Array(event['results']).each do |result|
          base = common(result, code, ranks)
          if Scoring::Entries.relay?(event, result)
            @relays << base.merge(relay_fields(result))
          else
            @individuals << base.merge(individual_fields(result))
          end
        end
      end

      # (+:dsq+, +:notes+ and +:out_of_race+ as Data-Fix stores them, Import::ResultOutcome: the report compares the DB
      # with what a re-import writes, so a no-show stored as disqualified by an older import is a difference.)
      def common(result, code, ranks)
        time = timing(result['timing'])
        outcome = Import::ResultOutcome.new(result, timed: !time.nil?)
        {
          side: :pdf, uid: "pdf-#{@individuals.size + @relays.size}", event: code, ranks:, team: text(result['team']),
          category: text(result['category'])&.upcase, time:, rank: rank(result['ranking']),
          dsq: outcome.disqualified?, notes: text(outcome.notes), out_of_race: outcome.out_of_race?, points: points(result['standard_points'])
        }
      end

      def individual_fields(result)
        info = Scoring::Entries.swimmer_info(result['swimmer'], @dict)
        {
          relay: false, name: "#{info[:last]} #{info[:first]}".squish, year: info[:year], swimmer_key: result['swimmer'].to_s.presence,
          gender: gender(result['gender']) || gender(info[:gender]), laps: laps(result)
        }
      end

      def relay_fields(result)
        legs = Array(result['laps']).each_with_index.map do |lap, idx|
          info = Scoring::Entries.swimmer_info(lap['swimmer'], @dict)
          { order: idx + 1, name: "#{info[:last]} #{info[:first]}".squish, year: info[:year], delta: timing(lap['delta']),
            cum: timing(lap['timing']) }
        end
        relay_gender = result['gender'].to_s.strip.upcase
        { relay: true, relay_name: text(result['relay_name']), gender: (relay_gender if %w[F M X].include?(relay_gender)), legs: }
      end

      # { metres => cumulative hundredths } (a lap without a readable cumulative time is left out).
      def laps(result)
        Array(result['laps']).each_with_object({}) do |lap, memo|
          length = lap['distance'].to_s[/\d+/]&.to_i
          cum = timing(lap['timing'])
          memo[length] = cum if length && cum
        end
      end

      def timing(value)
        hundredths = Scoring::Entries.norm_timing(value)
        hundredths.is_a?(Integer) && hundredths.positive? ? hundredths : nil
      end

      def rank(value)
        value.to_s.match?(/\A\d+\z/) ? value.to_i : nil
      end

      def points(value)
        number = value.to_s.tr(',', '.').to_f
        number.positive? ? number : nil
      end

      def gender(value)
        str = value.to_s.strip.upcase
        %w[F M].include?(str) ? str : nil
      end

      def text(value)
        value.to_s.squish.presence
      end
    end
  end
end

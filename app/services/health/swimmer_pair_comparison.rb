# frozen_string_literal: true

module Health
  #
  # = Health::SwimmerPairComparison
  #
  # Side-by-side comparison of two swimmers flagged as possible duplicates (check 'swimmers.possible_duplicates'): their
  # badges season by season (team, city, result count), the meetings where both have results and the races both swam
  # (same meeting event). Seasons compared: the WINDOW latest FIN Master seasons, the season of the finding, and the older
  # FIN Master seasons in which both swimmers hold a badge (an old typo row often has its only badge there).
  # Read-only on the primary DB; batched (a handful of queries for any number of pairs), so the check stores the verdict
  # of every pair of a season run while the finding pages compute the full table live (the result counts grow with every
  # meeting: storing them would change the payload digest and re-open acknowledged findings).
  #
  # == Verdicts (VERDICTS, first match wins)
  # - same_results: they swam the same races, always with the same time (the same results imported twice);
  # - different_people: they swam the same race (a meeting event) with different times;
  # - same_person: both badged on the same team in the same season (in different meetings);
  # - different_teams: both badged in the same season, never on a common team;
  # - same_team_other_seasons: a common team, but in different seasons only;
  # - unclear: none of the above (e.g. one of the two has no badge in the seasons compared).
  #
  # == Usage
  #   Health::SwimmerPairComparison.for_pairs([[12, 34], [56, 78]], season_id: 262) # => { [12, 34] => Result, ... }
  #   Health::SwimmerPairComparison.for_pair(12, 34, season_id: 262)                # => Result or nil
  #
  class SwimmerPairComparison # rubocop:disable Metrics/ClassLength
    CHECK_KEY = 'swimmers.possible_duplicates'
    # Latest FIN Master seasons compared.
    WINDOW = 15
    VERDICTS = %w[same_results different_people same_person different_teams same_team_other_seasons unclear].freeze

    SeasonInfo = Data.define(:id, :header_year, :begin_date, :type_code)

    # The window: the FIN seasons (newest first) and the season of the finding when it is not among them.
    Window = Data.define(:fin_seasons, :extra_season) do
      def seasons = (fin_seasons + [extra_season]).compact.sort_by(&:begin_date).reverse
      def ids = seasons.map(&:id)
      def newest = fin_seasons.first
      def oldest = fin_seasons.last
    end

    SwimmerInfo = Data.define(:id, :name, :year)
    BadgeInfo = Data.define(:id, :team_id, :team_name, :city, :results)

    # One season: +badges+ is a pair of BadgeInfo arrays (first swimmer, second swimmer).
    Row = Data.define(:season, :badges, :shared_meetings, :clashes, :same_time_clashes) do
      def both? = badges.all?(&:any?)
      def common_team_ids = badges.first.map(&:team_id) & badges.last.map(&:team_id)
      def different_time_clashes = clashes - same_time_clashes

      # :same_team, :different_teams (both badged, no common team) or :one_only.
      def relation
        return :one_only unless both?

        common_team_ids.any? ? :same_team : :different_teams
      end
    end

    # +verdict_seasons+: the seasons behind the verdict (SeasonInfo), for the reason line.
    Result = Data.define(:swimmers, :rows, :window, :verdict, :verdict_seasons) do
      # True for a row older than the window (listed because both swimmers hold a badge in it).
      def older?(row) = window.ids.exclude?(row.season.id)
    end

    # (one result of a swimmer: the meeting event and the timing in hundredths, nil when zero)
    Presence = Data.define(:swimmer_id, :season_id, :meeting_id, :event_id, :timing)

    MEETING_JOINS = <<~SQL.squish
      INNER JOIN meeting_events me ON me.id = mp.meeting_event_id
      INNER JOIN meeting_sessions ms ON ms.id = me.meeting_session_id
      INNER JOIN meetings m ON m.id = ms.meeting_id
    SQL
    private_constant :MEETING_JOINS

    class << self
      # { [id1, id2] => Result } for each pair of swimmer ids (pairs with a missing swimmer are left out).
      def for_pairs(pairs, season_id:)
        new(pairs, season_id:).call
      end

      # The Result of one pair (ids in any order), or nil when one of the two swimmers no longer exists.
      def for_pair(id1, id2, season_id:)
        pair = [id1.to_i, id2.to_i].sort
        for_pairs([pair], season_id:)[pair]
      end

      # The Window of a finding season: the WINDOW latest FIN Master seasons, plus +season_id+ when not among them.
      def window(season_id)
        fin = season_infos(GogglesDb::Season.unscoped.where(season_type_id: GogglesDb::SeasonType::MAS_FIN_ID)
                                            .order(begin_date: :desc, id: :desc).limit(WINDOW))
        extra = season_infos(GogglesDb::Season.unscoped.where(id: season_id)).first if fin.none? { |season| season.id == season_id.to_i }
        Window.new(fin_seasons: fin, extra_season: extra)
      end

      # SeasonInfo rows of a Season relation.
      def season_infos(relation)
        relation.joins('LEFT JOIN season_types ON season_types.id = seasons.season_type_id')
                .pluck('seasons.id', 'seasons.header_year', 'seasons.begin_date', 'season_types.code')
                .map { |id, header_year, begin_date, code| SeasonInfo.new(id:, header_year:, begin_date:, type_code: code) }
      end
    end

    # == Params:
    # - pairs: Array of [swimmer_id, swimmer_id];
    # - season_id: the season of the finding (always compared).
    def initialize(pairs, season_id:)
      @pairs = pairs.map { |pair| pair.map(&:to_i).sort }.uniq
      @season_id = season_id
    end

    def call
      return {} if @pairs.empty?

      @window = self.class.window(@season_id)
      ids = @pairs.flatten.uniq
      @swimmers = load_swimmers(ids)
      @badges = load_badges(ids)
      @seasons = @window.seasons.index_by(&:id).merge(older_seasons.index_by(&:id))
      @presence = load_presence(ids)
      @pairs.each_with_object({}) do |pair, memo|
        result = compare(pair)
        memo[pair] = result if result
      end
    end

    private

    # { id => SwimmerInfo }
    def load_swimmers(ids)
      GogglesDb::Swimmer.unscoped.where(id: ids).pluck(:id, :complete_name, :year_of_birth)
                        .to_h { |id, name, year| [id, SwimmerInfo.new(id:, name:, year:)] }
    end

    # { [swimmer_id, season_id] => [BadgeInfo] }: the badges of the window seasons and of every FIN Master season, with
    # the team name and city and the result count.
    def load_badges(ids)
      rows = GogglesDb::Badge.unscoped.where(swimmer_id: ids)
                             .joins('INNER JOIN seasons ON seasons.id = badges.season_id')
                             .joins('LEFT JOIN teams ON teams.id = badges.team_id LEFT JOIN cities ON cities.id = teams.city_id')
                             .where('seasons.season_type_id = ? OR badges.season_id IN (?)', GogglesDb::SeasonType::MAS_FIN_ID, @window.ids)
                             .order('badges.id')
                             .pluck('badges.id', 'badges.swimmer_id', 'badges.season_id', 'badges.team_id', 'teams.editable_name',
                                    'teams.name', 'cities.name')
      counts = result_counts(rows.map(&:first))
      rows.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(id, swimmer_id, season_id, team_id, editable, name, city), memo|
        memo[[swimmer_id, season_id]] << BadgeInfo.new(id:, team_id:, team_name: editable.presence || name, city:, results: counts[id].to_i)
      end
    end

    # { badge_id => individual results + relay swims }
    def result_counts(badge_ids)
      return {} if badge_ids.empty?

      mirs = GogglesDb::MeetingIndividualResult.unscoped.where(badge_id: badge_ids).group(:badge_id).count
      mrss = GogglesDb::MeetingRelaySwimmer.unscoped.where(badge_id: badge_ids).group(:badge_id).count
      mirs.merge(mrss) { |_id, count1, count2| count1 + count2 }
    end

    # SeasonInfo of the seasons older than the window in which both swimmers of a pair hold a badge.
    def older_seasons
      ids = @pairs.flat_map { |pair| older_season_ids(pair) }.uniq
      ids.empty? ? [] : self.class.season_infos(GogglesDb::Season.unscoped.where(id: ids))
    end

    def older_season_ids(pair)
      @badge_season_ids ||= @badges.keys.group_by(&:first).transform_values { |keys| keys.map(&:last) }
      season_ids = pair.map { |id| @badge_season_ids.fetch(id, []) }
      (season_ids.first & season_ids.last) - @window.ids
    end

    # { [swimmer_id, season_id] => [Presence] } (individual results and relay swims of the seasons compared)
    def load_presence(ids)
      mirs = GogglesDb::MeetingIndividualResult.unscoped.where(swimmer_id: ids)
                                               .joins("INNER JOIN meeting_programs mp ON mp.id = meeting_individual_results.meeting_program_id #{MEETING_JOINS}")
                                               .where(m: { season_id: @seasons.keys })
                                               .pluck('meeting_individual_results.swimmer_id', 'm.season_id', 'm.id', 'me.id',
                                                      'meeting_individual_results.minutes', 'meeting_individual_results.seconds',
                                                      'meeting_individual_results.hundredths')
      mrss = GogglesDb::MeetingRelaySwimmer.unscoped.where(swimmer_id: ids)
                                           .joins('INNER JOIN meeting_relay_results mrr ON mrr.id = meeting_relay_swimmers.meeting_relay_result_id')
                                           .joins("INNER JOIN meeting_programs mp ON mp.id = mrr.meeting_program_id #{MEETING_JOINS}")
                                           .where(m: { season_id: @seasons.keys })
                                           .pluck('meeting_relay_swimmers.swimmer_id', 'm.season_id', 'm.id', 'me.id',
                                                  'meeting_relay_swimmers.minutes', 'meeting_relay_swimmers.seconds',
                                                  'meeting_relay_swimmers.hundredths')
      (mirs + mrss).map { |swimmer_id, season_id, meeting_id, event_id, *timing| presence(swimmer_id, season_id, meeting_id, event_id, timing) }
                   .group_by { |row| [row.swimmer_id, row.season_id] }
    end

    def presence(swimmer_id, season_id, meeting_id, event_id, timing)
      minutes, seconds, hundredths = timing.map(&:to_i)
      total = (((minutes * 60) + seconds) * 100) + hundredths
      Presence.new(swimmer_id:, season_id:, meeting_id:, event_id:, timing: total.positive? ? total : nil)
    end

    def compare(pair)
      swimmers = pair.map { |id| @swimmers[id] }
      return unless swimmers.all?

      seasons = (@window.seasons + older_season_ids(pair).map { |id| @seasons[id] }).compact.sort_by(&:begin_date).reverse
      rows = seasons.filter_map { |season| season_row(pair, season) }
      verdict, verdict_seasons = verdict_for(rows)
      Result.new(swimmers:, rows:, window: @window, verdict:, verdict_seasons:)
    end

    # The Row of one season, or nil when neither swimmer has a badge or a result in it.
    def season_row(pair, season)
      badges = pair.map { |id| @badges.fetch([id, season.id], []) }
      presences = pair.map { |id| @presence.fetch([id, season.id], []) }
      return if badges.none?(&:any?) && presences.none?(&:any?)

      Row.new(season:, badges:, **overlap(*presences))
    end

    # The meetings both swam, the events both swam (clashes) and those with the same time, from the two Presence lists.
    def overlap(first, second)
      events = [first, second].map { |rows| rows.group_by(&:event_id).transform_values { |list| list.filter_map(&:timing) } }
      clash_ids = events.first.keys & events.last.keys
      { shared_meetings: (first.map(&:meeting_id) & second.map(&:meeting_id)).size, clashes: clash_ids.size,
        same_time_clashes: clash_ids.count { |event_id| events.first[event_id].intersect?(events.last[event_id]) } }
    end

    # [verdict, [SeasonInfo]]
    def verdict_for(rows)
      clash_rows = rows.select { |row| row.clashes.positive? }
      return clash_verdict(clash_rows) if clash_rows.any?

      { same_team: 'same_person', different_teams: 'different_teams' }.each do |relation, verdict|
        matching = rows.select { |row| row.relation == relation }
        return [verdict, matching.map(&:season)] if matching.any?
      end
      other_seasons_verdict(rows)
    end

    # Same race with a different time somewhere: two people; always the same time: the same results twice.
    def clash_verdict(clash_rows)
      different = clash_rows.select { |row| row.different_time_clashes.positive? }
      different.any? ? ['different_people', different.map(&:season)] : ['same_results', clash_rows.map(&:season)]
    end

    # A team in common in different seasons, else unclear.
    def other_seasons_verdict(rows)
      team_ids = [0, 1].map { |index| rows.flat_map { |row| row.badges[index].map(&:team_id) }.uniq }
      common = team_ids.first & team_ids.last
      return ['unclear', []] if common.empty?

      ['same_team_other_seasons', rows.select { |row| row.badges.flatten.any? { |badge| common.include?(badge.team_id) } }.map(&:season)]
    end
  end
end

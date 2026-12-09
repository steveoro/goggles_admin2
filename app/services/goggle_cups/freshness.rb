# frozen_string_literal: true

module GoggleCups
  #
  # = GoggleCups::Freshness
  #
  # (0.20.10) Is the stored ranking of a GoggleCup still the one its results give?
  #
  # 'goggle_cups.ranking_data' is a snapshot written only by the API compute (POST goggle_cup_manage/:id/compute) and
  # copied locally: nothing recomputes it after new results are imported, and nothing said it was out of date. This
  # check runs the same calculator in memory on the local DB (GogglesDb::GogglesCup::RankingCalculator, with the swimmer
  # list and the "no duplicated events" switch stored with the ranking, the cup's championship year as base year, reset
  # afterwards) and compares it with the stored one (GoggleCupRanking::DataDeserializer): per swimmer, the top results
  # (result id and score). It never writes and never calls the API.
  #
  # Result:
  # - stale?: some swimmer's top results differ; changed_swimmers: their ids;
  # - new_meetings: the meetings (Meeting: id, name, date) that appear in the new top results and not in the stored ones;
  # - unpushed_meetings: those whose commit script is not on production yet (Outbox registry, states pending, held,
  #   pushing, in doubt or sent): the API compute reads production, so they must be pushed (and applied) first.
  #
  class Freshness
    Meeting = Data.define(:id, :name, :date)

    Result = Data.define(:cup_id, :stale, :changed_swimmers, :new_meetings, :unpushed_meetings, :checked_at) do
      def stale? = stale
      # True when a recompute on the API would give the local ranking.
      def recompute_ready? = stale && unpushed_meetings.empty?
    end

    # Outbox states of a script whose changes production may not have yet.
    NOT_ON_PRODUCTION_STATES = (Ops::SqlScript::NEEDS_PUSH_STATES + %w[sent]).freeze

    # - cup: a GogglesDb::GoggleCup.
    def initialize(cup, now: Time.current)
      @cup = cup
      @now = now
    end

    # The Result, or nil for a cup without a stored ranking.
    def call
      return nil if @cup.ranking_data.blank?

      stored = GogglesDb::GoggleCupRanking::DataDeserializer.new(@cup).call
      fresh = computed_ranking
      changed = changed_swimmers(stored, fresh)
      new_meetings = (meetings_of(fresh) - meetings_of(stored)).sort_by { |meeting| [meeting.date.to_s, meeting.id] }
      Result.new(cup_id: @cup.id, stale: changed.any?, changed_swimmers: changed, new_meetings:,
                 unpushed_meetings: unpushed(new_meetings), checked_at: @now)
    end

    # The swimmer ids and the "no duplicated events" switch the stored ranking was computed with.
    def stored_settings
      data = stored_data
      ids = Array(data['swimmer_ids']).presence || @cup.swimmer_ids_array
      { swimmer_ids: Array(ids).map(&:to_i), no_duplicated_events: data['no_duplicated_events'] == true }
    end

    private

    def stored_data
      @stored_data ||= begin
        raw = @cup.ranking_data
        data = raw.is_a?(String) ? JSON.parse(raw) : raw
        data.is_a?(Hash) ? data : {}
      rescue JSON::ParserError
        {}
      end
    end

    def computed_ranking
      settings = stored_settings
      GogglesDb::AbstractBestResult.with_base_year(@cup.season_year)
      GogglesDb::GogglesCup::RankingCalculator.new(team_id: @cup.team_id, **settings).call
    ensure
      GogglesDb::AbstractBestResult.with_base_year(nil)
    end

    # Ids of the swimmers whose top results (result id, score) differ between the two rankings.
    def changed_swimmers(stored, fresh)
      before = signatures(stored)
      after = signatures(fresh)
      (before.keys | after.keys).reject { |id| before[id] == after[id] }.sort
    end

    def signatures(entries)
      entries.to_h do |entry|
        rows = Array(entry[:top_rows]).map { |top| [field(top[:row], :meeting_individual_result_id).to_i, top[:row_score].to_f.round(2)] }
        [entry[:swimmer_id].to_i, rows.sort]
      end
    end

    def meetings_of(entries)
      entries.flat_map { |entry| Array(entry[:top_rows]) }.map do |top|
        row = top[:row]
        Meeting.new(id: field(row, :meeting_id).to_i, name: field(row, :meeting_name).to_s, date: field(row, :meeting_date).to_s.first(10))
      end.uniq(&:id)
    end

    # A column of a score row (a result row of the calculator or a stored ScoreRow, which raises on a missing key).
    def field(row, name)
      row.respond_to?(name) ? row.public_send(name) : nil
    end

    # The +meetings+ whose commit script is not on production yet (none without the ops DB).
    def unpushed(meetings)
      return [] if meetings.empty?

      ids = Ops.safely([]) do
        next [] unless Ops.available?

        Ops::SqlScript.in_state(NOT_ON_PRODUCTION_STATES).filter_map { |script| script.origin_data['meeting_id']&.to_i }
      end
      meetings.select { |meeting| ids.include?(meeting.id) }
    end
  end
end

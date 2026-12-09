# frozen_string_literal: true

module GoggleCups
  #
  # = GoggleCups::FreshnessJob
  #
  # (0.20.10) Checks the GoggleCups of the current championship year that have a stored ranking
  # (GoggleCups::Freshness: local DB only, never the API) and stores the out-of-date ones in the ops snapshot
  # SNAPSHOT_KEY, read by the dashboard inbox (Inbox::Sources::StaleGoggleCups). The recompute stays the operator's
  # click on the cup page. A closed cup (an earlier year: its ranking may be final on purpose) is not listed; its page still
  # shows the banner.
  #
  # Enqueued after a push run that sent a commit script (Outbox::PushJob), when the remote status check sees one applied
  # (Outbox::RemoteStatusJob), after a recompute, and once a day (config/recurring.yml 'goggle_cups_freshness').
  #
  class FreshnessJob < ApplicationJob
    queue_as :maintenance

    SNAPSHOT_KEY = 'goggle_cups:freshness'

    # Enqueues the check, never raising (a failure is logged).
    def self.enqueue
      perform_later
      true
    rescue StandardError => e
      Rails.logger.warn("[GoggleCups::FreshnessJob] not enqueued: #{e.class}: #{e.message}")
      false
    end

    # Returns the payload stored ({ 'checked_at' =>, 'cups' => [...] }), or nil without the ops DB.
    def perform
      return nil unless Ops.available?

      payload = { 'checked_at' => Time.current.iso8601, 'cups' => cups.filter_map { |cup| entry_for(cup) } }
      Ops.safely { Ops::Snapshot.write!(SNAPSHOT_KEY, payload, source: self.class.name) }
      payload
    end

    private

    def cups
      year = GogglesDb::Season.current_championship_year(GogglesDb::SeasonType.mas_fin)
      GogglesDb::GoggleCup.where(season_year: year).where.not(ranking_data: [nil, '']).includes(:team).order(:id)
    end

    # The snapshot entry of an out-of-date cup, else nil (a failing check is logged and skipped).
    def entry_for(cup)
      result = Freshness.new(cup).call
      return unless result&.stale?

      {
        'id' => cup.id, 'description' => cup.description, 'season_year' => cup.season_year, 'team_id' => cup.team_id,
        'team_name' => cup.team&.name, 'changed_swimmers' => result.changed_swimmers.size,
        'meetings' => result.new_meetings.map { |meeting| meeting.to_h.transform_keys(&:to_s) },
        'unpushed_meeting_ids' => result.unpushed_meetings.map(&:id)
      }
    rescue StandardError => e
      Rails.logger.warn("[GoggleCups::FreshnessJob] cup #{cup.id}: #{e.class}: #{e.message}")
      nil
    end
  end
end

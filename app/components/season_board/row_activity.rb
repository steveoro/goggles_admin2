# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::RowActivity
  #
  # The activity badge of one crawl/extract/prepare entry of a board row (SeasonBoard::RowComponent): queued or running,
  # seems stuck, failed with its message, or the last success; for a finished crawl (0.20.8) what the FIN page gave
  # (SeasonBoard::CrawlOutput::MESSAGES: results, result PDF, manifest only, nothing).
  #
  module RowActivity
    module_function

    # A Hash { css:, text:, spin:, tooltip: } for the +entry+ (ActivityLog::Entry, or nil: nil) of +kind+, or nil.
    def item(kind, entry)
      return unless entry
      return { css: entry.running? ? 'text-bg-primary' : 'text-bg-info', text: busy_text(kind, entry), spin: entry.running? } if entry.busy?
      return { css: 'text-bg-warning', text: stuck_text(kind, entry), tooltip: I18n.t('season_board.activity.stuck_tooltip') } if entry.stale?
      return { css: 'text-danger', text: failed_text(entry), tooltip: entry.message } if entry.failed?

      done_item(kind, entry) if entry.done? && entry.finished_at
    end

    # A finished entry: what the FIN page gave for a crawl, else the last success.
    def done_item(kind, entry)
      time = day_time(entry.finished_at)
      outcome = (crawl_outcome_text(entry.message) if kind == :crawl)
      text = if outcome
               I18n.t('season_board.activity.checked', time:, outcome:)
             else
               I18n.t('season_board.activity.last_success', time:, kind: I18n.t("season_board.activity.kinds.#{kind}"))
             end
      { css: 'text-body-secondary', text: }
    end

    # What a finished crawl found (SeasonBoard::CrawlOutput::MESSAGES, also with a clean-up note after it), localized;
    # nil for any other message.
    def crawl_outcome_text(message)
      found = CrawlOutput::MESSAGES.find { |_found, text| message.to_s.start_with?(text) }&.first
      found && I18n.t("season_board.activity.crawl_outcomes.#{found}")
    end

    def busy_text(kind, entry)
      origin = entry.origin == :auto ? 'auto' : 'manual'
      return I18n.t("season_board.activity.#{kind}_#{entry.status}", time: hour(entry.started_at || entry.queued_at)) if %i[extract prepare].include?(kind)

      I18n.t("season_board.activity.crawl_#{origin}_#{entry.status}", time: hour(entry.started_at || entry.queued_at))
    end

    # A queued/running entry past its staleness threshold (no longer busy, so the action is enabled again)
    def stuck_text(kind, entry)
      since = entry.started_at || entry.queued_at
      time = since && since.in_time_zone.to_date == Time.zone.today ? hour(since) : day_time(since)
      I18n.t("season_board.activity.#{kind}_stuck", time:)
    end

    def failed_text(entry)
      time = day_time(entry.finished_at || entry.last_timestamp)
      return I18n.t('season_board.activity.failed_no_message', time:) if entry.message.blank?

      I18n.t('season_board.activity.failed', time:, message: entry.message.to_s.truncate(120))
    end

    def hour(time)
      time ? time.in_time_zone.strftime('%H:%M') : '?'
    end

    def day_time(time)
      time ? time.in_time_zone.strftime('%d/%m %H:%M') : '?'
    end
  end
end

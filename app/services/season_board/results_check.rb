# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::ResultsCheck
  #
  # The rule for "check the FIN page again for results" (0.20.8), shared by the automatic re-check (SeasonRecheckJob)
  # and the board's "Check for results" button (SeasonBoard::RowComponent).
  #
  # A row is eligible when its meeting is over (last date before today), it has a FIN id and a link, no results are
  # in the DB nor on disk, and its state is one of CHECK_STATES: the meeting may be new (structure only on disk, in
  # review, ready to commit with its structure only...) or already committed and pushed with its structure only. FIN
  # publishes the results (on the page or as a PDF) days after the meeting, without any signal the watcher can see
  # (the 'Riepilogo Eventi' row often keeps no link). A row FIN removed from the summary page is eligible only while
  # the 'Eventi' calendar still lists its FIN id (flag :eventi_listed: the crawl then uses that link).
  #
  # #interval: the automatic re-check waits RECENT_INTERVAL between two crawls of a row during the RECENT_DAYS after the
  # meeting (when FIN usually publishes), INTERVAL afterwards.
  #
  module ResultsCheck
    # States of a past meeting still waiting for its results.
    CHECK_STATES = %i[structure_committed structure_ready crawled_no_manifest manifest_pending
                      in_review needs_review ready_to_commit prepare_failed].freeze

    # (0.20.30) A row whose only results on disk are a linked provider crawl (FICR, Go&Swim) still waits for its FIN
    # results (the PDF comes first): also checked in the state of that crawl before its preparation.
    FALLBACK_STATES = (CHECK_STATES + %i[results_ready]).freeze

    RECENT_DAYS = 7
    RECENT_INTERVAL = 6.hours
    INTERVAL = 20.hours

    module_function

    # True when the row's FIN page should be checked again for results (see the module notes).
    def eligible?(row, today = Date.current)
      states = PdfExtractPlanner::RowRules.crawl_fallback?(row) ? FALLBACK_STATES : CHECK_STATES
      return false unless past_with_link?(row, today) && states.include?(row.state)
      return false if row.flag?(:removed_from_fin) && !row.flag?(:eventi_listed)

      !PdfExtractPlanner::RowRules.results_in_db?(row) && !PdfExtractPlanner::RowRules.results_on_disk?(row)
    end

    # True for a row with a FIN id and a link whose last day is before +today+.
    def past_with_link?(row, today)
      row.fin_event_id.present? && row.url.present? && row.last_date.present? && row.last_date < today
    end

    # Minimum time between two automatic crawls of the row.
    def interval(row, today = Date.current)
      row.last_date && row.last_date >= today - RECENT_DAYS ? RECENT_INTERVAL : INTERVAL
    end
  end
end

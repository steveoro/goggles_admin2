# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::RowComponent
  #
  # One table row (+tr+) of the Season board for a SeasonBoard::Row: date, FIN meeting name,
  # place, linked local meeting (with MIR/MRR counts), state badge (+ flags), crawl/extraction
  # activity and the primary action (derived from <tt>row.next_action.kind</tt>).
  #
  # The POST actions (crawl, extract, prepare, link) take only the FIN event ID: the URLs are looked up
  # server-side. They are disabled while the row is busy (a crawl/extraction/prepare is queued or running).
  # The link actions (GET: review steps, commit summary, Outbox) stay enabled while the row is only busy (e.g. a
  # prepare merely queued: the Data-Fix pages refuse edits only while a job holds the source lease) and are disabled
  # while the row is locked (Row#locked?: a job works on its files right now), with a tooltip saying why.
  # The action targets come from SeasonBoard::ActionPaths (shared with the pages summarising the board).
  #
  # Phase 10: a row with a Data-Fix source also offers "Prepare" (a DataFixPrepareJob, phases 1-5 only) and the
  # "Auto-prepare" switch (the row hold, on = not held: Switch::ToggleFormComponent; SECONDARY_PREPARE_STATES /
  # #hold_toggle?); "Commit" only opens the commit summary.
  #
  # 0.20.8: a past meeting still without results (SeasonBoard::ResultsCheck: new, in review, ready to commit with its
  # structure only, or committed with its structure only) offers "Check for results" (a crawl of its FIN page) when that
  # is not already its primary action; a finished crawl shows what the page gave (results, result PDF, manifest, nothing).
  #
  class RowComponent < ViewComponent::Base
    # Neutral badge, following the light/dark theme (Bootstrap's .text-bg-light stays light in dark mode):
    NEUTRAL_CSS = 'bg-body-tertiary text-body-emphasis border'

    # Bootstrap 5 badge colour class for each state:
    STATE_CSS = {
      cancelled: 'text-bg-dark', sql_pending: 'text-bg-danger', prepare_failed: 'text-bg-danger', needs_review: 'text-bg-warning',
      ready_to_commit: 'text-bg-success', in_review: 'text-bg-warning', results_ready: 'text-bg-primary',
      structure_ready: 'text-bg-info', manifest_pending: 'text-bg-info', committed_with_results: 'text-bg-success',
      structure_committed: 'text-bg-secondary', crawled_no_manifest: NEUTRAL_CSS,
      archived_unlinked: 'text-bg-warning', link_not_crawled: NEUTRAL_CSS, not_linked: NEUTRAL_CSS
    }.freeze

    # Flags rendered as warning badges
    WARNING_FLAGS = %i[possible_unlinked_meeting removed_from_fin results_arrived pdf_turned_good].freeze

    # States offering a secondary "Prepare" button (the primary action stays the review / commit link).
    SECONDARY_PREPARE_STATES = %i[needs_review in_review results_ready structure_ready crawled_no_manifest].freeze

    # States whose source can be held (no automatic prepare) or released.
    HOLD_STATES = (SECONDARY_PREPARE_STATES + %i[prepare_failed ready_to_commit]).freeze

    # == Params:
    # - row: SeasonBoard::Row
    # - orphans: Array of SeasonBoard::DbIndex::CalendarInfo, targets of the "link" action
    #   (pass Builder::Result#link_candidates: the calendars without a FIN id yet)
    # - csrf_token: form authenticity token (the forms are rendered inside a component, which
    #   can't build it by itself); when +nil+ the forms are rendered without it
    # - external: the Ops::ExternalListing rows matched with this row (0.20.33, ExternalWatch::BoardListings)
    def initialize(row:, orphans: [], csrf_token: nil, external: [])
      super()
      @row = row
      @orphans = orphans
      @csrf_token = csrf_token
      @external = external
    end

    protected

    attr_reader :row, :orphans, :csrf_token, :external

    def action
      row.next_action
    end

    def action_kind
      action&.kind
    end

    def state_css
      STATE_CSS.fetch(row.state, NEUTRAL_CSS)
    end

    def state_label
      StateText.label(row.state, row.state_detail)
    end

    def state_tooltip
      I18n.t("season_board.state_tooltips.#{row.state}")
    end

    # Flags displayed as badges (:busy is shown by the activity badges, so it's skipped here)
    # (+ the FICR / Go&Swim flags of the matched listings, 0.20.33)
    def shown_flags = row.flags - [:busy] + ExternalWatch::BoardListings.flags_for(row, external)

    # Badge class of a flag (warning flags stand out)
    def flag_css(flag)
      WARNING_FLAGS.include?(flag) ? 'text-bg-warning' : 'text-bg-secondary'
    end

    def action_label
      I18n.t("season_board.actions.#{action_kind}", phase: action[:phase])
    end

    def post_action?
      ActionPaths.post?(action_kind)
    end

    def post_action_path
      ActionPaths.post_path(action)
    end

    # Primary action path for the link-style actions (nil when unavailable)
    def link_action_path
      ActionPaths.link_path(action)
    end

    def link_action?
      ActionPaths.link?(action_kind)
    end

    # True when the primary action is rendered as a disabled button (ActionPaths.blocked?): a link action only while the
    # row is locked, any other action while the row is busy.
    def action_disabled?
      action_kind.present? && ActionPaths.blocked?(row)
    end

    def disabled_tooltip
      row.locked? ? t('season_board.actions.locked_tooltip') : t('season_board.actions.busy_tooltip')
    end

    # Tooltip of an enabled link action while the row is busy (a job merely queued), else nil.
    def link_title = (t('season_board.actions.queued_link_tooltip') if row.busy?)

    # True when the POST action has no FIN URL to work with
    def missing_url?
      post_action? && row.url.blank?
    end

    # Source path of the row's next action (review, commit, prepare), or nil.
    def source_path
      action&.params&.dig(:file_path).presence
    end

    # True for a row offering the secondary "Prepare" button.
    def secondary_prepare?
      !row.busy? && source_path.present? && row.fin_event_id.present? && SECONDARY_PREPARE_STATES.include?(row.state)
    end

    # True for a row offering the secondary "Check for results" button (0.20.8).
    def secondary_check_results?
      !row.busy? && %i[check_results crawl].exclude?(action_kind) && ResultsCheck.eligible?(row)
    end

    # True for a row offering "Switch to the results" (0.20.9: a structure-only review while results are on disk) or
    # (0.20.31) "Switch to the PDF" (the result PDF reads well while the crawl that stood in is in review).
    def switch_to_results?
      (row.flag?(:results_arrived) || row.flag?(:pdf_turned_good)) && !row.busy? && !row.locked?
    end

    # 'switch_to_pdf' or 'switch_to_results': the i18n key of the switch button (label, tooltip, confirmation).
    def switch_key = row.flag?(:pdf_turned_good) ? 'switch_to_pdf' : 'switch_to_results'

    # The "Switch to the results" form button (POST season_board/handover, after a confirmation).
    def switch_to_results_button_options
      {
        method: :post, params: { fin_event_id: row.fin_event_id, authenticity_token: csrf_token }.compact, authenticity_token: false,
        form_class: 'd-inline-block mt-1 me-1', form: { data: { turbo_frame: '_top', turbo_confirm: t("season_board.actions.#{switch_key}_confirm") } },
        class: 'btn btn-sm btn-warning', title: t("season_board.actions.#{switch_key}_tooltip"), data: { board_action: 'switch_to_results' }
      }
    end

    # The "Check for results" form button (POST season_board/crawl, the token as a param: a broadcast render has no session).
    def check_results_button_options
      {
        method: :post, params: { fin_event_id: row.fin_event_id, authenticity_token: csrf_token }.compact, authenticity_token: false,
        form_class: 'd-inline-block mt-1', form: { data: { turbo_frame: '_top' } },
        class: 'btn btn-sm btn-outline-primary', title: t('season_board.actions.check_results_tooltip'), data: { board_action: 'check_results' }
      }
    end

    # The options of the "Auto-prepare" switch (Switch::ToggleFormComponent: on = not held).
    def hold_toggle_options
      {
        url: season_board_hold_path, name: 'hold', checked: !held?, checked_value: '0', unchecked_value: '1',
        label: t('pipeline_automation.row.auto_prepare'), id: "season-board-hold-#{row.fin_event_id}",
        params: { fin_event_id: row.fin_event_id }, csrf_token:,
        help: t(held? ? 'pipeline_automation.row.release_tooltip' : 'pipeline_automation.row.hold_tooltip'),
        label_class: 'small text-nowrap', data: { pipeline_action: held? ? 'release' : 'hold' }
      }
    end

    # True for a row offering the automation hold toggle.
    def hold_toggle?
      !row.busy? && source_path.present? && row.fin_event_id.present? && HOLD_STATES.include?(row.state)
    end

    def held?
      row.flag?(:prepare_held)
    end

    def show_secondary_link?
      orphans.any? && row.fin_event_id.present? && row.calendar_id.nil? && action_kind != :link && row.state != :cancelled
    end

    def orphan_label(orphan)
      [orphan.id, orphan.meeting_code, orphan.scheduled_date, orphan.meeting_name].filter_map(&:presence).join(' - ')
    end

    def meeting_text
      [row.meeting_description.presence, row.meeting_header_date].compact.join(' ')
    end

    # == Activity badges:

    # Returns an Array of Hashes { css:, text:, spin:, tooltip: } for the crawl/extract/prepare entries of the row
    # (SeasonBoard::RowActivity).
    def activity_items
      ActivityLog::KINDS.filter_map { |kind| RowActivity.item(kind, row.activity[kind]) }
    end
  end
end

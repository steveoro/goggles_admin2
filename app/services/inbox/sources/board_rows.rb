# frozen_string_literal: true

module Inbox
  module Sources
    #
    # = Inbox::Sources::BoardRows
    #
    # One item per Season board row with a next action (from the stored board summary, SeasonBoard::Snapshot),
    # skipping the rows whose action waits for a job (SeasonBoard::ActionPaths.blocked?: a POST action while busy, any
    # action while locked), the :push actions (PendingSql groups them)
    # and the rows in the pipeline states (:prepare_failed, :needs_review, :ready_to_commit: phase 10, owned by the
    # PrepareFailed, NeedsReview and ReadyToCommit sources).
    # The action target comes from SeasonBoard::ActionPaths: the review steps are links, crawl / check results /
    # extract manifest are POSTs of the FIN event id to the board, :link opens the board on the row.
    #
    # Key: 'board:<fin_event_id>:<action kind>'.
    #
    # 0.20.9: also one item per row flagged :results_arrived (a structure-only review while results of the meeting are
    # on disk: the automation switches it by itself unless steps were edited), any state, key
    # 'board:<fin_event_id>:results_arrived', opening the row on the board, where "Switch to the results" is.
    #
    class BoardRows < Inbox::Source
      # Action kinds => band.
      BANDS = {
        resume_review: :review, review_results: :review, review_structure: :review, review_header: :review,
        extract_manifest: :acquire, check_results: :acquire, crawl: :acquire, link: :acquire
      }.freeze

      # Action kinds never emitted (they come from other sources).
      SKIPPED_KINDS = %i[push prepare commit].freeze

      # Row states never emitted (phase 10: their own sources).
      SKIPPED_STATES = SeasonBoard::StateResolver::PIPELINE_STATES

      # (the board on the current year pair, whatever pair was chosen last: 0.20.48)
      def self.more_path
        SeasonBoard::ActionPaths.current_pair_path
      end

      def items(context)
        summary = context.board_snapshot
        return [] unless summary

        summary.rows.filter_map { |row| item_for(row, summary, context) } +
          summary.rows.filter_map { |row| results_arrived_item(row, summary, context) }
      end

      private

      def item_for(row, summary, context)
        kind = row.next_action&.kind
        return if kind.nil? || SKIPPED_KINDS.include?(kind) || !BANDS.key?(kind) || SeasonBoard::ActionPaths.blocked?(row) || SKIPPED_STATES.include?(row.state)

        target = SeasonBoard::ActionPaths.target_for(row.next_action)
        return unless target

        label = action_label(row)
        item(
          key: "board:#{row.fin_event_id}:#{kind}", kind:, band: BANDS.fetch(kind), title: "#{label}: #{row.name}",
          detail: detail_for(row), subject: subject_for(row, summary),
          action: action(label, target.path, http_method: target.http_method, params: target.params),
          since: since_for(row, summary, context)
        )
      end

      def results_arrived_item(row, summary, context)
        return unless row.flag?(:results_arrived) && !row.locked?

        item(
          key: "board:#{row.fin_event_id}:results_arrived", kind: :results_arrived, band: :review,
          title: t('results_arrived.title', name: row.name), detail: "#{detail_for(row)} · #{t('results_arrived.detail')}",
          subject: { fin_event_id: row.fin_event_id, season_id: summary.season_id },
          action: action(t('results_arrived.open'), SeasonBoard::ActionPaths.board_row_path(row.fin_event_id)),
          since: since_for(row, summary, context)
        )
      end

      # The board's own button label for the row action (e.g. "Resume step 3").
      def action_label(row)
        I18n.t("season_board.actions.#{row.next_action.kind}", phase: row.next_action.params[:phase])
      end

      def subject_for(row, summary)
        { fin_event_id: row.fin_event_id, file_path: row.next_action.params[:file_path], season_id: summary.season_id }.compact
      end

      def detail_for(row)
        state = I18n.t("season_board.states.#{row.state}", phase: row.state_detail[:phase])
        [[row.date_text, row.year].compact_blank.join(' '), row.place, state].compact_blank.join(' · ')
      end

      # The meeting date (older meetings first), else the board build time.
      def since_for(row, summary, context)
        date = row.last_date || row.first_date
        return date.in_time_zone if date

        summary.built_at || context.now
      end
    end
  end
end

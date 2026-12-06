# frozen_string_literal: true

module SeasonBoard
  class PdfExtractPlanner
    #
    # = SeasonBoard::PdfExtractPlanner::RowRules
    #
    # The board-row rules of an automatic PDF extraction (P11b), read from the row the board build made (state, DB and
    # disk facts: no second matcher). The first failing one is the skip reason, nil when the row qualifies:
    #
    # 1. :results_in_db     its meeting has results in the DB (results_acquired, or MIR/MRR rows);
    # 2. :results_on_disk   one of its sources in 'results.new' carries results (a crawled LT2/LT4 of any crawler);
    # 3. :row_state         its state is not in STATES, the states where the new LT4 lets the chain go on by itself: never
    #                       a cancelled row, SQL to push, a source in review (phase files, needs review, ready to commit,
    #                       failed preparation: left to the operator, as the re-crawls do), nor an archived unlinked one;
    # 4. :busy              a crawl, extraction or preparation of the row is queued or running (or a PDF of the row was
    #                       queued earlier in the same pass);
    # 5. :results_archived  an archived source of the row in 'results.done' carries results (SourceProbe, full read up
    #                       to 1 MB; a larger file counts as results unless manifest-derived).
    #
    module RowRules
      # States in which an extracted LT4 becomes the row's 'Results ready' source and is prepared by the next pass.
      STATES = %i[structure_committed structure_ready manifest_pending crawled_no_manifest link_not_crawled].freeze

      module_function

      # The skip reason (Symbol) of the row, or nil. +queued_now+: a PDF of the row was queued in this pass.
      def reason(row, queued_now: false)
        if results_in_db?(row) then :results_in_db
        elsif results_on_disk?(row) then :results_on_disk
        elsif STATES.exclude?(row.state) then :row_state
        elsif row.busy? || queued_now then :busy
        elsif results_archived?(row) then :results_archived
        end
      end

      def results_in_db?(row) = row.results_acquired || row.results_count.positive?

      def results_on_disk?(row) = Array(row.disk_entry&.sources).any?(&:results?)

      def results_archived?(row, probe: SourceProbe.new)
        Array(row.disk_entry&.archived_paths).any? { |path| probe.call(path, full: true)[:has_results] }
      end
    end
  end
end

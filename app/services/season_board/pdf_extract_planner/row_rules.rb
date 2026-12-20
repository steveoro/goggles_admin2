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
    # 3. :row_state         its state is not in STATES, the states where the new LT4 lets the chain go on: never a
    #                       cancelled row, SQL to push, nor an archived unlinked one. (0.20.8) A source in review (phase
    #                       files, needs review, ready to commit, failed preparation) qualifies too: rule 2 already
    #                       refuses one with results, so it is a structure-only review, which the results LT4 replaces
    #                       (SeasonBoard::ResultsHandover), as the results re-check of SeasonBoard::ResultsCheck expects;
    # 4. :busy              a crawl, extraction or preparation of the row is queued or running (or a PDF of the row was
    #                       queued earlier in the same pass);
    # 5. :results_archived  an archived source of the row in 'results.done' carries results (SourceProbe, full read up
    #                       to 1 MB; a larger file counts as results unless manifest-derived); a provider crawl does not
    #                       (archived without a commit, it never was the row's results: the PDF stays the source).
    #
    # +replacing+ (the LT4 of an outdated extraction, PdfFolder#outdated_extraction): rule 2 ignores that source and
    # rule 3 also takes :results_ready (that LT4, not prepared yet).
    #
    # 0.20.30: a provider crawl (FICR, Go&Swim) linked to the row by its FIN event id never stops the PDF path, the PDF
    # stays the first source: rule 2 does not count it, and while it is the row's only results source (#crawl_fallback?)
    # rule 3 also takes :results_ready (the crawl, not prepared yet). SeasonBoard::ResultsCheck follows the same rule.
    #
    module RowRules
      # States in which an extracted LT4 becomes the row's 'Results ready' source and is prepared by the next pass.
      STATES = %i[structure_committed structure_ready manifest_pending crawled_no_manifest link_not_crawled
                  in_review needs_review ready_to_commit prepare_failed].freeze

      REPLACING_STATES = (STATES + %i[results_ready]).freeze

      module_function

      # The skip reason (Symbol) of the row, or nil. +queued_now+: a PDF of the row was queued in this pass.
      def reason(row, queued_now: false, replacing: nil)
        if results_in_db?(row) then :results_in_db
        elsif results_on_disk?(row, replacing:) then :results_on_disk
        elsif row_state_refused?(row, replacing) then :row_state
        elsif row.busy? || queued_now then :busy
        elsif results_archived?(row) then :results_archived
        end
      end

      def states_for(replacing) = replacing ? REPLACING_STATES : STATES

      def row_state_refused?(row, replacing) = states_for(replacing || crawl_fallback?(row)).exclude?(row.state)

      def results_in_db?(row) = row.results_acquired || row.results_count.positive?

      def results_on_disk?(row, replacing: nil)
        replaced = replacing && File.expand_path(replacing.to_s)
        Array(row.disk_entry&.sources).any? do |source|
          source.results? && !source.provider_crawl? &&
            (replaced.nil? || source.lt4_path.nil? || File.expand_path(source.lt4_path.to_s) != replaced)
        end
      end

      # True when the row's only results on disk are provider crawls (FICR, Go&Swim) linked to it (0.20.30).
      def crawl_fallback?(row)
        with_results = Array(row.disk_entry&.sources).select(&:results?)
        with_results.any? && with_results.all?(&:provider_crawl?)
      end

      def results_archived?(row, probe: SourceProbe.new)
        Array(row.disk_entry&.archived_paths).any? do |path|
          facts = probe.call(path, full: true)
          facts[:has_results] && Sources::CrawlKinds::PROVIDER_KINDS.exclude?(facts[:provider])
        end
      end
    end
  end
end

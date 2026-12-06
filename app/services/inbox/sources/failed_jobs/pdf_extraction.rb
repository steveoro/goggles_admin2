# frozen_string_literal: true

module Inbox
  module Sources
    class FailedJobs < Inbox::Source
      #
      # = Inbox::Sources::FailedJobs::PdfExtraction
      #
      # P11b: the FailedJobs item of an AUTOMATIC result-PDF extraction (PdfExtractJob queued by
      # SeasonBoard::Scheduler.pdf_extract!: an ActivityLog :extract entry of the board row carrying the 'pdf' marker)
      # that failed, looks stuck or was lost. It is titled as a result-PDF extraction (never as a manifest one) and its
      # action opens the PDF page (Sources > PDFs > the PDF: the report card, Extract again, Draft a profile): there is
      # no one-click retry (the planner never retries a settled outcome; the operator decides on the page).
      #
      # Shown while the board row is known and idle (or the board summary is missing), and while that automatic attempt
      # is still the PDF's last extraction without an LT4 (PdfResults::ScanState origin 'auto'): it goes away once the
      # operator extracts the PDF, once an LT4 is written, and it never shows a refusal (switch off, DB restore: no
      # failure) nor a 'no profile' outcome (Inbox::Sources::PdfNeedsProfile's item). Nor when the PDF is gone.
      #
      # Key: 'board:<fin_event_id>:pdf_extract'.
      #
      module PdfExtraction
        private

        def pdf_item(entry, row, summary, context)
          return if summary && (row.nil? || row.busy?)

          relative = unsettled_pdf(entry.pdf, context)
          return unless relative

          status = FailedJobs.entry_status(entry)
          item(
            key: "board:#{entry.fin_event_id}:pdf_extract", kind: :"pdf_extract_#{status}", band: :failed,
            title: pdf_title(status, entry, row, relative), detail: pdf_detail(entry),
            subject: { fin_event_id: entry.fin_event_id, season_id: summary&.season_id, pdf: relative }.compact,
            action: action(t(:open_pdf), url_helpers.sources_pdf_path(path: relative)), since: entry.last_timestamp || context.now
          )
        end

        def pdf_title(status, entry, row, relative)
          t("board.pdf_extract_#{status}", name: row&.name.presence || "FIN ##{entry.fin_event_id}", pdf: File.basename(relative))
        end

        def pdf_detail(entry) = [short_time(entry.last_timestamp), entry.message.to_s.truncate(160)].compact_blank.join(' · ')

        # The PDF path relative to the data folder when its last extraction is still the automatic, unsuccessful one;
        # nil otherwise (or when the PDF is gone or lies outside the data folder).
        def unsettled_pdf(pdf, context)
          guard = ::Sources::FileGuard.new(root: context.data_dir)
          real = guard.resolve!(pdf)
          state = PdfResults::ScanState.read(real)
          return if state.nil? || !state.auto? || state.refused? || state.lt4_written? || state.no_profile?

          guard.relative(real)
        rescue ::Sources::FileGuard::Refused
          nil
        end
      end
    end
  end
end

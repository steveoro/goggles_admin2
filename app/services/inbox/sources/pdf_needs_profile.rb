# frozen_string_literal: true

module Inbox
  module Sources
    #
    # = Inbox::Sources::PdfNeedsProfile
    #
    # One item per result PDF whose last extraction (PdfExtractJob, PdfResults::ScanState engine 'profile') ended in
    # 'no_profile': no layout profile matches the PDF yet. The action opens the PDF page (where the legacy scan stays
    # available); the secondary action opens the profile review page (P10: draft, try and save a layout profile). The
    # item goes away when a later extraction or scan replaces the state, or the PDF is gone.
    #
    # Key: 'pdf:<season>:<file name>:needs_profile'. Reads the ops snapshots and checks the PDF file only.
    #
    class PdfNeedsProfile < Inbox::Source
      def self.more_path
        Rails.application.routes.url_helpers.sources_pdfs_path
      end

      def self.enabled?(context)
        context.ops_available?
      end

      def items(context)
        states.filter_map { |state| item_for(state, context) }
      end

      private

      def states
        Ops.safely do
          Ops::Snapshot.where(Ops::Snapshot.arel_table[:key].matches("#{PdfResults::ScanState::KEY_PREFIX}%")).filter_map do |row|
            state = PdfResults::ScanState.new(row.payload, taken_at: row.taken_at) if row.payload.is_a?(Hash)
            state if state&.no_profile? && state.payload['pdf_path'].present?
          end
        end || []
      end

      def item_for(state, context)
        pdf = Pathname.new(state.payload['pdf_path'])
        return unless pdf.file?

        relative = relative_path(pdf, context)
        return unless relative

        item(
          key: "pdf:#{pdf.dirname.basename}:#{pdf.basename}:needs_profile", kind: :pdf_needs_profile, band: :review,
          title: t(:title, name: pdf.basename), detail: t(:detail),
          subject: { file_path: pdf.to_s, season_id: pdf.dirname.basename.to_s.to_i }, **actions(relative),
          since: state.finished_at || state.taken_at || context.now
        )
      end

      # Open the PDF page; draft a layout profile on its review page.
      def actions(relative)
        {
          action: action(t(:action), url_helpers.sources_pdf_path(path: relative)),
          secondary_action: action(t(:draft), url_helpers.sources_pdf_profile_path(path: relative))
        }
      end

      # The PDF path relative to the data folder (nil when it lies outside).
      def relative_path(pdf, context)
        relative = pdf.relative_path_from(context.data_dir).to_s
        relative.start_with?('..') ? nil : relative
      rescue ArgumentError
        nil
      end
    end
  end
end

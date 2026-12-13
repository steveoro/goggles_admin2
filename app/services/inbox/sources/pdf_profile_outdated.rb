# frozen_string_literal: true

module Inbox
  module Sources
    #
    # = Inbox::Sources::PdfProfileOutdated
    #
    # One item per Data-Fix source of the board season extracted from its result PDF by an older version of its layout
    # profile (PdfResults::ProfileStaleness, 'results.new' only: committed sources never), until it is extracted again
    # (current version) or committed. Band :review when it waits for the operator (its Data-Fix steps hold edits, which
    # SeasonBoard::PdfExtractPlanner skips as :profile_outdated_edited, or 'automation.auto_pdf_extract' is off); band
    # :notice while its new extraction is queued or running, or when the automation should take it (the planner may
    # still skip it for another rule: the item stays). The action opens its Data-Fix steps, where the notice offers
    # "Extract again with vN and rebuild"; the secondary action opens the PDF page.
    # (subject key :lt4_path, not :file_path: Inbox::Builder keeps one item per file path, and the board item of the
    # same source would hide this one)
    #
    # Key: 'pdf:<season>:<LT4 file name>:profile_outdated'. Reads the season's LT4 files (their tail) and phase files.
    #
    class PdfProfileOutdated < Inbox::Source
      def self.more_path
        Rails.application.routes.url_helpers.sources_pdfs_path
      end

      def self.enabled?(context)
        context.ops_available?
      end

      def items(context)
        return [] unless context.season

        automatic = DataFix::Automation.enabled?(:auto_pdf_extract)
        PdfResults::ProfileStaleness.outdated_in(data_root: context.data_dir, season_id: context.season.id).map do |entry|
          item_for(entry, context, case_of(entry, automatic))
        end
      end

      private

      # :pending (its new extraction is queued or running), :edited, :automation_off or :automatic.
      def case_of(entry, automatic)
        return :pending if entry.pdf_path && PdfResults::ScanState.read(entry.pdf_path)&.pending?
        return :edited if edited?(entry)

        automatic ? :automatic : :automation_off
      end

      # (an unreadable source counts as edited: it is the operator's)
      def edited?(entry)
        DataFix::Pipeline.for(entry.lt4_path, progress: Import::Progress::Null.new, actor: :auto).any_edited?
      rescue StandardError
        true
      end

      def item_for(entry, context, kase)
        lt4 = Pathname.new(entry.lt4_path)
        pdf = Pathname.new(entry.pdf_path.to_s)
        item(
          key: "pdf:#{context.season.id}:#{lt4.basename}:profile_outdated", kind: :pdf_profile_outdated,
          band: %i[pending automatic].include?(kase) ? :notice : :review,
          title: title_for(entry, pdf),
          detail: t(:"detail_#{kase}"),
          subject: { lt4_path: entry.lt4_path, season_id: context.season.id },
          action: action(t(:action), url_helpers.review_sessions_path(file_path: entry.lt4_path)),
          secondary_action: pdf_action(pdf, context),
          since: lt4.mtime
        )
      end

      def title_for(entry, pdf) = t(:title, name: pdf.basename, profile: entry.profile, from: entry.from_version, to: entry.to_version)

      # Open the PDF page (nil when the PDF is missing or outside the data folder).
      def pdf_action(pdf, context)
        return unless pdf.file?

        relative = pdf.relative_path_from(context.data_dir).to_s
        relative.start_with?('..') ? nil : action(t(:pdf), url_helpers.sources_pdf_path(path: relative))
      rescue ArgumentError
        nil
      end
    end
  end
end

# frozen_string_literal: true

module SeasonBoard
  class PdfExtractPlanner
    #
    # = SeasonBoard::PdfExtractPlanner::Detection
    #
    # The last and costliest rule of an automatic PDF extraction (P11b): does a layout profile read the PDF? The answer
    # of PdfResults::Extraction#detected_profile_id (one pdftotext run over the whole PDF, the very detection the
    # extraction makes) is remembered per file and profile set (PdfExtractPlanner::Memory), so it runs once per PDF
    # content, again only when a profile was saved or changed since; at most MAX_DETECTIONS_PER_PASS runs per pass. A PDF
    # pdftotext cannot read is tried again after DETECTION_RETRY_AFTER.
    #
    # #call returns [profile id, nil] when a profile matches, else [nil, reason]: :no_profile, :unreadable, or
    # :detection_deferred (the pass already ran its detections, or +enabled+ is false: a dry run without detections).
    #
    class Detection
      # - detector: callable(pdf_path String) => profile id or nil (default: PdfResults::Extraction#detected_profile_id);
      # - remember: false for a dry run (nothing written); enabled: false never detects.
      def initialize(detector: nil, remember: true, enabled: true)
        @detector = detector || ->(path) { PdfResults::Extraction.new(pdf_path: path).detected_profile_id }
        @remember = remember
        @enabled = enabled
        @runs = 0
      end

      # +memory+: the PdfExtractPlanner::Memory of the PDF.
      def call(path, memory)
        return [nil, :detection_deferred] unless @enabled

        known = memory.detection(profiles_stamp)
        return answer(known['profile'], known['error']) if known
        return [nil, :detection_deferred] if @runs >= MAX_DETECTIONS_PER_PASS

        @runs += 1
        profile, error = detect(path)
        memory.remember_detection!(profiles_stamp, profile:, error:) if @remember
        answer(profile, error)
      end

      private

      def detect(path)
        [@detector.call(path.to_s).presence, nil]
      rescue PdfResults::Geometry::WordSource::Error => e
        [nil, e.message.truncate(200)]
      end

      def answer(profile, error)
        return [nil, :unreadable] if error.present?

        profile ? [profile, nil] : [nil, :no_profile]
      end

      # The shipped profiles (ids and versions), reloaded once per pass: a profile saved since may read a PDF none read.
      def profiles_stamp
        @profiles_stamp ||= begin
          PdfResults::ProfileRegistry.reload!
          PdfResults::ProfileRegistry.all.map { |profile| "#{profile.id}:#{profile.version}" }.join(',')
        end
      end
    end
  end
end

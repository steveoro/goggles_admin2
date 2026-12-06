# frozen_string_literal: true

require 'digest'

module SeasonBoard
  class PdfExtractPlanner
    #
    # = SeasonBoard::PdfExtractPlanner::Memory
    #
    # What the automatic PDF extraction (P11b) remembers about one result PDF, so a pass does not repeat the costly or
    # noisy work of the previous ones: the answer of its layout-profile detection (a pdftotext run) and the FOR_GOOD skip
    # reason already written to the event log. Stored in the ops DB (Ops::Snapshot 'pdf_auto_extract:<sha1 of the
    # path>', never the ScanState of the PDF page), valid only for the same file (size and mtime,
    # PdfResults::ScanState.file_signature): a new copy of the PDF starts afresh.
    #
    # Payload: 'pdf_path', 'file', 'profiles' (the profile set the detection ran with), 'profile' (the id found, or nil),
    # 'error' (a PDF pdftotext could not read), 'detected_at', 'noted' (the skip reason logged), 'noted_at'.
    #
    # Without the ops DB nothing is remembered (the switch is off then anyway).
    #
    class Memory
      KEY_PREFIX = 'pdf_auto_extract:'

      def self.key(pdf_path) = "#{KEY_PREFIX}#{Digest::SHA1.hexdigest(pdf_path.to_s)}"

      def initialize(pdf_path)
        @pdf_path = pdf_path.to_s
        @signature = PdfResults::ScanState.file_signature(@pdf_path)
      end

      # The detection remembered for this file and the profile set +stamp+: { 'profile' => id or nil, 'error' => text or
      # nil }, or nil when there is none (or an unreadable PDF is due for a new try, DETECTION_RETRY_AFTER).
      def detection(stamp, now: Time.current)
        data = current
        return unless data && data['profiles'] == stamp && data['detected_at'].present?
        return if data['error'].present? && detected_at(data) < now - DETECTION_RETRY_AFTER

        data.slice('profile', 'error')
      end

      def remember_detection!(stamp, profile:, error: nil)
        write!(current.to_h.merge('profiles' => stamp, 'profile' => profile, 'error' => error, 'detected_at' => Time.current.iso8601))
      end

      # True when +reason+ was already written to the event log for this file.
      def noted?(reason) = current&.dig('noted') == reason.to_s

      def note!(reason)
        write!(current.to_h.merge('noted' => reason.to_s, 'noted_at' => Time.current.iso8601))
      end

      private

      # The stored payload when it describes the current file, else nil.
      def current
        return @current if defined?(@current)

        payload = Ops.safely { Ops.available? ? Ops::Snapshot.read(self.class.key(@pdf_path))&.payload : nil }
        @current = payload.is_a?(Hash) && @signature && payload['file'] == @signature ? payload : nil
      end

      def write!(payload)
        @current = payload.merge('pdf_path' => @pdf_path, 'file' => @signature)
        Ops.safely { Ops::Snapshot.write!(self.class.key(@pdf_path), @current, source: 'SeasonBoard::PdfExtractPlanner') if Ops.available? }
      end

      def detected_at(data)
        Time.zone.parse(data['detected_at'].to_s) || Time.zone.at(0)
      rescue ArgumentError
        Time.zone.at(0)
      end
    end
  end
end

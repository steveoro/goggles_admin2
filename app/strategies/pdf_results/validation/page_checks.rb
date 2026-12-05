# frozen_string_literal: true

module PdfResults
  class Validation
    #
    # = PdfResults::Validation::PageChecks
    #
    # The checks of the Records::PageStat rows: 'anchors_vs_records', 'coverage' and 'no_profile' (see
    # PdfResults::Validation). Flags are appended to Document#flags, with their page.
    #
    class PageChecks
      def initialize(document)
        @document = document
      end

      def call
        pages = Array(@document.pages)
        pages.each do |stat|
          anchors_vs_records(stat)
          coverage(stat)
          no_profile(stat)
        end
        return if pages.empty? || @document.profile_id.present? || pages.any? { |stat| stat.profile_id.present? }

        add('no_profile', :error, 'no profile matched any page', nil)
      end

      # assigned_words / words of a page (nil without words).
      def self.ratio(stat)
        stat.words.to_i.positive? ? stat.assigned_words.to_f / stat.words.to_i : nil
      end

      private

      def add(code, severity, message, page)
        Validation.flag!(@document, code, message, page:, severity:)
      end

      def anchors_vs_records(stat)
        return if stat.anchors.nil? || stat.records.nil? || stat.anchors.to_i == stat.records.to_i

        add('anchors_vs_records', :error, "#{stat.anchors} rank anchors but #{stat.records} records", stat.page)
      end

      def coverage(stat)
        ratio = self.class.ratio(stat)
        return if ratio.nil? || ratio >= COVERAGE_WARN

        severity = ratio < COVERAGE_ERROR ? :error : :warn
        add('coverage', severity, "#{stat.assigned_words}/#{stat.words} words assigned (#{(ratio * 100).round(1)}%)", stat.page)
      end

      # (skipped when the reader already flagged the page)
      def no_profile(stat)
        return if stat.profile_id.present? || stat.words.to_i.zero?
        return if Array(@document.flags).any? { |flag| flag.code.to_s == 'no_profile' && flag.page == stat.page }

        add('no_profile', :warn, 'no profile matched this page', stat.page)
      end
    end
  end
end

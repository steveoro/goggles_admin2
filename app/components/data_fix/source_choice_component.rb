# frozen_string_literal: true

module DataFix
  #
  # = DataFix::SourceChoiceComponent
  #
  # 0.20.31: the card of the source rule (DataFix::SourceChoice) below the Data-Fix stepper, on a source the rule covers
  # (DataFix::SourceChoiceLookup: a provider crawl linked to a FIN event, or the LT4 of a result PDF with such a crawl):
  # which source the rule chooses and why, a link to the result PDF (its Sources page, where it is read) and one to the
  # other source when this one is not chosen; on the crawl, the crawler's warnings ('crawlerWarnings') and the relay
  # results without a category (not staged). Informative (alert-info) when the page shows the chosen source, a warning
  # otherwise. Renders nothing for a source outside 'results.new/<season>' or not covered.
  #
  class SourceChoiceComponent < ViewComponent::Base
    WARNINGS_LIMIT = 5
    # (0.20.46) Part of the cache key of #crawl_facts: bump it when the facts read from a crawl file change.
    CRAWL_FACTS_VERSION = 1

    # - source_path: the Data-Fix source; data_root: the Sources data root (the Sources routes resolve paths against it).
    def initialize(source_path:, id: 'data-fix-source-choice', data_root: Sources.data_root)
      super()
      @source_path = source_path.to_s
      @id = id
      @data_root = data_root
    end

    def render? = choice.present?

    protected

    attr_reader :id

    def choice
      return @choice if defined?(@choice)

      in_results_new = @source_path.present? &&
                       PdfResults::ExtractionPaths.season_folder(Pathname.new(@source_path), PdfResults::Extraction::OUTPUT_FOLDER).present?
      @choice = in_results_new ? SourceChoiceLookup.call(@source_path) : nil
    end

    # True when the page shows the crawl the rule weighs (else the LT4 of a result PDF).
    def on_crawl? = File.basename(@source_path) == File.basename(choice.crawl_path.to_s)

    # True when the page shows the source the rule chooses.
    def chosen_here? = on_crawl? ? choice.crawl? : choice.pdf?

    def css_class = chosen_here? ? 'alert-info' : 'alert-warning'

    def title
      key = if on_crawl?
              { crawl: 'crawl', pdf: 'crawl_not_used' }.fetch(choice.source, 'crawl_waiting')
            else
              { pdf: 'pdf_with_fallback', crawl: 'pdf_not_used' }.fetch(choice.source, 'pdf_waiting')
            end
      t("data_fix.source_choice.title.#{key}", provider:)
    end

    def reason_text = t("data_fix.source_choice.reasons.#{choice.reason}", pdf: pdf_name, provider:)

    def provider = t("data_fix.source_choice.providers.#{choice.provider}", default: choice.provider.to_s)

    def pdf_name = choice.pdf_path ? File.basename(choice.pdf_path) : ''

    # The PDF path relative to the data root (the 'path' param of the Sources PDF page), nil without one.
    def pdf_relative
      return @pdf_relative if defined?(@pdf_relative)

      @pdf_relative = begin
        guard = Sources::FileGuard.new(root: @data_root)
        choice.pdf_path && File.file?(choice.pdf_path) ? guard.relative(guard.resolve!(choice.pdf_path)) : nil
      rescue Sources::FileGuard::Refused
        nil
      end
    end

    def pdf_label = t("data_fix.source_choice.#{choice.reason == :pdf_unread ? 'read_pdf' : 'open_pdf'}")

    # The source to review instead of this one (the PDF's LT4 read well, or the crawl standing in), or nil.
    def other_path
      if on_crawl? then choice.pdf_lt4_path if choice.pdf?
      elsif choice.crawl? then choice.crawl_path
      end
    end

    def other_label = t("data_fix.source_choice.#{on_crawl? ? 'review_pdf_source' : 'review_crawl'}")

    # (0.20.39) The FIN event of the crawl when the card offers the board row's "Switch to the PDF" (POST
    # season_board/handover: SeasonBoard::ResultsHandover moves the crawl's steps to the backup folder, then the PDF's
    # LT4 is prepared), else nil: on the crawl, the rule choosing the PDF with a known error count (as the handover
    # requires: ResultsHandover#pdf_turned_good?), the crawl in the folder of the board's season.
    def switch_fin_event_id
      return @switch_fin_event_id if defined?(@switch_fin_event_id)

      @switch_fin_event_id = (SeasonBoard::SourceProbe.new.call(@source_path, full: false)[:fin_event_id] if switch_offered?)
    end

    def switch_offered?
      on_crawl? && choice.pdf? && choice.pdf_checked && File.basename(File.dirname(@source_path)) == SeasonBoard::Builder.latest_season&.id.to_s
    end

    def crawler_warnings = crawl_facts[:warnings]

    # (0.20.34) The PDF against the crawl (DataFix::CrawlComparisonSummary), when both LT4 files exist; nil otherwise.
    def comparison
      return @comparison if defined?(@comparison)

      pdf_lt4 = choice.pdf_lt4_path
      crawl = choice.crawl_path
      @comparison = (DataFix::CrawlComparisonSummary.call(pdf_lt4_path: pdf_lt4, crawl_path: crawl) if pdf_lt4.present? && crawl.present? &&
                                                                                                       File.file?(pdf_lt4) && File.file?(crawl))
    end

    # The fields that differ, as 'time 2, team 1'.
    # The fields that differ, named in the page language (0.20.40; the field name itself when it has no label).
    def comparison_fields
      comparison.different.map do |field, count|
        "#{t("data_fix.source_choice.comparison.fields.#{field.to_s.parameterize(separator: '_')}", default: field.to_s)} #{count}"
      end.join(', ')
    end

    # The relay results of the crawl without a category (Data-Fix cannot stage them).
    def relays_without_category = crawl_facts[:relays_without_category]

    # What the card shows of the crawl ({ warnings:, relays_without_category: }), read once per version of the file
    # (Rails.cache, keyed by path, time and size, and CRAWL_FACTS_VERSION: the stepper renders the card on every step page).
    def crawl_facts
      @crawl_facts ||= if on_crawl? && File.file?(@source_path)
                         stat = File.stat(@source_path)
                         key = ['data_fix/source_choice/crawl', CRAWL_FACTS_VERSION, @source_path, stat.mtime.to_f, stat.size]
                         Rails.cache.fetch(key) { read_crawl_facts }
                       else
                         { warnings: [], relays_without_category: 0 }
                       end
    end

    def read_crawl_facts
      data = JSON.parse(File.read(@source_path))
      data = {} unless data.is_a?(Hash)
      { warnings: Array(data['crawlerWarnings']).map(&:to_s), relays_without_category: uncategorized_relays(data['events']) }
    rescue JSON::ParserError, SystemCallError
      { warnings: [], relays_without_category: 0 }
    end

    def uncategorized_relays(events)
      Array(events).select { |event| event.is_a?(Hash) && event['relay'] }
                   .sum { |event| Array(event['results']).count { |result| result.is_a?(Hash) && result['category'].blank? } }
    end
  end
end

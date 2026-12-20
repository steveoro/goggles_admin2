# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::SourceChoices
  #
  # 0.20.39 (moved from Builder, 0.20.31): the source rule (DataFix::SourceChoice) applied to the DiskIndex entries of a
  # season, for every reader of DiskIndex::Entry#results_source: the Season board (Builder), the Sources Results tab
  # (Sources::Index::Results) and the Health meetings check. An entry holding a linked provider crawl and no FIN results
  # crawl gets its #source_choice: the result PDFs of its FIN event (PdfReadings, read lazily, once per FIN event)
  # against the crawl. Every source carrying results other than the crawls and the LT4s of the row's PDFs is a FIN crawl.
  #
  class SourceChoices
    def initialize(season_id:, data_dir:)
      @readings = PdfReadings.new(season_id:, data_dir:)
    end

    # Sets the #source_choice of +entry+ (a DiskIndex::Entry, or nil) when the rule covers it; returns +entry+.
    def apply!(entry)
      crawl = entry&.fin_event_id && entry.provider_results_source
      return entry unless crawl

      readings = @readings.for(entry.fin_event_id)
      entry.source_choice = DataFix::SourceChoice.call(readings:, crawl:) unless fin_results_crawl?(entry, readings)
      entry
    end

    private

    def fin_results_crawl?(entry, readings)
      pdf_lt4_names = readings.map { |reading| PdfResults::ExtractionPaths.lt4_path_for(reading.pdf_path)&.basename.to_s }
      entry.sources.any? { |src| src.results? && src.files? && !src.provider_crawl? && pdf_lt4_names.exclude?(File.basename(src.lt4_path.to_s)) }
    end
  end
end

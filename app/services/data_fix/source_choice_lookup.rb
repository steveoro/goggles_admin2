# frozen_string_literal: true

module DataFix
  #
  # = DataFix::SourceChoiceLookup
  #
  # 0.20.31: the source rule (DataFix::SourceChoice) of one Data-Fix source, for Phase 1 ('_meta.source_choice'), the
  # Step 1 card (DataFix::SourceChoiceComponent) and the prepare job's backstop. The Season board decides the same rule
  # per row (SeasonBoard::Builder); this lookup sees one file and its folder only, so it does not look for a FIN results
  # crawl of the same row (which the board would prepare instead).
  #
  # .call(source_path) → a SourceChoice::Choice, or nil when the rule does not cover the source:
  # - a provider crawl (FICR, Go&Swim) linked to a FIN event: weighed against the result PDFs of that event
  #   (SeasonBoard::PdfReadings, the 'pdfs/<season>' folder of the same data root);
  # - the LT4 of a result PDF ('<base>-lt4.json' next to 'pdfs/<season>/<base>.pdf') whose FIN event has a linked
  #   provider crawl in the same folder (the newest one).
  # Head-only probes (SeasonBoard::SourceProbe); never raises.
  #
  module SourceChoiceLookup
    module_function

    def call(source_path)
      path = source_path.presence && Pathname.new(source_path.to_s)
      return unless path&.file?

      facts = probe.call(path.to_s, full: false)
      fin_event_id = facts[:fin_event_id]
      crawl = fin_event_id && crawl_for(path, facts)
      crawl && SourceChoice.call(readings: readings(path, fin_event_id), crawl:)
    rescue StandardError => e
      Rails.logger.warn("[DataFix::SourceChoiceLookup] #{File.basename(source_path.to_s)}: #{e.class}: #{e.message}")
      nil
    end

    # The crawl the rule weighs for the source: the source itself (a provider crawl), else the linked crawl of a PDF's
    # LT4, else nil.
    def crawl_for(path, facts)
      return SourceChoice::Crawl.new(lt4_path: path.to_s, lt2_path: nil, provider: facts[:provider]) if provider?(facts)

      linked_crawl(path, facts[:fin_event_id]) if PdfResults::ExtractionPaths.pdf_path_for(path)&.file?
    end

    # The newest provider crawl of the folder of +path+ linked to +fin_event_id+ (a SourceChoice::Crawl), or nil.
    def linked_crawl(path, fin_event_id)
      others = path.dirname.glob("*#{PdfResults::ExtractionPaths::LT4_SUFFIX}").reject { |other| other == path }
      others.sort_by { |other| -other.mtime.to_f }.each do |other|
        facts = probe.call(other.to_s, full: false)
        return SourceChoice::Crawl.new(lt4_path: other.to_s, lt2_path: nil, provider: facts[:provider]) if provider?(facts) && facts[:fin_event_id] == fin_event_id
      end
      nil
    end

    def provider?(facts) = SeasonBoard::DiskIndex::PROVIDERS.include?(facts[:provider])

    def readings(path, fin_event_id)
      season_dir = path.dirname
      SeasonBoard::PdfReadings.new(season_id: season_dir.basename.to_s, data_dir: season_dir.dirname.dirname).for(fin_event_id)
    end

    def probe = SeasonBoard::SourceProbe.new
  end
end

# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::PdfReadings
  #
  # 0.20.31: the readings of a season's result PDFs ('pdfs/<season>'), by FIN event id, for the source rule of a board
  # row holding a linked provider crawl (DataFix::SourceChoice). Read-only and lazy: the PDF → FIN event map is built on
  # the first call (the download ledger read once, by file name or alias; PdfResults::SourceLink only for a PDF the
  # ledger does not link, as PdfExtractPlanner does); the extraction states (PdfResults::ScanState) are read only for
  # the PDFs of the FIN events asked for.
  #
  # The status of a reading (.reading_of):
  # - :unread     no extraction state (nor its LT4), a legacy scan, an extraction queued, running (or left stale) or
  #               refused, or a reading with validation errors by an older version of its profile (the current one may
  #               read it);
  # - :ok         the extraction wrote (or found) its LT4; errors: the validation error count of its report (nil when
  #               unknown: also an LT4 on disk without an extraction state, e.g. written by rake pdf_results:extract);
  # - :no_profile no layout profile matched;
  # - :failed     the extraction failed.
  #
  class PdfReadings
    Reading = DataFix::SourceChoice::Reading

    def initialize(season_id:, data_dir: DiskIndex.default_data_dir)
      @data_dir = Pathname.new(data_dir)
      @season_id = season_id.to_s
      @readings = {}
    end

    # The readings (DataFix::SourceChoice::Reading) of the PDFs of +fin_event_id+, by file name.
    def for(fin_event_id)
      key = fin_event_id.to_s
      @readings[key] ||= Array(pdfs_by_fin[key]).sort_by { |path| path.basename.to_s }.map { |path| self.class.reading_of(path) }
    end

    # The reading of the PDF at +pdf_path+ (+state+: its PdfResults::ScanState, nil for none).
    def self.reading_of(pdf_path, state = PdfResults::ScanState.read(pdf_path))
      lt4_path = state&.lt4_path || PdfResults::ExtractionPaths.lt4_path_for(pdf_path)&.to_s
      status = status_of(state, lt4_path)
      ok = status == :ok
      Reading.new(pdf_path: pdf_path.to_s, status:, errors: ok ? state&.report&.dig('errors') : nil, lt4_path: ok ? lt4_path : nil)
    end

    def self.status_of(state, lt4_path)
      return unknown_reading?(state, lt4_path) ? :ok : :unread unless ended?(state)

      case state.outcome
      when 'ok', 'exists' then outdated_with_errors?(state, lt4_path) ? :unread : :ok
      when 'no_profile' then :no_profile
      else :failed
      end
    end

    # An LT4 on disk without the state of an extraction (written by rake pdf_results:extract, or kept across an ops DB
    # reset): a reading whose errors are unknown.
    def self.unknown_reading?(state, lt4_path) = (state.nil? || state.legacy?) && lt4_path.present? && File.file?(lt4_path)

    # An extraction that ran and ended (neither queued nor running, nor refused before it started).
    def self.ended?(state) = state.present? && state.extraction? && !state.refused? && !state.queued? && !state.running?

    def self.outdated_with_errors?(state, lt4_path)
      state.report&.dig('errors').to_i.positive? && PdfResults::ProfileStaleness.entry_for(lt4_path).present?
    end
    private_class_method :status_of, :unknown_reading?, :ended?, :outdated_with_errors?

    private

    # { FIN event id => [real PDF Pathname] }.
    def pdfs_by_fin
      @pdfs_by_fin ||= PdfExtractPlanner::PdfFolder.new(data_dir: @data_dir, season_id: @season_id).paths
                                                   .group_by { |path| fin_event_id_of(path) }.except(nil)
    end

    def fin_event_id_of(path)
      url = ledger_entries[path.basename.to_s]&.dig('meetingURL').presence
      return FINEventId.parse(url) if url

      link = PdfResults::SourceLink.call(pdf_path: path.to_s, data_root: @data_dir)
      FINEventId.parse_any(link['meetingURL'], link['manifestURL'])
    rescue StandardError => e
      Rails.logger.warn("[SeasonBoard::PdfReadings] link of #{path.basename} unreadable: #{e.class}: #{e.message}")
      nil
    end

    # { file name or alias => ledger entry } of the download ledger ({} without one).
    def ledger_entries
      @ledger_entries ||= begin
        files = Sources::Cleanup::PdfLedger.new(@data_dir.join(PdfResults::Extraction::PDF_FOLDER, @season_id)).read&.dig('files') || {}
        files.each_with_object({}) do |(name, entry), map|
          next unless entry.is_a?(Hash)

          map[name] = entry
          Array(entry['aliases']).each { |alias_name| map[alias_name.to_s] ||= entry }
        end
      end
    end
  end
end

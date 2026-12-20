# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::PdfReadings
  #
  # 0.20.31: the readings of a season's result PDFs ('pdfs/<season>'), by FIN event id, for the source rule of a board
  # row holding a linked provider crawl (DataFix::SourceChoice). Read-only and lazy: the PDF → FIN event map is built on
  # the first call (the download ledger read once, by file name; an alias of a ledger entry still on disk is skipped,
  # as PdfExtractPlanner never extracts it; PdfResults::SourceLink only for a PDF the ledger does not link, as
  # PdfExtractPlanner does); the extraction states (PdfResults::ScanState) are read only for
  # the PDFs of the FIN events asked for.
  #
  # The status of a reading (.reading_of):
  # - :unread     no extraction state (nor its LT4), a legacy scan (whatever LT4 is on disk), an extraction queued,
  #               running (or left stale) or refused, the outcome of an extraction of an earlier copy of the PDF (the
  #               crawler replaces a republished PDF under the same name: size or time differ from the state's 'file'),
  #               a reading with validation errors by an older version of its profile (the current one may read it),
  #               or an ok one whose LT4 is no longer on disk (moved or deleted: nothing to prepare, to extract again);
  # - :ok         the extraction wrote (or found) its LT4; errors: the validation error count of its report (nil when
  #               unknown: also an LT4 on disk without any extraction state, e.g. written by rake pdf_results:extract);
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
      status = status_of(pdf_path, state, lt4_path)
      ok = status == :ok
      Reading.new(pdf_path: pdf_path.to_s, status:, errors: ok ? state&.report&.dig('errors') : nil, lt4_path: ok ? lt4_path : nil)
    end

    def self.status_of(pdf_path, state, lt4_path)
      return unknown_reading?(state, lt4_path) ? :ok : :unread unless ended?(state)
      return :unread if replaced?(pdf_path, state)

      case state.outcome
      when 'ok', 'exists' then outdated_with_errors?(state, lt4_path) || !File.file?(lt4_path.to_s) ? :unread : :ok
      when 'no_profile' then :no_profile
      else :failed
      end
    end

    # An LT4 on disk without any extraction state (written by rake pdf_results:extract, or kept across an ops DB
    # reset): a reading whose errors are unknown. (A legacy scan replaced the state of the extraction: not a reading.)
    def self.unknown_reading?(state, lt4_path) = state.nil? && lt4_path.present? && File.file?(lt4_path)

    # The PDF on disk is not the one the extraction read (PdfExtractPlanner::PdfFolder.settled? uses the same check).
    def self.replaced?(pdf_path, state) = state.file.present? && state.file != PdfResults::ScanState.file_signature(pdf_path)

    # An extraction that ran and ended (neither queued nor running, nor refused before it started).
    def self.ended?(state) = state.present? && state.extraction? && !state.refused? && !state.queued? && !state.running?

    def self.outdated_with_errors?(state, lt4_path)
      state.report&.dig('errors').to_i.positive? && PdfResults::ProfileStaleness.entry_for(lt4_path).present?
    end
    private_class_method :status_of, :unknown_reading?, :replaced?, :ended?, :outdated_with_errors?

    private

    # { FIN event id => [real PDF Pathname] }.
    def pdfs_by_fin
      @pdfs_by_fin ||= PdfExtractPlanner::PdfFolder.new(data_dir: @data_dir, season_id: @season_id).paths
                                                   .reject { |path| ledger_aliases.include?(path.basename.to_s) }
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

    # { file name => ledger entry } of the download ledger ({} without one).
    def ledger_entries
      @ledger_entries ||= (Sources::Cleanup::PdfLedger.new(@data_dir.join(PdfResults::Extraction::PDF_FOLDER, @season_id)).read&.dig('files') || {})
                          .select { |_name, entry| entry.is_a?(Hash) }
    end

    # The alias names of the ledger entries (copies of a ledger PDF under another name: never extracted).
    def ledger_aliases
      @ledger_aliases ||= (ledger_entries.values.flat_map { |entry| Array(entry['aliases']).map(&:to_s) } - ledger_entries.keys).to_set
    end
  end
end

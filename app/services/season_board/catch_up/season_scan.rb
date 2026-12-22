# frozen_string_literal: true

module SeasonBoard
  class CatchUp
    #
    # = SeasonBoard::CatchUp::SeasonScan
    #
    # (0.20.53) One season of the pair: its waiting sources holding results (Candidate: the active source of each disk
    # entry, PipelineIndex.active_source; a result-free file, or a structure-only review, is never one) and the result
    # PDFs of 'pdfs/<season>' worth reading (rule 1 of SeasonBoard::CatchUp). Reads only.
    #
    class SeasonScan
      Candidate = Data.define(:item, :source, :entry, :facts)

      # - season_id; data_dir: the 'crawler/data' folder;
      # - disk / db / pipeline: the season's DiskIndex, DbIndex and PipelineIndex (built when nil).
      def initialize(season_id:, data_dir:, disk: nil, db: nil, pipeline: nil)
        @season_id = season_id.to_i
        @data_dir = Pathname.new(data_dir)
        @disk = disk || DiskIndex.new(season_id: @season_id, data_dir: @data_dir)
        @db = db || DbIndex.new(season_id: @season_id)
        @pipeline = pipeline || PipelineIndex.new(season_id: @season_id)
      end

      # The waiting sources holding results (Candidate), in no particular order.
      def candidates
        @candidates ||= entries.filter_map do |entry|
          source = PipelineIndex.active_source(entry)
          next unless source&.results? && source.files?

          Candidate.new(item: item(source.review_path, source.base), source:, entry:, facts: @pipeline.for_entry(entry))
        end
      end

      # (0.20.53 final review M5) The entries whose source in review holds no results (a structure-only review) while a
      # source with results of the same meeting waits (Candidate, the review's): never prepared by the pass, the review
      # is switched to the results by hand in Data-Fix.
      def switches
        @switches ||= entries.filter_map do |entry|
          source = PipelineIndex.active_source(entry)
          next unless source && !source.results? && entry.results_source.present?

          Candidate.new(item: item(source.review_path, source.base), source:, entry:, facts: @pipeline.for_entry(entry))
        end
      end

      # The PDFs to read (Item); the skip reason of each other one goes into +skipped+ (base => Symbol): a file rule of
      # PdfExtractPlanner::PdfFolder (:lt4_exists, :legacy_output, :duplicate, :pending, :settled), :crawl_results (a
      # waiting source of the same name or meeting holds results), :unplaced, :cancelled, :results_in_db.
      def pdf_items(skipped)
        folder = PdfExtractPlanner::PdfFolder.new(data_dir: @data_dir, season_id: @season_id)
        folder.paths.filter_map do |path|
          base = path.basename('.pdf').to_s
          reason = pdf_skip_reason(folder, path, base)
          reason ? (skipped[base] = reason) && nil : item(path.to_s, base)
        end
      end

      private

      def entries
        (@disk.entries.values + @disk.unmatched).uniq.select { |entry| entry.sources.any? }
      end

      def pdf_skip_reason(folder, path, base)
        reason = folder.reason(path, PdfResults::ScanState.read(path))
        return reason if reason
        return :crawl_results if results_bases.include?(base.delete_suffix('-res'))

        meeting_reason(placement.meeting_for(path))
      end

      # The skip reason of the meeting the PDF is placed on (nil: to read).
      def meeting_reason(meeting)
        return :unplaced unless meeting
        return :cancelled if meeting[:cancelled]
        return :results_in_db if meeting[:results]

        :crawl_results if crawl_results?(meeting[:fin_event_id])
      end

      # A waiting source of the meeting's FIN event holds results.
      def crawl_results?(fin_event_id) = fin_event_id.present? && @disk.for(fin_event_id)&.results_source.present?

      def results_bases = @results_bases ||= entries.flat_map(&:sources).select(&:results?).to_set(&:base)

      def placement = @placement ||= PdfPlacement.new(db_index: @db)

      def item(path, base) = Item.new(season_id: @season_id, path:, base:, date: CatchUp.date_of(base), name: CatchUp.name_of(base))
    end
  end
end

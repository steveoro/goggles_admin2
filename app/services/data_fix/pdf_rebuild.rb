# frozen_string_literal: true

module DataFix
  #
  # = DataFix::PdfRebuild
  #
  # After a forced re-extraction of a result PDF (a fixed layout profile, PdfExtractJob with +rebuild+), drops only
  # the Data-Fix phases the new extraction changed: the phases whose section of the source differs from the previous
  # extraction (PdfResults::Lt4Sections, against the backup the extraction wrote) plus the phases built on them
  # (Pipeline.downstream_of) are invalidated (backed up, deleted). Edits are discarded only on the operator's approval
  # (origin 'operator'); an automatic run finding one of those phases edited (an edit made after the planner looked)
  # deletes nothing: the source is blocked as "source changed under edits" (refused :edited, the step header then
  # offers "Rebuild (discard edits)"). While another owner holds the build lease nothing is touched (refused :leased:
  # PdfExtractJob retries through DataFixPdfRebuildJob). Every other existing phase is kept, edits included, and re-stamped on the new source
  # (Pipeline#rebase_source!: the 'source' input is the digest of the whole file, so it would look stale otherwise).
  # Without the previous extraction every phase is dropped.
  #
  # Then queues the prepare of the source with the origin of the run (SeasonBoard::Scheduler.prepare!: it builds the
  # dropped phases; an automatic one is refused by DataFixPrepareJob when automatic prepares are off or the source holds
  # edits, and the row is busy meanwhile, so the planner pass after the extraction does not queue a second one).
  # Records the event 'datafix.pdf_rebuilt'.
  #
  # == Usage
  #   DataFix::PdfRebuild.call(lt4_path:, old_lt4_path: result.backup_path, origin: 'operator', season_id: 262)
  #   # => Result(changed: [2, 5], discarded: [2, 3, 5], kept: [1, 4], refused: false)   # refused: false | :edited | :leased
  #
  class PdfRebuild
    Result = Data.define(:changed, :discarded, :kept, :refused)

    def self.call(lt4_path:, old_lt4_path:, origin:, season_id:, fin_event_id: nil)
      new(lt4_path:, old_lt4_path:, origin:, season_id:, fin_event_id:).call
    end

    def initialize(lt4_path:, old_lt4_path:, origin:, season_id:, fin_event_id: nil)
      @lt4_path = lt4_path.to_s
      @old_lt4_path = old_lt4_path.to_s.presence
      @origin = origin.to_s == 'auto' ? 'auto' : 'operator'
      @season_id = season_id
      @fin_event_id = fin_event_id.to_s.presence
    end

    def call
      pipeline = Pipeline.for(@lt4_path, progress: Import::Progress::Null.new, actor: @origin == 'auto' ? :auto : :operator)
      changed = PdfResults::Lt4Sections.changed_phases(read_json(@old_lt4_path), read_json(@lt4_path))
      targets = (changed + Pipeline.downstream_of(changed)).uniq.sort
      existing = Pipeline::PHASES.select { |phase| pipeline.phase_exists?(phase) }
      outcome = targets.any? ? pipeline.invalidate!(phases: targets, reason: :pdf_reextracted, force: @origin == 'operator') : {}
      return Result.new(changed:, discarded: [], kept: existing, refused: :leased) if outcome[:leased]

      kept = existing - targets
      kept.each { |phase| pipeline.rebase_source!(phase) }
      return Result.new(changed:, discarded: [], kept: existing, refused: :edited) if outcome[:refused]

      result = Result.new(changed:, discarded: existing & targets, kept:, refused: false)
      record_event(result)
      queue_prepare
      result
    end

    private

    def read_json(path)
      return unless path && File.file?(path)

      data = JSON.parse(File.read(path))
      data.is_a?(Hash) ? data : nil
    rescue JSON::ParserError, SystemCallError
      nil
    end

    def queue_prepare
      SeasonBoard::Scheduler.prepare!(season_id: @season_id, source_path: @lt4_path, origin: @origin, fin_event_id: @fin_event_id)
    end

    def record_event(result)
      Ops.record_event!(kind: 'datafix.pdf_rebuilt', actor: @origin == 'auto' ? 'job' : 'operator', season_id: @season_id,
                        subject_type: 'source', subject_key: @lt4_path,
                        data: { changed: result.changed, discarded: result.discarded, kept: result.kept })
    end
  end
end

# frozen_string_literal: true

module DataFix
  # OverwriteMetadata: normalization/access layer for the Phase 5
  # 'individual_result_overwrite' metadata block. Since snapshot v4 the block separates
  # non-destructive correction mode from destructive purge mode and stores a
  # correct/keep/delete action per candidate; v5 (0.10.121) changed the default actions
  # (DataFix::IndividualResultOverwriteReconciler).
  #
  # The block is stored under '_meta.individual_result_overwrite' (META_KEY); the readers and writers of the raw
  # block (#read_overwrite_metadata!, #stored_overwrite, #store_overwrite!) take another +key:+ for the block of
  # another reconciler.
  #
  # The block is (re)built from the current discovery by #refresh_overwrite: at the end of every Phase 5 build
  # (Pipeline::Recipes.build_phase5), by the Step 5 toggle and by a Step 5 or commit summary GET finding no current
  # block (valid, of the current snapshot version). After every change of the block the Step 5 controller checks the
  # ranks again (Import::Phase5Steps::ProgramRanks: an action may move a result in or out of a program).
  # The switches and the operator choices (by source MIR id) survive a refresh. Every write replaces only this block
  # of the file re-read right before it (#store_overwrite!), under the build lease of the source.
  #
  # A block holding a snapshot older than the current version is not current (#current_overwrite?): the review GETs
  # and every build rebuild it, telling an operator choice from a stored default by the default of the stored version
  # (#carry_choice), and the commit refuses it (#outdated_snapshot_error), so an old default is never read as a choice.
  module OverwriteMetadata
    module_function

    META_KEY = 'individual_result_overwrite'
    # The reasons a correction moves an existing result to another program (#move_reason_counts).
    MOVE_REASONS = %w[category gender session outcome].freeze

    def overwrite_phase5_path_for(file_path)
      raise ArgumentError, 'Missing file path' if file_path.blank?

      resolver = SourceResolver.new
      source_path = resolver.resolve_working_source_path(file_path)
      phase5_path = resolver.default_phase_path_for(source_path, 5)
      raise ArgumentError, 'Phase 5 file not found' unless File.exist?(phase5_path)

      phase5_path
    end

    # The payload and the normalized block of +key+; raises ArgumentError without a block and, for the individual
    # block, on a snapshot older than the current version (#outdated_snapshot_error: an action changed on it would
    # store its old defaults as current ones; a review GET rebuilds it first).
    def read_overwrite_metadata!(phase5_path, key: META_KEY)
      payload = JSON.parse(File.read(phase5_path))
      meta = payload['_meta']
      overwrite = meta.is_a?(Hash) ? meta[key] : nil
      raise ArgumentError, 'Individual-result overwrite metadata not found' unless overwrite.is_a?(Hash)

      outdated = key == META_KEY ? outdated_snapshot_error(overwrite) : nil
      raise ArgumentError, outdated if outdated

      [payload, normalize_overwrite(overwrite)]
    end

    def correction_enabled?(overwrite)
      return false unless overwrite.is_a?(Hash)
      return overwrite['correction_enabled'] == true if overwrite.key?('correction_enabled')

      overwrite['enabled'] == true
    end

    def purge_enabled?(overwrite)
      overwrite.is_a?(Hash) && overwrite['purge_enabled'] == true
    end

    def normalize_overwrite(overwrite)
      copy = JSON.parse(JSON.generate(overwrite))
      copy['correction_enabled'] = if copy.key?('correction_enabled')
                                     copy['correction_enabled'] == true
                                   else
                                     copy['enabled'] == true
                                   end
      copy['purge_enabled'] = copy['purge_enabled'] == true
      copy.delete('enabled')
      copy['snapshot'] = DataFix::IndividualResultOverwriteReconciler.normalize_snapshot(copy['snapshot']) if copy['snapshot'].is_a?(Hash)
      copy
    end

    # The normalized block, or nil when missing or malformed (a read path never raises: the commit preflight reports
    # an unreadable block as 'overwrite_snapshot_invalid' and the committer fails closed on it).
    def readable_overwrite(overwrite)
      return nil unless overwrite.is_a?(Hash)

      normalize_overwrite(overwrite)
    rescue ArgumentError, JSON::JSONError
      nil
    end

    # The block of a source never refreshed (shown, not stored, for a result-free source): correction on, purge off.
    def default_overwrite
      { 'correction_enabled' => true, 'purge_enabled' => false,
        'snapshot' => DataFix::IndividualResultOverwriteReconciler.snapshot([]) }
    end

    # True for a readable block holding a snapshot of the current version (no refresh needed by a review GET).
    def current_overwrite?(overwrite)
      overwrite.is_a?(Hash) && overwrite['snapshot'].is_a?(Hash) &&
        overwrite['snapshot']['version'].to_i == DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION &&
        readable_overwrite(overwrite).present?
    end

    # The block rebuilt from the current discovery. Without a stored block: correction on, purge off and the default
    # action of every candidate. With one: its two switches, and the stored action/merge of every candidate still
    # discovered (same source MIR id) when it was an operator choice still valid for the current candidate; any other
    # candidate takes its default. A malformed stored snapshot carries no choice.
    def refresh_overwrite(overwrite:, meeting_id:, import_rows:)
      candidates = DataFix::IndividualResultOverwriteReconciler.new(meeting_id:, import_rows:).discover
      choices = stored_choices(overwrite)
      version = stored_snapshot_version(overwrite)
      snapshot = DataFix::IndividualResultOverwriteReconciler.snapshot(
        candidates.map { |candidate| carry_choice(candidate, choices[candidate['id'].to_i], version:) }
      )
      stored_switches(overwrite).merge('snapshot' => snapshot)
    end

    # The version the stored snapshot of +overwrite+ was written with (nil without one).
    def stored_snapshot_version(overwrite)
      DataFix::IndividualResultOverwriteReconciler.overwrite_snapshot.stored_version(overwrite.is_a?(Hash) ? overwrite['snapshot'] : nil)
    end

    # The error message refusing the commit of a raw stored block whose snapshot is older than the current version
    # (its default actions are not the current ones: Step 5 or the commit summary rebuild it), nil otherwise (no
    # block, no snapshot, a current one; a malformed one is left to the snapshot checks).
    def outdated_snapshot_error(overwrite)
      version = stored_snapshot_version(overwrite)
      current = DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION
      return nil if version.nil? || version >= current

      "Outdated individual-result overwrite snapshot (v#{version}, current v#{current}): " \
        'open Step 5 or the commit summary to rebuild it'
    end

    # Refreshes the block of the Phase 5 file of +pipeline+ (staged rows and Phase 1 meeting read now) and stores it;
    # the caller holds the build lease. Returns the block, or nil for a result-free source with nothing staged (left
    # alone unless +skip_result_free+ is false). +keep_current+: a current block is returned as is (a review GET).
    # An optional block receives the refreshed block and returns the one to store (the toggle sets its switch).
    def refresh_phase5!(pipeline, keep_current: false, skip_result_free: true)
      phase5_path = pipeline.phase_path(5)
      stored = stored_overwrite(phase5_path)
      return readable_overwrite(stored) if keep_current && current_overwrite?(stored)

      import_rows = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: pipeline.source_path).to_a
      return nil if skip_result_free && import_rows.empty? && pipeline.source_resolver.source_result_free?(pipeline.source_path)

      phase1 = PhaseFileManager.new(pipeline.phase_path(1)).data
      overwrite = refresh_overwrite(overwrite: stored, meeting_id: phase1['id'] || phase1['meeting_id'], import_rows:)
      overwrite = yield(overwrite) if block_given?
      store_overwrite!(phase5_path, overwrite)
    end

    # Replaces only '_meta.individual_result_overwrite' (or '_meta.<key>') of the Phase 5 file, re-read right before
    # the atomic write: the programs, the build stamp and the edit markers written meanwhile (a build, another request)
    # are kept. Callers hold the build lease of the source. Returns +overwrite+.
    def store_overwrite!(phase5_path, overwrite, key: META_KEY)
      payload = JSON.parse(File.read(phase5_path))
      raise ArgumentError, 'Phase 5 file is not a JSON object' unless payload.is_a?(Hash)

      payload['_meta'] = (payload['_meta'].is_a?(Hash) ? payload['_meta'] : {}).merge(key => overwrite)
      write_phase5_payload!(phase5_path, payload)
      overwrite
    end

    # The raw block stored in a Phase 5 file (nil when missing or unreadable).
    def stored_overwrite(phase5_path, key: META_KEY)
      return nil unless File.exist?(phase5_path)

      payload = JSON.parse(File.read(phase5_path))
      meta = payload.is_a?(Hash) ? payload['_meta'] : nil
      meta.is_a?(Hash) ? meta[key] : nil
    rescue JSON::ParserError
      nil
    end

    def stored_switches(overwrite)
      return default_overwrite.except('snapshot') unless overwrite.is_a?(Hash)

      JSON.parse(JSON.generate(overwrite.except('enabled', 'snapshot')))
          .merge('correction_enabled' => correction_enabled?(overwrite), 'purge_enabled' => purge_enabled?(overwrite))
    end

    # Stored candidates by source MIR id ({} without a readable snapshot).
    def stored_choices(overwrite)
      snapshot = overwrite.is_a?(Hash) ? overwrite['snapshot'] : nil
      return {} unless snapshot.is_a?(Hash)

      Array(DataFix::IndividualResultOverwriteReconciler.normalize_snapshot(snapshot)['candidates']).index_by { |row| row['id'].to_i }
    rescue ArgumentError
      {}
    end

    # The current candidate with the stored action when that was an operator choice (an action differing from the
    # default of its stored row, by the rules of the stored snapshot +version+: an older snapshot's default is not a
    # choice) still valid for it. The merge flag of a carried deletion survives only while the merge target is
    # unchanged (else its default).
    def carry_choice(current, stored, version: DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION)
      reconciler = DataFix::IndividualResultOverwriteReconciler
      action = stored && stored['action'].to_s
      return current unless reconciler::ACTIONS.include?(action)
      return carry_default_merge(current, stored) if action == reconciler.default_action_for_version(stored, version)

      begin
        reconciler.validate_action_for_candidate!(current, action)
      rescue ArgumentError
        return current
      end
      chosen = current.merge('action' => action)
      merge = reconciler.default_merge?(chosen)
      merge &&= stored['merge'] == true if stored['merge_target_import_key'] == current['merge_target_import_key']
      chosen.merge('merge' => merge)
    end

    # A stored default deletion (a provable duplicate) keeps an operator's merge choice while the merge target is
    # unchanged; any other stored default leaves the current candidate as is.
    def carry_default_merge(current, stored)
      return current unless current['action'] == 'delete' && stored['action'] == 'delete' &&
                            stored['merge_target_import_key'] == current['merge_target_import_key']

      current.merge('merge' => current['merge'] == true && stored['merge'] == true)
    end

    # Returns the overwrite candidate (with 'id' as source MIR id) that has this
    # data_import_row as its merge target, or nil when no active action points here.
    def merge_target_for(data_import_row)
      return nil unless data_import_row.is_a?(GogglesDb::DataImportMeetingIndividualResult) &&
                        data_import_row.phase_file_path.present? &&
                        data_import_row.import_key.present?

      phase5_path = overwrite_phase5_path_for(data_import_row.phase_file_path)
      return nil unless File.exist?(phase5_path)

      _payload, overwrite = read_overwrite_metadata!(phase5_path)
      candidates = Array(overwrite.dig('snapshot', 'candidates'))
      correction_enabled = correction_enabled?(overwrite)
      purge_enabled = purge_enabled?(overwrite)
      merge_candidate = candidates.find do |candidate|
        active = (candidate['action'] == 'correct' && correction_enabled) || (candidate['action'] == 'delete' && purge_enabled)
        active && candidate['merge_target_import_key'] == data_import_row.import_key
      end
      merge_candidate&.slice('id', 'action', 'merge_target_state', 'reconciliation_kind', 'merge_target_program_key')
    rescue StandardError => e
      Rails.logger.warn("[DataFix::OverwriteMetadata] merge_target_for failed: #{e.message}")
      nil
    end

    def write_phase5_payload!(phase5_path, payload)
      temporary_path = "#{phase5_path}.tmp-#{Process.pid}-#{SecureRandom.hex(6)}"
      File.write(temporary_path, JSON.pretty_generate(payload))
      File.rename(temporary_path, phase5_path)
    ensure
      FileUtils.rm_f(temporary_path) if temporary_path
    end

    # Why the commit moves existing results (MOVE_REASONS => count): the 'correct' actions of +overwrite+ (a normalized
    # block) when correction mode is on, each counted under every reason it has (a result can change category and
    # session at once). 'category', 'gender', 'session': the program of the existing result differs from the one of
    # its target row in that part; 'outcome': exactly one of them is disqualified or without a time (the
    # 'outcome_change' review reason of DataFix::OverwriteReviewClassifier). All zero without correction mode.
    def move_reason_counts(overwrite)
      counts = MOVE_REASONS.index_with(0)
      return counts unless correction_enabled?(overwrite)

      Array(overwrite.dig('snapshot', 'candidates')).each do |candidate|
        next unless candidate['action'] == 'correct'

        move_reasons_of(candidate).each { |reason| counts[reason] += 1 }
      end
      counts
    end

    # The non-zero #move_reason_counts of the block stored in +phase5_meta+ (the '_meta' of a Phase 5 file); {} without
    # a readable block (the commit summary lists them under its corrections row).
    def move_reasons_in(phase5_meta)
      stored = phase5_meta.is_a?(Hash) ? phase5_meta[META_KEY] : nil
      move_reason_counts(readable_overwrite(stored)).select { |_reason, count| count.positive? }
    end

    # The MOVE_REASONS of one candidate (see #move_reason_counts).
    def move_reasons_of(candidate)
      target = candidate['merge_target_program_key'].to_s.split('-', 4)
      own = candidate['meeting_program_key'].to_s.split('-', 4)
      reasons = { 'session' => 0, 'category' => 2, 'gender' => 3 }.filter_map do |reason, index|
        reason if target[index].present? && own[index].present? && target[index] != own[index]
      end
      reasons << 'outcome' if Array(candidate['review_reasons']).include?('outcome_change')
      MOVE_REASONS & reasons
    end

    def overwrite_counts(snapshot)
      candidates = Array(snapshot['candidates'])
      correct = candidates.count { |candidate| candidate['action'] == 'correct' }
      delete = candidates.count { |candidate| candidate['action'] == 'delete' }
      keep = candidates.count { |candidate| candidate['action'] == 'keep' }
      merge = candidates.count { |candidate| candidate['action'] == 'delete' && candidate['merge'] == true && candidate['target_state'] == 'target_bound' }
      review = candidates.count { |candidate| candidate['review_required'] == true || candidate['target_state'] == 'target_conflict' }
      {
        selected_count: correct + delete,
        correct_count: correct,
        delete_count: delete,
        keep_count: keep,
        merge_count: merge,
        review_count: review,
        total_count: candidates.size
      }
    end
  end
end

# frozen_string_literal: true

module DataFix
  # = OverwriteSnapshot
  #
  # The snapshot / action / validation layer of an overwrite reconciler (DataFix::IndividualResultOverwriteReconciler):
  # the candidate rows stored in a Phase 5 '_meta' block, each one with an operator action (correct in place, keep,
  # delete) and a merge flag; the per-row and bulk updates of those choices; the checks of a stored snapshot against
  # the current discovery (scope, merge target, review fingerprint: a drifted active row fails closed); the commit plan.
  #
  # Snapshot format (v4, v5): { 'version' => 5, 'candidates' => [{ 'id', 'action', 'merge', 'target_state',
  # 'merge_target_*', 'review_reasons', 'review_required', ... }] } (v5 changed the default actions of the individual
  # reconciler, not the shape). Older versions are normalized on read (#normalize): a snapshot without a version is a
  # v2 one; a v2 row has no target state (guessed, flagged 'target_state_inferred'); a pre-v4 row has a 'selected'
  # flag instead of an action. #stored_version tells the version a snapshot was written with.
  #
  # The reconciler configures the layer: its metadata key, snapshot versions, the labels of its error messages, the
  # scope keys (a stored row must match the current one on them), the review fingerprint keys, its default action and
  # its commit-plan target (callables), and gives the current discovery to the checks (a callable, run only when some
  # stored row has an action).
  #
  # @author Steve A.
  #
  class OverwriteSnapshot
    ACTIONS = %w[correct keep delete].freeze

    attr_reader :metadata_key, :version, :supported_versions, :label, :row_label, :scope_keys, :fingerprint_keys

    # == Params:
    # - metadata_key: the key of the block under the Phase 5 '_meta' (see DataFix::OverwriteMetadata)
    # - version: the snapshot version written
    # - supported_versions: the snapshot versions read (a snapshot without a version is a v2 one)
    # - label: the subject of the error messages (e.g. 'individual-result': "Unknown individual-result overwrite ...")
    # - row_label: the name of a candidate row in the error messages (e.g. 'MIR': "Stale ... for MIR 123")
    # - scope_keys: the keys a stored row must share (as integers) with the current one to stay valid
    # - fingerprint_keys: the review fields compared (as strings) when the stored row carries them
    # - default_action: callable(candidate) => the action of a candidate without an operator choice
    # - plan_target: callable(current candidate) => the target of a planned correction or merge in the commit plan
    def initialize(metadata_key:, version:, supported_versions:, label:, row_label:, scope_keys:, fingerprint_keys:,
                   default_action:, plan_target:)
      @metadata_key = metadata_key
      @version = version
      @supported_versions = supported_versions
      @label = label
      @row_label = row_label
      @scope_keys = scope_keys
      @fingerprint_keys = fingerprint_keys
      @default_action = default_action
      @plan_target = plan_target
    end

    # A new snapshot of the discovered +candidates+ (each one keeps its action and merge flag when present, else
    # takes its defaults).
    def snapshot(candidates)
      {
        'version' => version,
        'candidates' => Array(candidates).map do |candidate|
          stringify_keys(candidate).tap do |entry|
            entry['action'] = default_action_for(entry) unless ACTIONS.include?(entry['action'].to_s)
            entry['merge'] = default_merge?(entry) unless entry.key?('merge')
            entry['review_reasons'] = Array(entry['review_reasons'])
          end
        end
      }
    end

    # The normalized +snapshot+ with the candidate +candidate_id+ yielded for an update (raises for an unknown id).
    def update_candidate(snapshot, candidate_id)
      snapshot = normalize(snapshot)
      candidates = Array(snapshot['candidates'])
      candidate = candidates.find { |entry| entry['id'].to_i == candidate_id.to_i }
      raise ArgumentError, "Unknown #{label} overwrite candidate #{candidate_id}" unless candidate

      yield(candidate)
      snapshot.merge('version' => version, 'candidates' => candidates)
    end

    def update_action(snapshot:, candidate_id:, action:)
      update_candidate(snapshot, candidate_id) do |candidate|
        action = action.to_s
        raise ArgumentError, "Unknown #{label} overwrite action: #{action}" unless ACTIONS.include?(action)

        validate_action_for_candidate!(candidate, action)

        candidate['action'] = action
        candidate['merge'] = action == 'delete' ? default_merge?(candidate) : false
      end
    end

    # Compatibility wrapper for callers/specs still using the pre-v4 boolean API.
    def update_selection(snapshot:, candidate_id:, selected:)
      selected = ActiveModel::Type::Boolean.new.cast(selected)
      normalized = normalize(snapshot)
      candidate = Array(normalized['candidates']).find { |entry| entry['id'].to_i == candidate_id.to_i }
      action = selected ? legacy_selected_action(candidate) : 'keep'
      update_action(snapshot:, candidate_id:, action:)
    end

    def update_merge_selection(snapshot:, candidate_id:, merge:)
      update_candidate(snapshot, candidate_id) do |candidate|
        merge_flag = ActiveModel::Type::Boolean.new.cast(merge)
        if merge_flag && (candidate['action'] != 'delete' || candidate['target_state'] != 'target_bound')
          raise ArgumentError, "Cannot enable merge for candidate #{candidate_id}: no correct-program merge target"
        end

        candidate['merge'] = merge_flag
      end
    end

    # Applies one bulk deletion-selection operation. Returns [snapshot, changes],
    # where changes maps candidate ids to their resulting action/merge state.
    # The marking operations never touch a 'correct' row (only a per-row choice
    # turns a correction into a deletion) nor a conflicted target (fails closed).
    def apply_bulk_operation(snapshot:, operation:)
      snapshot = normalize(snapshot)
      candidates = Array(snapshot['candidates'])
      # (copies: the operations below mutate the candidate hashes in place)
      before = candidates.to_h { |candidate| [candidate['id'].to_i, candidate.slice('action', 'merge')] }

      case operation.to_s
      when 'select_all_deletions', 'select_all'
        candidates.each { |candidate| assign_action!(candidate, 'delete') if bulk_deletable?(candidate) }
      when 'clear_all_deletions', 'deselect_all'
        candidates.each { |candidate| reset_action!(candidate) if candidate['action'] == 'delete' }
      when 'clear_zero_timing_deletions', 'deselect_zero_timing'
        candidates.each { |candidate| reset_action!(candidate) if candidate['action'] == 'delete' && zero_timing?(candidate) }
      when 'clear_missing_or_flagged_deletions'
        candidates.each do |candidate|
          next unless candidate['action'] == 'delete' && missing_or_flagged?(candidate)

          reset_action!(candidate)
        end
      when 'toggle_flagged_deletions'
        toggle_flagged_deletions!(candidates)
      else
        raise ArgumentError, "Unknown overwrite selection operation: #{operation}"
      end

      changes = candidates.each_with_object({}) do |candidate, result|
        previous = before[candidate['id'].to_i]
        next if previous && previous['action'] == candidate['action'] && previous['merge'] == candidate['merge']

        result[candidate['id'].to_i] = { 'action' => candidate['action'], 'merge' => candidate['merge'] == true }
      end
      [snapshot.merge('version' => version, 'candidates' => candidates), changes]
    end

    # The ids of the stored candidates with an action, all checked against the current discovery.
    #
    # == Params:
    # - discover: callable returning the current candidates (run only when some stored row has an action)
    def validate_snapshot!(snapshot:, discover:)
      validated_active_candidates(snapshot:, discover:).map { |candidate, _current| candidate['id'].to_i }.uniq
    end

    # Builds the effective Phase 6 mutation plan. Correction and purge are
    # independent modes; rows whose mode is disabled are inert review state.
    # Targets come from the current discovery (checked equal to the stored ones).
    def commit_plan_for(snapshot:, discover:, correction_enabled: true, purge_enabled: false)
      plan = { 'delete_ids' => [], 'merge_targets' => {}, 'reassign_targets' => {} }
      validated_active_candidates(snapshot:, discover:).each do |candidate, current|
        add_to_commit_plan!(plan, candidate, current, correction_enabled:, purge_enabled:)
      end
      plan
    end

    def normalize(snapshot)
      validate_snapshot_shape!(snapshot)
      stored_version = (snapshot['version'].presence || 2).to_i
      candidates = Array(snapshot['candidates']).map do |source|
        candidate = stringify_keys(JSON.parse(JSON.generate(source)))
        infer_target_state!(candidate) if candidate['target_state'].blank?
        candidate['action'] = normalized_action(candidate, stored_version)
        candidate['merge'] = candidate['merge'] == true
        # (review fields only when stored: their presence tells a classified row from a pre-v4 one)
        candidate['review_reasons'] = Array(candidate['review_reasons']).map(&:to_s) if candidate.key?('review_reasons')
        candidate['review_required'] = candidate['review_required'] == true if candidate.key?('review_required')
        candidate
      end
      snapshot.merge('version' => version, 'candidates' => candidates)
    end

    def default_action_for(candidate)
      @default_action.call(candidate)
    end

    # The version +snapshot+ was written with (a snapshot without a version is a v2 one; nil for a non-Hash).
    def stored_version(snapshot)
      return nil unless snapshot.is_a?(Hash)

      (snapshot['version'].presence || 2).to_i
    end

    def default_merge?(candidate)
      candidate['action'] == 'delete' && candidate['target_state'] == 'target_bound' && candidate['merge_target_import_key'].present?
    end

    def validate_action_for_candidate!(candidate, action)
      if action == 'correct' && candidate['target_state'] != 'target_unbound'
        raise ArgumentError, "Cannot correct #{row_label} #{candidate['id']} in place: #{candidate['target_state']}"
      end
      # (an ambiguous or conflicted target fails closed: the row can only be kept)
      return unless action == 'delete' && candidate['target_state'] == 'target_conflict'

      raise ArgumentError, "Cannot delete #{row_label} #{candidate['id']}: #{candidate['target_state']}"
    end

    def legacy_selected_action(candidate)
      candidate.to_h['target_state'] == 'target_unbound' ? 'correct' : 'delete'
    end

    def zero_timing?(candidate)
      candidate['minutes'].to_i.zero? && candidate['seconds'].to_i.zero? && candidate['hundredths'].to_i.zero?
    end

    private

    def add_to_commit_plan!(plan, candidate, current, correction_enabled:, purge_enabled:)
      id = candidate['id'].to_i
      action = candidate['action']
      # (the current state: equal to the stored one, unless normalization guessed that for a v2 row)
      target_state = current['target_state']
      validate_action_for_candidate!(candidate.merge('target_state' => target_state), action)

      if action == 'correct' && correction_enabled
        plan['reassign_targets'][id] = @plan_target.call(current)
      elsif action == 'delete' && purge_enabled
        if target_state == 'target_bound' && candidate['merge'] == true
          plan['merge_targets'][id] = @plan_target.call(current)
        else
          plan['delete_ids'] << id
        end
      end
    end

    # Returns the [stored, current] pairs of the candidates with an action (correct
    # or delete), each one checked against the current discovery: a drifted active
    # row fails closed. A kept row does nothing at commit, so its drift never blocks.
    def validated_active_candidates(snapshot:, discover:)
      active = Array(normalize(snapshot)['candidates']).reject { |candidate| candidate['action'] == 'keep' }
      return [] if active.empty?

      expected = discover.call.index_by { |candidate| candidate['id'].to_i }
      validate_stored_candidates!(expected, active)
      active.map do |candidate|
        current = expected[candidate['id'].to_i]
        validate_target_snapshot!(candidate, current)
        validate_review_fingerprint!(candidate, current)
        [candidate, current]
      end
    end

    def validate_stored_candidates!(expected, stored)
      stored.each do |candidate|
        id = candidate['id'].to_i
        current = expected[id]
        next if current && same_scope?(current, candidate)

        raise ArgumentError, "Stale #{label} overwrite snapshot for #{row_label} #{id}"
      end
    end

    # (the target team key is compared only when the stored row carries it)
    def validate_target_snapshot!(stored, current)
      return if stored['merge_target_import_key'].blank?
      return if current['merge_target_import_key'] == stored['merge_target_import_key'] &&
                current['merge_target_program_key'] == stored['merge_target_program_key'] &&
                current['merge_target_timing'].to_s == stored['merge_target_timing'].to_s &&
                (!stored.key?('merge_target_team_key') || current['merge_target_team_key'].to_s == stored['merge_target_team_key'].to_s)

      raise ArgumentError, "Stale #{label} overwrite target for #{row_label} #{stored['id']}"
    end

    # Compares only the fields the stored row really carries: a pre-v4 row was never
    # classified (no review fields) and a v2 row's target state is a guess.
    def validate_review_fingerprint!(stored, current)
      keys = fingerprint_keys.select { |key| stored.key?(key) }
      keys -= ['target_state'] if stored['target_state_inferred'] == true
      stale = keys.any? { |key| stored[key].to_s != current[key].to_s }
      stale ||= stored.key?('review_reasons') &&
                Array(stored['review_reasons']).map(&:to_s).sort != Array(current['review_reasons']).map(&:to_s).sort
      return unless stale

      raise ArgumentError, "Stale #{label} overwrite review classification for #{row_label} #{stored['id']}"
    end

    # A v2 row has no target state: guess one for the review page and record that it
    # is a guess (the commit then plans with the current state, never compares the guess).
    def infer_target_state!(candidate)
      inferred_state = if candidate['merge_target_import_key'].present?
                         'target_bound'
                       elsif candidate['merge_ambiguous'] == true
                         'target_conflict'
                       else
                         'target_missing'
                       end
      candidate['target_state'] = inferred_state
      candidate['merge_target_state'] = inferred_state if candidate['merge_target_state'].blank?
      candidate['target_state_inferred'] = true
    end

    def normalized_action(candidate, stored_version)
      action = candidate['action'].to_s
      return action if ACTIONS.include?(action)

      if stored_version >= 4
        # (a pre-v4 'selected' flag without an action: an unselected candidate is kept, never marked for deletion)
        return candidate['selected'] == true ? legacy_selected_action(candidate) : 'keep' if candidate.key?('selected')

        return default_action_for(candidate)
      end
      return 'keep' unless candidate['selected'] == true
      return 'delete' if stored_version <= 2

      candidate['target_state'] == 'target_unbound' ? 'correct' : 'delete'
    end

    def assign_action!(candidate, action)
      validate_action_for_candidate!(candidate, action)
      candidate['action'] = action
      candidate['merge'] = action == 'delete' ? default_merge?(candidate) : false
    end

    # Back to the default action, but never to a deletion: the bulk operations resetting a row clear deletion marks
    # (a row whose default is a deletion, e.g. a provable duplicate, is kept instead).
    def reset_action!(candidate)
      action = default_action_for(candidate)
      candidate['action'] = action == 'delete' ? 'keep' : action
      candidate['merge'] = false
    end

    # Rows a bulk marking operation may turn into deletions.
    def bulk_deletable?(candidate)
      candidate['action'] != 'correct' && candidate['target_state'] != 'target_conflict'
    end

    # Marks the flagged rows for deletion when any markable one isn't yet, else
    # clears the flagged deletions (a stored conflicted deletion included).
    def toggle_flagged_deletions!(candidates)
      flagged = candidates.select { |candidate| flagged?(candidate) }
      markable = flagged.select { |candidate| bulk_deletable?(candidate) }
      if markable.any? { |candidate| candidate['action'] != 'delete' }
        markable.each { |candidate| assign_action!(candidate, 'delete') }
      else
        flagged.each { |candidate| reset_action!(candidate) if candidate['action'] == 'delete' }
      end
    end

    def flagged?(candidate)
      candidate['review_required'] == true || candidate['target_state'] == 'target_conflict'
    end

    def missing_or_flagged?(candidate)
      candidate['target_state'] == 'target_missing' || flagged?(candidate)
    end

    # (a snapshot without a version is a v2 one)
    def validate_snapshot_shape!(snapshot)
      return if snapshot.is_a?(Hash) && snapshot['candidates'].is_a?(Array) && snapshot['candidates'].all?(Hash) &&
                supported_versions.include?((snapshot['version'].presence || 2).to_i)

      raise ArgumentError, "Invalid #{label} overwrite snapshot"
    end

    def stringify_keys(hash)
      hash.each_with_object({}) { |(key, value), result| result[key.to_s] = value }
    end

    def same_scope?(left, right)
      scope_keys.all? do |key|
        left[key].to_i == right[key].to_i
      end
    end
  end
end

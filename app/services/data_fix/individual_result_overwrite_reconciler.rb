# frozen_string_literal: true

require 'set'

module DataFix
  # Finds individual results present in the DB for a represented swimmer but absent
  # from the imported meeting result set, then classifies how each row can be
  # reconciled. Snapshot v4 stores an explicit operator action for every row:
  # correct in place, keep, or delete (the latter active only in purge mode).
  #
  # Within one meeting a swimmer swims for one team and the import decides which: the
  # discovery, the target search and the correct-program results work per swimmer, whatever
  # the team of the existing result (a staged row on a new team, nil team id, is represented
  # too). A target on another team than the existing result is a 'team_change' (a nil target
  # team counts as one): the candidate carries it with the target team key
  # ('merge_target_team_key'), and the reassignment target of the commit plan carries
  # 'team_key', 'team_change' and 'from_team_id' (the team of the existing result).
  # Stored rows without these fields (v4 snapshots written before them) stay valid.
  class IndividualResultOverwriteReconciler
    SNAPSHOT_VERSION = 4
    SUPPORTED_SNAPSHOT_VERSIONS = [2, 3, 4].freeze
    ACTIONS = %w[correct keep delete].freeze
    EMPTY_SET = Set.new.freeze
    # (each one compared only when the stored row carries it)
    REVIEW_FINGERPRINT_KEYS = %w[
      merge_target_timing_exact target_state review_required category_step_delta timing_delta_hundredths team_change
    ].freeze

    attr_reader :meeting_id, :import_rows

    def initialize(meeting_id:, import_rows:)
      @meeting_id = meeting_id.to_i
      @import_rows = import_rows
    end

    def discover
      return [] unless meeting_id.positive?

      candidates = represented_swimmer_ids.each_with_object([]) do |swimmer_id, result|
        imported_program_ids = imported_program_ids_by_swimmer[swimmer_id] || EMPTY_SET
        (existing_results_by_swimmer[swimmer_id] || []).each do |mir|
          # (a result a staged row is bound to, or one of a program imported for the swimmer, is no candidate)
          next if bound_mir_ids.include?(mir.id.to_i) || imported_program_ids.include?(mir.meeting_program_id.to_i)

          result << candidate_attributes(mir)
        end
      end
      candidates.sort_by { |candidate| sort_key(candidate) }
    end

    def self.snapshot(candidates)
      {
        'version' => SNAPSHOT_VERSION,
        'candidates' => Array(candidates).map do |candidate|
          stringify_keys(candidate).tap do |entry|
            entry['action'] = default_action_for(entry) unless ACTIONS.include?(entry['action'].to_s)
            entry['merge'] = default_merge?(entry) unless entry.key?('merge')
            entry['review_reasons'] = Array(entry['review_reasons'])
          end
        end
      }
    end

    def self.update_action(snapshot:, candidate_id:, action:)
      snapshot = normalize_snapshot(snapshot)
      candidates = Array(snapshot['candidates'])
      candidate = candidates.find { |entry| entry['id'].to_i == candidate_id.to_i }
      raise ArgumentError, "Unknown individual-result overwrite candidate #{candidate_id}" unless candidate

      action = action.to_s
      raise ArgumentError, "Unknown individual-result overwrite action: #{action}" unless ACTIONS.include?(action)

      validate_action_for_candidate!(candidate, action)

      candidate['action'] = action
      candidate['merge'] = action == 'delete' ? default_merge?(candidate) : false
      snapshot.merge('version' => SNAPSHOT_VERSION, 'candidates' => candidates)
    end

    # Compatibility wrapper for callers/specs still using the pre-v4 boolean API.
    def self.update_selection(snapshot:, candidate_id:, selected:)
      selected = ActiveModel::Type::Boolean.new.cast(selected)
      normalized = normalize_snapshot(snapshot)
      candidate = Array(normalized['candidates']).find { |entry| entry['id'].to_i == candidate_id.to_i }
      action = selected ? legacy_selected_action(candidate) : 'keep'
      update_action(snapshot:, candidate_id:, action:)
    end

    def self.update_merge_selection(snapshot:, candidate_id:, merge:)
      snapshot = normalize_snapshot(snapshot)
      candidates = Array(snapshot['candidates'])
      candidate = candidates.find { |entry| entry['id'].to_i == candidate_id.to_i }
      raise ArgumentError, "Unknown individual-result overwrite candidate #{candidate_id}" unless candidate

      merge_flag = ActiveModel::Type::Boolean.new.cast(merge)
      if merge_flag && (candidate['action'] != 'delete' || candidate['target_state'] != 'target_bound')
        raise ArgumentError, "Cannot enable merge for candidate #{candidate_id}: no correct-program merge target"
      end

      candidate['merge'] = merge_flag
      snapshot.merge('version' => SNAPSHOT_VERSION, 'candidates' => candidates)
    end

    # Applies one bulk deletion-selection operation. Returns [snapshot, changes],
    # where changes maps candidate ids to their resulting action/merge state.
    # The marking operations never touch a 'correct' row (only a per-row choice
    # turns a correction into a deletion) nor a conflicted target (fails closed).
    def self.apply_bulk_operation(snapshot:, operation:)
      snapshot = normalize_snapshot(snapshot)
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
      [snapshot.merge('version' => SNAPSHOT_VERSION, 'candidates' => candidates), changes]
    end

    def self.validate_snapshot!(meeting_id:, import_rows:, snapshot:)
      validated_active_candidates(meeting_id:, import_rows:, snapshot:).map { |candidate, _current| candidate['id'].to_i }.uniq
    end

    # Builds the effective Phase 6 mutation plan. Correction and purge are
    # independent modes; rows whose mode is disabled are inert review state.
    # Targets come from the current discovery (checked equal to the stored ones).
    def self.commit_plan_for(meeting_id:, import_rows:, snapshot:, correction_enabled: true, purge_enabled: false)
      plan = { 'delete_ids' => [], 'merge_targets' => {}, 'reassign_targets' => {} }
      validated_active_candidates(meeting_id:, import_rows:, snapshot:).each do |candidate, current|
        add_to_commit_plan!(plan, candidate, current, correction_enabled:, purge_enabled:)
      end
      plan
    end

    def self.add_to_commit_plan!(plan, candidate, current, correction_enabled:, purge_enabled:)
      id = candidate['id'].to_i
      action = candidate['action']
      # (the current state: equal to the stored one, unless normalization guessed that for a v2 row)
      target_state = current['target_state']
      validate_action_for_candidate!(candidate.merge('target_state' => target_state), action)

      if action == 'correct' && correction_enabled
        plan['reassign_targets'][id] = merge_target_snapshot(current)
      elsif action == 'delete' && purge_enabled
        if target_state == 'target_bound' && candidate['merge'] == true
          plan['merge_targets'][id] = merge_target_snapshot(current)
        else
          plan['delete_ids'] << id
        end
      end
    end

    # Returns the [stored, current] pairs of the candidates with an action (correct
    # or delete), each one checked against the current discovery: a drifted active
    # row fails closed. A kept row does nothing at commit, so its drift never blocks.
    def self.validated_active_candidates(meeting_id:, import_rows:, snapshot:)
      active = Array(normalize_snapshot(snapshot)['candidates']).reject { |candidate| candidate['action'] == 'keep' }
      return [] if active.empty?

      expected = new(meeting_id:, import_rows:).discover.index_by { |candidate| candidate['id'].to_i }
      validate_stored_candidates!(expected, active)
      active.map do |candidate|
        current = expected[candidate['id'].to_i]
        validate_target_snapshot!(candidate, current)
        validate_review_fingerprint!(candidate, current)
        [candidate, current]
      end
    end

    def self.validate_stored_candidates!(expected, stored)
      stored.each do |candidate|
        id = candidate['id'].to_i
        current = expected[id]
        next if current && same_scope?(current, candidate)

        raise ArgumentError, "Stale individual-result overwrite snapshot for MIR #{id}"
      end
    end

    # (the target team key is compared only when the stored row carries it)
    def self.validate_target_snapshot!(stored, current)
      return if stored['merge_target_import_key'].blank?
      return if current['merge_target_import_key'] == stored['merge_target_import_key'] &&
                current['merge_target_program_key'] == stored['merge_target_program_key'] &&
                current['merge_target_timing'].to_s == stored['merge_target_timing'].to_s &&
                (!stored.key?('merge_target_team_key') || current['merge_target_team_key'].to_s == stored['merge_target_team_key'].to_s)

      raise ArgumentError, "Stale individual-result overwrite target for MIR #{stored['id']}"
    end

    # Compares only the fields the stored row really carries: a pre-v4 row was never
    # classified (no review fields) and a v2 row's target state is a guess.
    def self.validate_review_fingerprint!(stored, current)
      keys = REVIEW_FINGERPRINT_KEYS.select { |key| stored.key?(key) }
      keys -= ['target_state'] if stored['target_state_inferred'] == true
      stale = keys.any? { |key| stored[key].to_s != current[key].to_s }
      stale ||= stored.key?('review_reasons') &&
                Array(stored['review_reasons']).map(&:to_s).sort != Array(current['review_reasons']).map(&:to_s).sort
      return unless stale

      raise ArgumentError, "Stale individual-result overwrite review classification for MIR #{stored['id']}"
    end

    # The stored target of a planned correction or merge ('team_id' nil for a new team: 'team_key' names it;
    # 'from_team_id' is the team of the existing result, 'team_change' true when the two differ).
    def self.merge_target_snapshot(current)
      {
        'import_key' => current['merge_target_import_key'],
        'program_key' => current['merge_target_program_key'],
        'meeting_program_id' => current['merge_target_meeting_program_id'],
        'swimmer_id' => current['merge_target_swimmer_id'],
        'team_id' => current['merge_target_team_id'],
        'team_key' => current['merge_target_team_key'],
        'team_change' => current['team_change'] == true,
        'from_team_id' => current['team_id'],
        'timing' => current['merge_target_timing'],
        'timing_exact' => current['merge_target_timing_exact'] == true,
        'reconciliation_kind' => current['reconciliation_kind'],
        'target_state' => current['target_state'],
        'lap_count' => current['merge_target_lap_count']
      }
    end

    def self.normalize_snapshot(snapshot)
      validate_snapshot_shape!(snapshot)
      version = (snapshot['version'].presence || 2).to_i
      candidates = Array(snapshot['candidates']).map do |source|
        candidate = stringify_keys(JSON.parse(JSON.generate(source)))
        infer_target_state!(candidate) if candidate['target_state'].blank?
        candidate['action'] = normalized_action(candidate, version)
        candidate['merge'] = candidate['merge'] == true
        # (review fields only when stored: their presence tells a classified row from a pre-v4 one)
        candidate['review_reasons'] = Array(candidate['review_reasons']).map(&:to_s) if candidate.key?('review_reasons')
        candidate['review_required'] = candidate['review_required'] == true if candidate.key?('review_required')
        candidate
      end
      snapshot.merge('version' => SNAPSHOT_VERSION, 'candidates' => candidates)
    end

    # A v2 row has no target state: guess one for the review page and record that it
    # is a guess (the commit then plans with the current state, never compares the guess).
    def self.infer_target_state!(candidate)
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

    def self.normalized_action(candidate, version)
      action = candidate['action'].to_s
      return action if ACTIONS.include?(action)

      if version >= 4
        # (a pre-v4 'selected' flag without an action: an unselected candidate is kept, never marked for deletion)
        return candidate['selected'] == true ? legacy_selected_action(candidate) : 'keep' if candidate.key?('selected')

        return default_action_for(candidate)
      end
      return 'keep' unless candidate['selected'] == true
      return 'delete' if version <= 2

      candidate['target_state'] == 'target_unbound' ? 'correct' : 'delete'
    end

    def self.legacy_selected_action(candidate)
      candidate.to_h['target_state'] == 'target_unbound' ? 'correct' : 'delete'
    end

    def self.default_action_for(candidate)
      return 'keep' unless candidate['target_state'] == 'target_unbound'
      return 'keep' if disqualified?(candidate) || candidate['disqualification_notes'].to_s.strip.present?
      return 'keep' if zero_timing?(candidate)

      'correct'
    end

    def self.default_merge?(candidate)
      candidate['action'] == 'delete' && candidate['target_state'] == 'target_bound' && candidate['merge_target_import_key'].present?
    end

    def self.default_selected?(candidate)
      default_action_for(candidate) != 'keep'
    end

    def self.zero_timing?(candidate)
      candidate['minutes'].to_i.zero? && candidate['seconds'].to_i.zero? && candidate['hundredths'].to_i.zero?
    end

    def self.disqualified?(candidate)
      !!ActiveModel::Type::Boolean.new.cast(candidate['disqualified'])
    end

    def self.assign_action!(candidate, action)
      validate_action_for_candidate!(candidate, action)
      candidate['action'] = action
      candidate['merge'] = action == 'delete' ? default_merge?(candidate) : false
    end

    def self.reset_action!(candidate)
      candidate['action'] = default_action_for(candidate)
      candidate['merge'] = candidate['action'] == 'delete' ? default_merge?(candidate) : false
    end

    def self.validate_action_for_candidate!(candidate, action)
      if action == 'correct' && candidate['target_state'] != 'target_unbound'
        raise ArgumentError, "Cannot correct MIR #{candidate['id']} in place: #{candidate['target_state']}"
      end
      # (an ambiguous or conflicted target fails closed: the row can only be kept)
      return unless action == 'delete' && candidate['target_state'] == 'target_conflict'

      raise ArgumentError, "Cannot delete MIR #{candidate['id']}: #{candidate['target_state']}"
    end

    # Rows a bulk marking operation may turn into deletions.
    def self.bulk_deletable?(candidate)
      candidate['action'] != 'correct' && candidate['target_state'] != 'target_conflict'
    end

    # Marks the flagged rows for deletion when any markable one isn't yet, else
    # clears the flagged deletions (a stored conflicted deletion included).
    def self.toggle_flagged_deletions!(candidates)
      flagged = candidates.select { |candidate| flagged?(candidate) }
      markable = flagged.select { |candidate| bulk_deletable?(candidate) }
      if markable.any? { |candidate| candidate['action'] != 'delete' }
        markable.each { |candidate| assign_action!(candidate, 'delete') }
      else
        flagged.each { |candidate| reset_action!(candidate) if candidate['action'] == 'delete' }
      end
    end

    def self.flagged?(candidate)
      candidate['review_required'] == true || candidate['target_state'] == 'target_conflict'
    end

    def self.missing_or_flagged?(candidate)
      candidate['target_state'] == 'target_missing' || flagged?(candidate)
    end

    # (a snapshot without a version is a v2 one)
    def self.validate_snapshot_shape!(snapshot)
      return if snapshot.is_a?(Hash) && snapshot['candidates'].is_a?(Array) && snapshot['candidates'].all?(Hash) &&
                SUPPORTED_SNAPSHOT_VERSIONS.include?((snapshot['version'].presence || 2).to_i)

      raise ArgumentError, 'Invalid individual-result overwrite snapshot'
    end

    def self.stringify_keys(hash)
      hash.each_with_object({}) { |(key, value), result| result[key.to_s] = value }
    end

    def self.same_scope?(left, right)
      %w[id meeting_program_id swimmer_id team_id minutes seconds hundredths].all? do |key|
        left[key].to_i == right[key].to_i
      end
    end

    private

    # Swimmers of the staged rows (any team, a new one included).
    def represented_swimmer_ids
      @represented_swimmer_ids ||= import_rows.map { |row| row.swimmer_id.to_i }.select(&:positive?).uniq
    end

    def imported_program_ids_by_swimmer
      @imported_program_ids_by_swimmer ||= import_rows.each_with_object({}) do |row, index|
        next unless row.meeting_program_id.to_i.positive?

        (index[row.swimmer_id.to_i] ||= Set.new) << row.meeting_program_id.to_i
      end
    end

    # Existing results the staged rows are bound to (Phase 5, both binding passes; the auto-verify).
    def bound_mir_ids
      @bound_mir_ids ||= import_rows.map { |row| row.meeting_individual_result_id.to_i }.select(&:positive?).to_set
    end

    # Existing results of the meeting of the represented swimmers, whatever their team, by swimmer.
    def existing_results_by_swimmer
      @existing_results_by_swimmer ||=
        if represented_swimmer_ids.empty?
          {}
        else
          GogglesDb::MeetingIndividualResult
            .joins(meeting_program: { meeting_event: :meeting_session })
            .where(meeting_sessions: { meeting_id: meeting_id }, swimmer_id: represented_swimmer_ids)
            .includes(:swimmer, :team, :laps, meeting_program: [:category_type, :gender_type, { meeting_event: %i[event_type meeting_session] }])
            .group_by { |mir| mir.swimmer_id.to_i }
        end
    end

    def import_rows_by_identity
      @import_rows_by_identity ||= import_rows.group_by { |row| identity_key_for(row) }
    end

    # Swimmer, session order, event code and gender (the category and the team may differ).
    def identity_key_for(row)
      identity_for(row.swimmer_id, row.meeting_program_key)
    end

    def identity_for(swimmer_id, meeting_program_key)
      parts = program_key_parts(meeting_program_key)
      [swimmer_id.to_i, parts[0].to_i, parts[1].to_s, parts[3].to_s]
    end

    def program_key_parts(key)
      key.to_s.split('-', 4)
    end

    def phase_file_path
      @phase_file_path ||= import_rows.filter_map { |row| row.respond_to?(:phase_file_path) ? row.phase_file_path : nil }.first
    end

    def lap_count_for(import_key)
      (@lap_count_by_import_key ||= {})[import_key] ||=
        GogglesDb::DataImportLap.where(parent_import_key: import_key, phase_file_path: phase_file_path).count
    end

    def candidate_attributes(mir)
      candidate = mir_attributes(mir).merge(program_attributes(mir))
      targets = find_reconciliation_targets(candidate)

      if targets.size == 1
        candidate.merge!(merge_target_fields(targets.first, candidate))
      else
        candidate.merge!(no_merge_target_fields(targets.size > 1))
      end

      candidate.merge!(review_classifier.call(candidate))
      candidate['action'] = self.class.default_action_for(candidate)
      candidate['merge'] = false
      candidate
    end

    def merge_target_fields(target, candidate)
      correct_results = correct_results_for(target, candidate)
      target_state = target_state_for(target, correct_results)
      target_hundredths = target.to_timing.to_hundredths
      candidate_hundredths = candidate_timing(candidate)
      timing_exact = target_hundredths == candidate_hundredths

      {
        'merge_available' => true,
        'merge_ambiguous' => false,
        'merge_target_import_key' => target.import_key,
        'merge_target_program_key' => target.meeting_program_key,
        'merge_target_meeting_program_id' => target.meeting_program_id,
        'merge_target_swimmer_id' => target.swimmer_id,
        'merge_target_team_id' => target.team_id,
        'merge_target_team_key' => target.team_key,
        'team_change' => target.team_id.to_i != candidate['team_id'].to_i,
        'merge_target_timing' => target.to_timing.to_s,
        'merge_target_timing_exact' => timing_exact,
        'merge_target_lap_count' => lap_count_for(target.import_key),
        'merge_target_state' => target_state,
        'target_state' => target_state,
        'target_mir_id' => correct_results.first&.id,
        'correct_result_count' => correct_results.size,
        'target_prebound' => bound_elsewhere?(target, correct_results),
        'timing_delta_hundredths' => (target_hundredths - candidate_hundredths).abs,
        'reconciliation_kind' => timing_exact ? 'category_correction_exact' : 'category_correction_timing_change'
      }
    end

    def no_merge_target_fields(ambiguous)
      {
        'merge_available' => false,
        'merge_ambiguous' => ambiguous,
        'merge_target_import_key' => nil,
        'merge_target_program_key' => nil,
        'merge_target_meeting_program_id' => nil,
        'merge_target_swimmer_id' => nil,
        'merge_target_team_id' => nil,
        'merge_target_team_key' => nil,
        'team_change' => false,
        'merge_target_timing' => nil,
        'merge_target_timing_exact' => false,
        'merge_target_lap_count' => 0,
        'merge_target_state' => ambiguous ? 'target_conflict' : 'target_missing',
        'target_state' => ambiguous ? 'target_conflict' : 'target_missing',
        'target_mir_id' => nil,
        'correct_result_count' => 0,
        'target_prebound' => false,
        'timing_delta_hundredths' => 0,
        'reconciliation_kind' => ambiguous ? 'ambiguous' : 'absent'
      }
    end

    # Phase 5 binds a target row to the existing MIR of its program (Phase5Populator#find_existing_mir),
    # which is what makes the target bound: only a binding to any other MIR is inconsistent.
    def bound_elsewhere?(target, correct_results)
      bound_id = target.meeting_individual_result_id.to_i
      bound_id.positive? && correct_results.none? { |mir| mir.id.to_i == bound_id }
    end

    def target_state_for(target, correct_results)
      return 'target_conflict' if correct_results.size > 1
      return 'target_bound' if correct_results.size == 1

      target.meeting_individual_result_id.to_i.positive? ? 'target_conflict' : 'target_unbound'
    end

    # The swimmer's existing results in the program of the target, whatever their team.
    def correct_results_for(target, candidate)
      (existing_results_by_swimmer[candidate['swimmer_id'].to_i] || []).select do |mir|
        mir.id.to_i != candidate['id'].to_i && program_key_for_mir(mir) == target.meeting_program_key.to_s
      end
    end

    def mir_attributes(mir)
      {
        'id' => mir.id,
        'meeting_program_id' => mir.meeting_program_id,
        'swimmer_id' => mir.swimmer_id,
        'team_id' => mir.team_id,
        'rank' => mir.rank,
        'minutes' => mir.minutes,
        'seconds' => mir.seconds,
        'hundredths' => mir.hundredths,
        'disqualified' => mir.disqualified,
        'disqualification_notes' => mir.disqualification_notes,
        'timing' => mir.to_timing.to_s,
        'lap_count' => mir.laps.size,
        'swimmer_name' => mir.swimmer&.complete_name,
        'swimmer_year_of_birth' => mir.swimmer&.year_of_birth,
        'team_name' => mir.team&.editable_name || mir.team&.name,
        'reason' => 'Not present in imported source'
      }
    end

    def program_attributes(mir)
      program = mir.meeting_program
      event = program.meeting_event
      session_order = event.meeting_session&.session_order
      event_code = event.event_type&.code
      category_code = program.category_type&.code
      gender_code = program.gender_type&.code

      {
        'session_order' => session_order,
        'event_code' => event_code,
        'category_code' => category_code,
        'gender_code' => gender_code,
        'meeting_program_key' => [session_order, event_code, category_code, gender_code].compact.join('-'),
        'meeting_program_id' => mir.meeting_program_id
      }
    end

    def program_key_for_mir(mir)
      program = mir.meeting_program
      event = program.meeting_event
      [event.meeting_session&.session_order, event.event_type&.code, program.category_type&.code, program.gender_type&.code].compact.join('-')
    end

    # Staged rows of the same swimmer, session, event and gender in another program (any team).
    def find_reconciliation_targets(candidate)
      identity = identity_for(candidate['swimmer_id'], candidate['meeting_program_key'])
      matches = (import_rows_by_identity[identity] || []).select do |row|
        row.meeting_program_key.to_s != candidate['meeting_program_key'].to_s &&
          row.meeting_individual_result_id.to_i != candidate['id'].to_i
      end
      matches.sort_by { |row| row.import_key.to_s }
    end

    def candidate_timing(candidate)
      Timing.new(
        minutes: candidate['minutes'].to_i,
        seconds: candidate['seconds'].to_i,
        hundredths: candidate['hundredths'].to_i
      ).to_hundredths
    end

    def review_classifier
      @review_classifier ||= DataFix::OverwriteReviewClassifier.new(season_id: meeting&.season_id)
    end

    def meeting
      return @meeting if defined?(@meeting)

      @meeting = GogglesDb::Meeting.find_by(id: meeting_id)
    end

    def sort_key(candidate)
      [candidate['session_order'].to_i, candidate['event_code'].to_s, candidate['category_code'].to_s,
       candidate['gender_code'].to_s, candidate['rank'].to_i, candidate['id'].to_i]
    end
  end
end

# frozen_string_literal: true

require 'set'

module DataFix
  # Finds individual results present in the DB for a represented swimmer but absent
  # from the imported meeting result set, then classifies how each row can be
  # reconciled. The snapshot stores an explicit operator action for every row:
  # correct in place, keep, or delete (the latter active only in purge mode).
  #
  # == Identity (0.10.121)
  # An existing result and a staged row are the same participation when they share the swimmer and the event code,
  # plus the session order when the event is held in two or more sessions (in the DB meeting or in the source: every
  # Data-Fix event is a final, so the session is the only thing telling a heat from a final). The category, the gender
  # and the team are never part of it: a result filed under the wrong category or gender is moved to the program of
  # the staged row (the swimmer's own gender is not touched). A pair across genders or sessions is listed for review
  # ('gender_change', 'session_change', DataFix::OverwriteReviewClassifier).
  #
  # == Default actions (snapshot v5)
  # - target_unbound (the staged row is bound to nothing): 'correct', disqualified and no-time rows included (when the
  #   source carries the row, keeping it would create a second one); 'outcome_change' asks for a look when only one
  #   side is disqualified or without a time;
  # - target_bound, provable duplicate (the staged row is bound to the swimmer's single result of its program and has
  #   the candidate's exact time): 'delete' with merge, inert unless purge mode is on and the commit acknowledged;
  # - anything else (target_missing: rows the source does not carry; target_bound otherwise; target_conflict): 'keep'.
  # A stored snapshot older than v5 is rebuilt (DataFix::OverwriteMetadata), never committed as is.
  #
  # Within one meeting a swimmer swims for one team and the import decides which: the
  # discovery, the target search and the correct-program results work per swimmer, whatever
  # the team of the existing result (a staged row on a new team, nil team id, is represented
  # too). A target on another team than the existing result is a 'team_change' (a nil target
  # team counts as one): the candidate carries it with the target team key
  # ('merge_target_team_key'), and the reassignment target of the commit plan carries
  # 'team_key', 'team_change' and 'from_team_id' (the team of the existing result).
  # Stored rows without these fields (v4 snapshots written before them) stay valid.
  #
  # The reconciler keeps the discovery, the identity of a row, the target search, the target state and the default
  # action; the snapshot / action / validation / commit-plan layer is a DataFix::OverwriteSnapshot configured by
  # .overwrite_snapshot (its class methods below forward to it).
  class IndividualResultOverwriteReconciler
    SNAPSHOT_VERSION = 5
    SUPPORTED_SNAPSHOT_VERSIONS = [2, 3, 4, 5].freeze
    ACTIONS = DataFix::OverwriteSnapshot::ACTIONS
    EMPTY_SET = Set.new.freeze
    # (each one compared only when the stored row carries it)
    REVIEW_FINGERPRINT_KEYS = %w[
      merge_target_timing_exact target_state review_required category_step_delta timing_delta_hundredths team_change
      provable_duplicate
    ].freeze
    # The keys a stored candidate must share with the current one, else the snapshot is stale.
    SCOPE_KEYS = %w[id meeting_program_id swimmer_id team_id minutes seconds hundredths].freeze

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

    # The snapshot / action / validation layer of this reconciler (DataFix::OverwriteSnapshot, stateless).
    def self.overwrite_snapshot
      @overwrite_snapshot ||= DataFix::OverwriteSnapshot.new(
        metadata_key: DataFix::OverwriteMetadata::META_KEY, version: SNAPSHOT_VERSION, supported_versions: SUPPORTED_SNAPSHOT_VERSIONS,
        label: 'individual-result', row_label: 'MIR', scope_keys: SCOPE_KEYS, fingerprint_keys: REVIEW_FINGERPRINT_KEYS,
        default_action: ->(candidate) { default_action_for(candidate) },
        plan_target: ->(current) { merge_target_snapshot(current) }
      )
    end

    # -- Snapshot layer (see DataFix::OverwriteSnapshot) ----------------------
    def self.snapshot(candidates) = overwrite_snapshot.snapshot(candidates)
    def self.update_action(...) = overwrite_snapshot.update_action(...)
    # Compatibility wrapper for callers/specs still using the pre-v4 boolean API.
    def self.update_selection(...) = overwrite_snapshot.update_selection(...)
    def self.update_merge_selection(...) = overwrite_snapshot.update_merge_selection(...)
    # Applies one bulk deletion-selection operation: [snapshot, changes] (see DataFix::OverwriteSnapshot#apply_bulk_operation).
    def self.apply_bulk_operation(...) = overwrite_snapshot.apply_bulk_operation(...)
    def self.normalize_snapshot(snapshot) = overwrite_snapshot.normalize(snapshot)
    def self.default_merge?(candidate) = overwrite_snapshot.default_merge?(candidate)
    def self.validate_action_for_candidate!(candidate, action) = overwrite_snapshot.validate_action_for_candidate!(candidate, action)
    def self.legacy_selected_action(candidate) = overwrite_snapshot.legacy_selected_action(candidate)
    def self.zero_timing?(candidate) = overwrite_snapshot.zero_timing?(candidate)

    def self.validate_snapshot!(meeting_id:, import_rows:, snapshot:)
      overwrite_snapshot.validate_snapshot!(snapshot:, discover: -> { new(meeting_id:, import_rows:).discover })
    end

    # Builds the effective Phase 6 mutation plan. Correction and purge are
    # independent modes; rows whose mode is disabled are inert review state.
    # Targets come from the current discovery (checked equal to the stored ones).
    def self.commit_plan_for(meeting_id:, import_rows:, snapshot:, correction_enabled: true, purge_enabled: false)
      overwrite_snapshot.commit_plan_for(snapshot:, discover: -> { new(meeting_id:, import_rows:).discover }, correction_enabled:, purge_enabled:)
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

    # The default action of a candidate (snapshot v5, see the class comment).
    def self.default_action_for(candidate)
      case candidate['target_state']
      when 'target_unbound' then 'correct'
      when 'target_bound' then candidate['provable_duplicate'] == true ? 'delete' : 'keep'
      else 'keep'
      end
    end

    # The default action a snapshot older than v5 gave the candidate: a disqualified, annotated or zero-time row was
    # kept even with an unbound target, every bound target was kept. Used to tell a stored operator choice from a
    # stored default when such a snapshot is rebuilt (DataFix::OverwriteMetadata.carry_choice).
    def self.legacy_default_action_for(candidate)
      return 'keep' unless candidate['target_state'] == 'target_unbound'
      return 'keep' if disqualified?(candidate) || candidate['disqualification_notes'].to_s.strip.present?
      return 'keep' if zero_timing?(candidate)

      'correct'
    end

    # The default action of a candidate stored in a snapshot of +version+.
    def self.default_action_for_version(candidate, version)
      version.to_i >= SNAPSHOT_VERSION ? default_action_for(candidate) : legacy_default_action_for(candidate)
    end

    def self.default_selected?(candidate)
      default_action_for(candidate) != 'keep'
    end

    def self.disqualified?(candidate)
      !!ActiveModel::Type::Boolean.new.cast(candidate['disqualified'])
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

    def identity_key_for(row)
      identity_for(row.swimmer_id, row.meeting_program_key)
    end

    # Swimmer and event code, plus the session order when the event repeats (the category, the gender and the team
    # may differ: see the class comment).
    def identity_for(swimmer_id, meeting_program_key)
      session_order, event_code = program_key_parts(meeting_program_key)
      identity = [swimmer_id.to_i, event_code.to_s]
      event_repeats?(event_code.to_s) ? identity << session_order.to_i : identity
    end

    def program_key_parts(key)
      key.to_s.split('-', 4)
    end

    # True when +event_code+ is held in two or more sessions of the meeting, in the DB or in the source.
    def event_repeats?(event_code)
      db_sessions_by_event_code[event_code].to_a.size > 1 || staged_sessions_by_event_code[event_code].to_a.size > 1
    end

    # { event code => Set of session orders } of the meeting events in the DB.
    def db_sessions_by_event_code
      @db_sessions_by_event_code ||= index_sessions(
        GogglesDb::MeetingEvent.joins(:meeting_session, :event_type).where(meeting_sessions: { meeting_id: })
                               .distinct.pluck('event_types.code', 'meeting_sessions.session_order')
      )
    end

    # { event code => Set of session orders } of the staged program keys.
    def staged_sessions_by_event_code
      @staged_sessions_by_event_code ||= index_sessions(import_rows.map { |row| program_key_parts(row.meeting_program_key).first(2).reverse })
    end

    # { event code => Set of session orders } of the [event code, session order] pairs.
    def index_sessions(pairs)
      pairs.each_with_object({}) do |(event_code, session_order), index|
        (index[event_code.to_s] ||= Set.new) << session_order.to_i
      end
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
      # (true only for a default deletion: a provable duplicate merges its laps into the bound result)
      candidate['merge'] = self.class.default_merge?(candidate)
      candidate
    end

    def merge_target_fields(target, candidate)
      correct_results = correct_results_for(target, candidate)
      target_state = target_state_for(target, correct_results)
      target_hundredths = target.to_timing.to_hundredths
      candidate_hundredths = candidate_timing(candidate)
      timing_exact = target_hundredths == candidate_hundredths

      fields = {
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
      fields.merge(target_result_fields(target, target_hundredths),
                   'provable_duplicate' => provable_duplicate?(target, correct_results, timing_exact))
    end

    # The outcome of the staged target row (DataFix::OverwriteReviewClassifier: 'outcome_change').
    def target_result_fields(target, target_hundredths)
      { 'merge_target_disqualified' => target.disqualified == true, 'merge_target_timeless' => target_hundredths.zero? }
    end

    # A provable duplicate: the staged row is bound to the swimmer's single result of its program, and the candidate
    # has the same swimmer, event (the identity) and exact time.
    def provable_duplicate?(target, correct_results, timing_exact)
      timing_exact && correct_results.size == 1 && target.meeting_individual_result_id.to_i == correct_results.first.id.to_i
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
        'provable_duplicate' => false,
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

    # Staged rows of the same identity in another program (any team, category or gender).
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

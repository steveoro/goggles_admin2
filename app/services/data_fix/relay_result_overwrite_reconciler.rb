# frozen_string_literal: true

require 'set'

module DataFix
  # = RelayResultOverwriteReconciler
  #
  # The relay twin of DataFix::IndividualResultOverwriteReconciler (re-import corrections, plan phase C3): finds the
  # stored relays of the meeting that a re-import would leave in the wrong program (category or gender) of their event
  # and pairs each one with the staged relay it is, so that the commit moves it to the program of the staged relay
  # instead of creating a second relay beside it (the first FICR imports filed every relay of an event under one
  # program).
  #
  # == Discovery (#discover)
  # Works on what Phase 5 left (Import::Phase5Steps::RelayBinder binds a staged relay only to a stored relay of the same
  # program and team): per meeting event of the staged relays, the staged relays without a binding against the stored
  # relays of every program of the event that no staged relay binds, paired per team (Pairing: exact time, tie in
  # order, swimmer set, unique leftover; never across events or sessions, never two teams, never by a zero time).
  # Read from the staging rows and the DB every time (the commit plan runs it again), never from the build's binder.
  #
  # == Candidates and default actions (snapshot format v5 of DataFix::OverwriteSnapshot)
  # One candidate per stored relay looked at, with the vocabulary of the individual reconciler:
  # - 'target_unbound' (paired with a staged relay without binding): 'correct'. The commit moves the stored relay to
  #   the program of the staged relay (created first when new) and updates it in place from the staged row; its relay
  #   swimmers (matched by relay order) and relay laps follow it by id. A move from an age band to the season's
  #   undivided category ('category_widening', e.g. 100-119 -> 000-999) is corrected too, for every kind of source,
  #   and listed for review: a staged relay is undivided only when its source prints it so (Import::RelayCategory),
  #   and keeping the stored row would create the staged relay beside it (measured on the 6x50 relays of meeting
  #   20154: stored under a band their six members' ages do not fit);
  # - 'target_bound' (a staged relay of its team already bound or paired has its exact time): 'delete' with merge when
  #   it is a provable duplicate (no swimmers, or the swimmer set of that staged relay), inert unless purge mode is on
  #   and the commit acknowledged; 'keep' otherwise (listed for review);
  # - 'target_conflict' (staged relays of its team left unpaired: undecided): 'keep', listed for review; it can only be
  #   kept (DataFix::OverwriteSnapshot refuses a correction or a deletion of a conflicted row);
  # - 'target_missing' (no staged relay of its team left for it): 'keep'.
  # Review reasons ('review_reasons'): 'multiple_imported_targets' / 'multiple_stored_relays' (a conflict),
  # 'gender_change', 'outcome_change' (exactly one side disqualified or without a time), 'timing_delta' (more than
  # two seconds apart), 'swimmers_differ' (the stored relay has swimmers and they are not the staged ones) and
  # 'category_widening' (see above). A move between bands is not a reason: the FICR imports put every relay of an event
  # under one band, so every correction jumps.
  #
  # The snapshot / action / validation / commit-plan layer is a DataFix::OverwriteSnapshot (.overwrite_snapshot),
  # stored under '_meta.relay_result_overwrite' of the Phase 5 file (DataFix::OverwriteMetadata::RELAY_META_KEY) with
  # its own correction and purge switches.
  class RelayResultOverwriteReconciler
    # (starts at the format version of the shared snapshot layer: its normalization reads the version that way)
    SNAPSHOT_VERSION = 5
    SUPPORTED_SNAPSHOT_VERSIONS = [5].freeze
    ACTIONS = DataFix::OverwriteSnapshot::ACTIONS
    # (each one compared only when the stored row carries it)
    REVIEW_FINGERPRINT_KEYS = %w[merge_target_timing_exact target_state review_required timing_delta_hundredths provable_duplicate pairing_step].freeze
    # The keys a stored candidate must share with the current one, else the snapshot is stale.
    SCOPE_KEYS = %w[id meeting_program_id team_id minutes seconds hundredths].freeze
    TIMING_REVIEW_THRESHOLD_HUNDREDTHS = DataFix::OverwriteReviewClassifier::TIMING_REVIEW_THRESHOLD_HUNDREDTHS
    Entry = Import::Phase5Steps::RelayBinder::Entry

    attr_reader :meeting_id, :import_rows

    # == Params
    # - meeting_id: the meeting of the re-import (Phase 1)
    # - import_rows: the staged relays of the source (GogglesDb::DataImportMeetingRelayResult)
    # - entries: the staged relays as RelayBinder::Entry rows instead (a read-only simulation; +import_rows+ ignored)
    # - db_relays: the reader of the stored relays (RelayBinder::DbRelays)
    def initialize(meeting_id:, import_rows:, entries: nil, db_relays: nil)
      @meeting_id = meeting_id.to_i
      @import_rows = Array(import_rows)
      @given_entries = entries
      @db_relays = db_relays || Import::Phase5Steps::RelayBinder::DbRelays.new
    end

    def discover
      return [] unless meeting_id.positive?

      outcomes = event_ids.flat_map { |event_id| pairing_for(event_id).outcomes }
      return [] if outcomes.empty?

      mrrs = stored_relays(outcomes.map { |outcome| outcome.row.id })
      outcomes.filter_map { |outcome| candidate_for(outcome, mrrs[outcome.row.id]) if mrrs[outcome.row.id] }
              .sort_by { |candidate| sort_key(candidate) }
    end

    # The staged relays as RelayBinder::Entry rows (source order), each with its meeting event.
    def entries
      @entries ||= @given_entries || build_entries
    end

    # The snapshot / action / validation layer of this reconciler (DataFix::OverwriteSnapshot, stateless).
    def self.overwrite_snapshot
      @overwrite_snapshot ||= DataFix::OverwriteSnapshot.new(
        metadata_key: DataFix::OverwriteMetadata::RELAY_META_KEY, version: SNAPSHOT_VERSION, supported_versions: SUPPORTED_SNAPSHOT_VERSIONS,
        label: 'relay-result', row_label: 'MRR', scope_keys: SCOPE_KEYS, fingerprint_keys: REVIEW_FINGERPRINT_KEYS,
        default_action: ->(candidate) { default_action_for(candidate) },
        plan_target: ->(current) { merge_target_snapshot(current) }
      )
    end

    # -- Snapshot layer (see DataFix::OverwriteSnapshot) ----------------------
    def self.snapshot(candidates) = overwrite_snapshot.snapshot(candidates)
    def self.update_action(...) = overwrite_snapshot.update_action(...)
    def self.update_merge_selection(...) = overwrite_snapshot.update_merge_selection(...)
    def self.apply_bulk_operation(...) = overwrite_snapshot.apply_bulk_operation(...)
    def self.normalize_snapshot(snapshot) = overwrite_snapshot.normalize(snapshot)
    def self.default_merge?(candidate) = overwrite_snapshot.default_merge?(candidate)
    def self.validate_action_for_candidate!(candidate, action) = overwrite_snapshot.validate_action_for_candidate!(candidate, action)

    def self.validate_snapshot!(meeting_id:, import_rows:, snapshot:)
      overwrite_snapshot.validate_snapshot!(snapshot:, discover: -> { new(meeting_id:, import_rows:).discover })
    end

    # Builds the effective Phase 6 mutation plan ({ 'delete_ids', 'merge_targets', 'reassign_targets' }). Correction
    # and purge are independent modes; rows whose mode is off are inert review state. Targets come from the current
    # discovery (checked equal to the stored ones: a drifted active row fails closed).
    def self.commit_plan_for(meeting_id:, import_rows:, snapshot:, correction_enabled: true, purge_enabled: false)
      overwrite_snapshot.commit_plan_for(snapshot:, discover: -> { new(meeting_id:, import_rows:).discover }, correction_enabled:, purge_enabled:)
    end

    # The staged relays of a source, in source order (the rows the discovery works on).
    def self.staged_rows(source_path)
      GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: source_path).order(:id).to_a
    end

    # The stored target of a planned correction or merge: the staged relay ('import_key', 'program_key', its program
    # id, nil when new), the stored relay it duplicates ('target_mrr_id', merges only) and the program the stored relay
    # leaves ('from_program_id'). A relay never changes team ('team_change' false).
    def self.merge_target_snapshot(current)
      {
        'import_key' => current['merge_target_import_key'],
        'program_key' => current['merge_target_program_key'],
        'meeting_program_id' => current['merge_target_meeting_program_id'],
        'team_id' => current['merge_target_team_id'],
        'team_key' => current['merge_target_team_key'],
        'team_change' => false,
        'from_team_id' => current['team_id'],
        'from_program_id' => current['meeting_program_id'],
        'timing' => current['merge_target_timing'],
        'timing_exact' => current['merge_target_timing_exact'] == true,
        'reconciliation_kind' => current['reconciliation_kind'],
        'target_state' => current['target_state'],
        'target_mrr_id' => current['target_mrr_id']
      }
    end

    # The default action of a candidate (see the class comment).
    def self.default_action_for(candidate)
      case candidate['target_state']
      when 'target_unbound' then 'correct'
      when 'target_bound' then candidate['provable_duplicate'] == true ? 'delete' : 'keep'
      else 'keep'
      end
    end

    # (one snapshot version so far: DataFix::OverwriteMetadata.carry_choice asks the default of a stored version)
    def self.default_action_for_version(candidate, _version) = default_action_for(candidate)

    # [session order, event code, category code, gender code] of a program key (a relay category may hold a dash:
    # "1-S4X50SL-120-159-X").
    def self.program_key_parts(key)
      parts = key.to_s.split('-')
      return [nil, nil, nil, nil] if parts.size < 4

      [parts.first.to_i, parts[1].to_s, parts[2..-2].join('-'), parts.last.to_s]
    end

    private

    def build_entries
      swimmers = staged_swimmer_ids
      import_rows.sort_by { |row| row.id.to_i }.map do |row|
        Entry.new(key: row.import_key, program_key: row.meeting_program_key, meeting_event_id: event_id_for(row),
                  meeting_program_id: row.meeting_program_id, team_id: row.team_id, team_key: row.team_key, hundredths: hundredths_of(row),
                  timing: row.to_timing.to_s, swimmer_ids: swimmers[row.import_key] || [], mrr_id: row.meeting_relay_result_id)
      end
    end

    def rows_by_key
      @rows_by_key ||= import_rows.index_by(&:import_key)
    end

    # { import key => swimmer ids by relay order } of the staged relay swimmers (nil for an unmatched member).
    def staged_swimmer_ids
      paths = import_rows.map(&:phase_file_path).uniq
      return {} if paths.empty?

      GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: paths, parent_import_key: import_rows.map(&:import_key))
                                              .order(:relay_order).pluck(:parent_import_key, :swimmer_id)
                                              .each_with_object({}) { |(key, swimmer_id), index| (index[key] ||= []) << swimmer_id }
    end

    def staged_lap_counts
      @staged_lap_counts ||= begin
        paths = import_rows.map(&:phase_file_path).uniq
        paths.empty? ? {} : GogglesDb::DataImportRelayLap.where(phase_file_path: paths, parent_import_key: rows_by_key.keys).group(:parent_import_key).count
      end
    end

    def hundredths_of(row) = (row.minutes.to_i * 6000) + (row.seconds.to_i * 100) + row.hundredths.to_i

    # { relay category code => undivided } of the season of the meeting.
    def undivided_codes
      @undivided_codes ||= GogglesDb::CategoryType.where(season_id: GogglesDb::Meeting.unscoped.where(id: meeting_id).select(:season_id), relay: true)
                                                  .pluck(:code, :undivided).to_h
    end

    # A move from an age band to the undivided category of the season.
    def category_widening?(candidate)
      target = self.class.program_key_parts(candidate['merge_target_program_key'])[2]
      undivided_codes[target] == true && undivided_codes[candidate['category_code']] == false
    end

    # The meeting event of a staged relay: the one of its program, else the one of its session order and event code
    # (only when the meeting holds exactly one such event).
    def event_id_for(row)
      program_event_ids[row.meeting_program_id.to_i] || events_by_session_code[self.class.program_key_parts(row.meeting_program_key).first(2)]
    end

    def program_event_ids
      @program_event_ids ||= begin
        ids = import_rows.filter_map { |row| row.meeting_program_id.to_i if row.meeting_program_id.to_i.positive? }.uniq
        ids.empty? ? {} : GogglesDb::MeetingProgram.unscoped.where(id: ids).pluck(:id, :meeting_event_id).to_h
      end
    end

    # { [session order, event code] => meeting event id } of the meeting events of the DB (unique pairs only).
    def events_by_session_code
      @events_by_session_code ||= meeting_events.group_by { |_id, session_order, code| [session_order.to_i, code.to_s] }
                                                .filter_map { |key, rows| [key, rows.first.first] if rows.one? }.to_h
    end

    def meeting_events
      @meeting_events ||= GogglesDb::MeetingEvent.unscoped.joins(:meeting_session, :event_type).where(meeting_sessions: { meeting_id: })
                                                 .pluck('meeting_events.id', 'meeting_sessions.session_order', 'event_types.code')
    end

    # The meeting events of the staged relays (of this meeting only).
    def event_ids
      own = meeting_events.to_set(&:first)
      entries.filter_map(&:meeting_event_id).uniq.select { |event_id| own.include?(event_id) }
    end

    def claimed_ids
      @claimed_ids ||= entries.filter_map { |entry| entry.mrr_id.to_i if entry.bound? }.to_set
    end

    def pairing_for(event_id)
      Pairing.new(staged: entries.select { |entry| entry.meeting_event_id == event_id }, db_rows: @db_relays.of_event(event_id), claimed_ids:)
    end

    # { id => MeetingRelayResult } of the stored relays of the outcomes, with what the candidates show.
    def stored_relays(ids)
      @lap_counts = GogglesDb::RelayLap.unscoped.where(meeting_relay_result_id: ids).group(:meeting_relay_result_id).count
      GogglesDb::MeetingRelayResult.unscoped.where(id: ids)
                                   .includes(:team, meeting_program: [:category_type, :gender_type, { meeting_event: %i[event_type meeting_session] }])
                                   .index_by(&:id)
    end

    def candidate_for(outcome, mrr)
      candidate = relay_attributes(mrr, outcome.row).merge(program_attributes(mrr))
      candidate.merge!(outcome.target ? target_fields(outcome, candidate) : no_target_fields(outcome))
      candidate.merge!(review_fields(outcome, candidate))
      candidate['action'] = self.class.default_action_for(candidate)
      # (true only for a default deletion: a provable duplicate merged into the relay its staged twin is bound to)
      candidate['merge'] = self.class.default_merge?(candidate)
      candidate
    end

    def relay_attributes(mrr, row)
      {
        'id' => mrr.id, 'meeting_program_id' => mrr.meeting_program_id, 'team_id' => mrr.team_id, 'rank' => mrr.rank,
        'minutes' => mrr.minutes, 'seconds' => mrr.seconds, 'hundredths' => mrr.hundredths, 'disqualified' => mrr.disqualified,
        'disqualification_notes' => mrr.disqualification_notes, 'timing' => mrr.to_timing.to_s, 'swimmer_count' => row.swimmer_set.size,
        'lap_count' => @lap_counts[mrr.id].to_i, 'team_name' => mrr.team&.editable_name || mrr.team&.name, 'relay_code' => mrr.relay_code.presence,
        'reason' => 'Not present in its program in the imported source'
      }
    end

    def program_attributes(mrr)
      program = mrr.meeting_program
      event = program.meeting_event
      parts = [event.meeting_session&.session_order, event.event_type&.code, program.category_type&.code, program.gender_type&.code]
      { 'meeting_event_id' => event.id, 'session_order' => parts[0], 'event_code' => parts[1], 'category_code' => parts[2], 'gender_code' => parts[3],
        'meeting_program_key' => parts.compact.join('-') }
    end

    def target_fields(outcome, candidate)
      entry = outcome.target
      staged = rows_by_key[entry.key]
      target_hundredths = entry.hundredths.to_i
      delta = (target_hundredths - candidate_hundredths(candidate)).abs
      unbound = outcome.state == 'target_unbound'
      {
        'merge_available' => true, 'merge_ambiguous' => false, 'merge_target_import_key' => entry.key, 'merge_target_program_key' => entry.program_key,
        'merge_target_meeting_program_id' => entry.meeting_program_id, 'merge_target_team_id' => entry.team_id, 'merge_target_team_key' => entry.team_key,
        'team_change' => false, 'merge_target_timing' => staged ? staged.to_timing.to_s : Timing.new(hundredths: target_hundredths).to_s,
        'merge_target_timing_exact' => delta.zero?, 'merge_target_lap_count' => staged_lap_counts[entry.key].to_i,
        'merge_target_swimmer_count' => Array(entry.swimmer_ids).size, 'merge_target_disqualified' => staged&.disqualified == true,
        'merge_target_timeless' => target_hundredths.zero?, 'merge_target_state' => outcome.state, 'target_state' => outcome.state,
        'target_mrr_id' => outcome.target_mrr_id, 'target_prebound' => false, 'timing_delta_hundredths' => delta, 'pairing_step' => outcome.step,
        'provable_duplicate' => outcome.provable_duplicate, 'open_import_keys' => [], 'same_time_import_keys' => outcome.same_time_keys,
        'reconciliation_kind' => if unbound
                                   delta.zero? ? 'category_correction_exact' : 'category_correction_timing_change'
                                 else
                                   'duplicate'
                                 end
      }
    end

    def no_target_fields(outcome)
      conflict = outcome.state == 'target_conflict'
      {
        'merge_available' => false, 'merge_ambiguous' => conflict, 'merge_target_import_key' => nil, 'merge_target_program_key' => nil,
        'merge_target_meeting_program_id' => nil, 'merge_target_team_id' => nil, 'merge_target_team_key' => nil, 'team_change' => false,
        'merge_target_timing' => nil, 'merge_target_timing_exact' => false, 'merge_target_lap_count' => 0, 'merge_target_swimmer_count' => 0,
        'merge_target_state' => outcome.state, 'target_state' => outcome.state, 'target_mrr_id' => nil, 'target_prebound' => false,
        'timing_delta_hundredths' => 0, 'pairing_step' => nil, 'provable_duplicate' => false, 'open_import_keys' => outcome.open_keys,
        'same_time_import_keys' => outcome.same_time_keys, 'reconciliation_kind' => conflict ? 'ambiguous' : 'absent'
      }
    end

    # 'review_reasons' / 'review_required' (see the class comment).
    def review_fields(outcome, candidate)
      reasons = []
      widening = false
      if outcome.state == 'target_conflict'
        reasons << (outcome.open_keys.size > 1 ? 'multiple_imported_targets' : 'multiple_stored_relays')
      elsif outcome.target
        widening = outcome.state == 'target_unbound' && category_widening?(candidate)
        reasons << 'category_widening' if widening
        reasons << 'gender_change' if gender_change?(candidate)
        reasons << 'outcome_change' if outcome_change?(candidate)
        reasons << 'timing_delta' if candidate['timing_delta_hundredths'].to_i > TIMING_REVIEW_THRESHOLD_HUNDREDTHS
        reasons << 'swimmers_differ' if outcome.row.swimmers? && outcome.target.swimmer_set != outcome.row.swimmer_set
      end
      { 'review_required' => reasons.any?, 'review_reasons' => reasons, 'category_step_delta' => nil, 'category_widening' => widening }
    end

    def gender_change?(candidate)
      target = self.class.program_key_parts(candidate['merge_target_program_key']).last.to_s
      target.present? && candidate['gender_code'].present? && target != candidate['gender_code'].to_s
    end

    def outcome_change?(candidate)
      target_invalid = candidate['merge_target_disqualified'] == true || candidate['merge_target_timeless'] == true
      own_invalid = ActiveModel::Type::Boolean.new.cast(candidate['disqualified']) == true || candidate_hundredths(candidate).zero?
      target_invalid != own_invalid
    end

    def candidate_hundredths(candidate)
      (candidate['minutes'].to_i * 6000) + (candidate['seconds'].to_i * 100) + candidate['hundredths'].to_i
    end

    def sort_key(candidate)
      [candidate['session_order'].to_i, candidate['event_code'].to_s, candidate['category_code'].to_s, candidate['gender_code'].to_s,
       candidate['team_id'].to_i, candidate['rank'].to_i, candidate['id'].to_i]
    end
  end
end

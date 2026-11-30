# frozen_string_literal: true

module DataFix
  # Read-only Phase 5 outcome model. It explains what commit will do with each
  # staged individual result under the independent correction/purge modes.
  class ResultOutcomePlanner
    COMPARED_COLUMNS = %w[rank minutes seconds hundredths disqualified standard_points meeting_points goggle_cup_points].freeze

    attr_reader :source_path, :meeting_id, :season_id, :row_outcomes, :candidate_outcomes, :counts, :warnings

    def initialize(source_path:, meeting_id:, season_id:, correction_enabled: nil, purge_enabled: nil, overwrite_enabled: nil, overwrite_candidates: [],
                   badge_rows: [])
      @source_path = source_path
      @meeting_id = meeting_id.to_i
      @season_id = season_id.to_i
      @correction_enabled = correction_enabled.nil? ? overwrite_enabled == true : correction_enabled == true
      @purge_enabled = purge_enabled.nil? ? overwrite_enabled == true : purge_enabled == true
      @stored_candidates = Array(overwrite_candidates)
      @badge_rows = Array(badge_rows)
      build!
    end

    def outcome_for(import_key)
      row_outcomes[import_key.to_s]
    end

    def to_h
      {
        'counts' => counts,
        'row_outcomes' => row_outcomes,
        'candidate_outcomes' => candidate_outcomes,
        'warnings' => warnings
      }
    end

    private

    def build!
      rows = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path).to_a
      discovered = DataFix::IndividualResultOverwriteReconciler.new(meeting_id:, import_rows: rows).discover
      stored_by_id = @stored_candidates.index_by { |candidate| candidate['id'].to_i }
      candidates = discovered.map do |current|
        stored = stored_by_id[current['id'].to_i] || {}
        action = stored['action'].to_s
        unless DataFix::IndividualResultOverwriteReconciler::ACTIONS.include?(action)
          action = if stored['selected'] == true
                     (current['target_state'] || current['merge_target_state']) == 'target_unbound' ? 'correct' : 'delete'
                   else
                     'keep'
                   end
        end
        current['target_state'] ||= current['merge_target_state']
        current.merge('action' => action,
                      'merge' => stored.key?('merge') ? stored['merge'] == true : false,
                      'missing_from_stored_snapshot' => stored.empty?)
      end

      target_by_import_key = candidates.index_by { |candidate| candidate['merge_target_import_key'] }.reject { |key, _| key.blank? }
      existing_rows = GogglesDb::MeetingIndividualResult.where(id: rows.filter_map(&:meeting_individual_result_id)).index_by(&:id)
      @row_outcomes = {}
      @candidate_outcomes = {}
      @warnings = []
      @counts = Hash.new(0)
      counts[:total_rows] = rows.size

      rows.each do |row|
        outcome = row_outcome(row, target_by_import_key[row.import_key], existing_rows)
        row_outcomes[row.import_key] = outcome
        counts[outcome['outcome'].to_sym] += 1
      end

      candidates.each do |candidate|
        outcome = candidate_outcome(candidate)
        candidate_outcomes[candidate['id'].to_i] = outcome
        counts[outcome] += 1
      end

      counts[:physical_creates] = counts[:create] + counts[:duplicate_risk] + counts[:reconciliation_available]
      counts[:net_mir_delta] = counts[:physical_creates] - counts[:candidate_delete] - counts[:candidate_merge]
      counts[:badge_category_updates] = badge_category_update_count
      build_warnings(candidates)
    end

    def row_outcome(row, candidate, existing_rows)
      base = {
        'import_key' => row.import_key,
        'meeting_individual_result_id' => row.meeting_individual_result_id,
        'program_key' => row.meeting_program_key
      }
      if candidate && candidate['action'] == 'correct' && correction_enabled?
        lap_effect_key = candidate['merge_target_timing_exact'] == true ? 'preserve' : 'replace'
        return base.merge('outcome' => 'reassign', 'source_mir_id' => candidate['id'],
                          'old_program_key' => candidate['meeting_program_key'],
                          'timing_exact' => candidate['merge_target_timing_exact'] == true,
                          'lap_effect' => lap_effect_key,
                          'label' => I18n.t('data_import.data_fix.outcome_label_reassign',
                                            mir_id: candidate['id'],
                                            lap_effect: I18n.t("data_import.data_fix.outcome_lap_effect_#{lap_effect_key}")))
      end
      return purge_outcome(row, candidate, base, existing_rows) if candidate && candidate['action'] == 'delete' && purge_enabled?

      if candidate && row.meeting_individual_result_id.nil?
        kind = candidate['action'] == 'correct' && !correction_enabled? ? 'reconciliation_available' : 'duplicate_risk'
        return base.merge('outcome' => kind, 'source_mir_id' => candidate['id'],
                          'old_program_key' => candidate['meeting_program_key'],
                          'label' => I18n.t(outcome_label_key_for(kind)))
      end

      staged_outcome(row, base, existing_rows)
    end

    # Target row of a candidate marked for deletion with purge on. A real merge pair (target_bound) purged without
    # lap merge creates nothing: the imported row keeps the existing correct-program MIR it is bound to.
    def purge_outcome(row, candidate, base, existing_rows)
      base = base.merge('source_mir_id' => candidate['id'], 'old_program_key' => candidate['meeting_program_key'])
      if candidate['target_state'] == 'target_bound' && candidate['merge'] == true
        return base.merge('outcome' => 'merge_target',
                          'label' => I18n.t('data_import.data_fix.outcome_label_merge_target', mir_id: candidate['id']))
      end
      return staged_outcome(row, base, existing_rows) if row.meeting_individual_result_id.present?

      base.merge('outcome' => 'create', 'label' => I18n.t('data_import.data_fix.outcome_label_create_replacement', mir_id: candidate['id']))
    end

    # What the commit does with the staged row itself: create it, or update / leave its bound MIR.
    def staged_outcome(row, base, existing_rows)
      return base.merge('outcome' => 'create', 'label' => I18n.t('data_import.data_fix.outcome_label_create')) if row.meeting_individual_result_id.nil?

      existing = existing_rows[row.meeting_individual_result_id.to_i]
      changed = existing && COMPARED_COLUMNS.any? { |column| comparable_value(row, column) != comparable_value(existing, column) }
      base.merge('outcome' => changed ? 'update' : 'no_change',
                 'label' => I18n.t(changed ? 'data_import.data_fix.outcome_label_update' : 'data_import.data_fix.outcome_label_no_change'))
    end

    def outcome_label_key_for(kind)
      kind == 'duplicate_risk' ? 'data_import.data_fix.outcome_label_duplicate_risk' : 'data_import.data_fix.outcome_label_reconciliation_available'
    end

    def candidate_outcome(candidate)
      case candidate['action']
      when 'correct'
        correction_enabled? ? :candidate_reassign : :candidate_correction_inactive
      when 'delete'
        return :candidate_delete_inactive unless purge_enabled?
        return :candidate_merge if candidate['target_state'] == 'target_bound' && candidate['merge'] == true

        :candidate_delete
      else
        :candidate_ignored
      end
    end

    def comparable_value(row, column)
      value = row.public_send(column)
      value.respond_to?(:to_d) && %w[standard_points meeting_points goggle_cup_points].include?(column) ? value.to_d : value
    end

    def correction_enabled?
      @correction_enabled == true
    end

    def purge_enabled?
      @purge_enabled == true
    end

    def badge_category_update_count
      season = GogglesDb::Season.find_by(id: season_id)
      return 0 unless season&.season_type_id == GogglesDb::SeasonType::MAS_FIN_ID

      ids = @badge_rows.filter_map { |row| row['badge_id'].to_i if row['badge_id'].to_i.positive? }
      badges = GogglesDb::Badge.where(id: ids).index_by(&:id)
      @badge_rows.count do |row|
        badge = badges[row['badge_id'].to_i]
        badge && row['category_type_id'].to_i.positive? && badge.category_type_id.to_i != row['category_type_id'].to_i
      end
    end

    def build_warnings(candidates)
      candidates.each do |candidate|
        next unless ignored_correction?(candidate)

        warnings << I18n.t('data_import.data_fix.outcome_warning_ignored_correction', mir_id: candidate['id'])
      end
      correction_rows = candidates.count { |candidate| candidate['action'] == 'correct' }
      delete_rows = candidates.count { |candidate| candidate['action'] == 'delete' }
      review_rows = candidates.count { |candidate| candidate['review_required'] == true || candidate['target_state'] == 'target_conflict' }
      kept_pairs = candidates.count { |candidate| candidate['action'] == 'keep' && candidate['target_state'] == 'target_bound' }
      warnings << I18n.t('data_import.data_fix.outcome_warning_reconciliation_off') if correction_rows.positive? && !correction_enabled?
      warnings << I18n.t('data_import.data_fix.outcome_warning_purge_inactive', count: delete_rows) if delete_rows.positive? && !purge_enabled?
      warnings << I18n.t('data_import.data_fix.outcome_warning_review_required', count: review_rows) if review_rows.positive?
      warnings << I18n.t('data_import.data_fix.outcome_warning_kept_merge_pairs', count: kept_pairs) if kept_pairs.positive?
      return unless candidates.any? { |candidate| candidate['missing_from_stored_snapshot'] == true }

      warnings << I18n.t('data_import.data_fix.outcome_warning_new_candidates')
    end

    # A correctable row (target_unbound: its imported row is not bound to any MIR) left uncorrected: the imported
    # row is created while the old MIR remains. (A kept real merge pair, target_bound, creates nothing: it is
    # reported once, as outcome_warning_kept_merge_pairs.)
    def ignored_correction?(candidate)
      return false unless candidate['target_state'] == 'target_unbound' && candidate['merge_target_import_key'].present?

      candidate['action'] == 'keep' || (candidate['action'] == 'correct' && !correction_enabled?)
    end
  end
end

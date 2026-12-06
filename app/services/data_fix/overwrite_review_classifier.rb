# frozen_string_literal: true

module DataFix
  # OverwriteReviewClassifier: marks individual-result reconciliation candidates
  # that are too ambiguous for automatic correction. Category distance is read
  # from the ordered individual eventable categories of the meeting season;
  # timing review uses a strict two-second threshold. A correction moving the
  # result to another team ('team_change') is listed for review too (its default
  # action stays the one of its target state: a safe unique correction is corrected).
  #
  # Since 0.10.121 also listed for review (default action unchanged):
  # - 'gender_change': the program of the staged row has another gender than the existing result's;
  # - 'session_change': the staged row is in another session than the existing result (an event held once);
  # - 'outcome_change': exactly one side is disqualified or without a time (a valid row now disqualified, or the
  #   reverse).
  # Each one is told only when both sides are known (a candidate without a target, or stored before the field
  # existed, gets none).
  class OverwriteReviewClassifier
    CATEGORY_JUMP_MINIMUM_STEPS = 2
    TIMING_REVIEW_THRESHOLD_HUNDREDTHS = 200

    def initialize(season_id:)
      @category_positions = category_positions_for(season_id)
    end

    def call(candidate)
      reasons = structural_reasons(candidate)
      reasons << 'team_change' if candidate['team_change'] == true
      reasons.concat(participation_reasons(candidate))
      category_delta = category_step_delta(candidate)
      timing_delta = candidate['timing_delta_hundredths'].to_i

      reasons << 'category_jump' if category_delta.to_i >= CATEGORY_JUMP_MINIMUM_STEPS
      reasons << 'timing_delta' if timing_delta.positive? && timing_delta > TIMING_REVIEW_THRESHOLD_HUNDREDTHS

      {
        'review_required' => reasons.any?,
        'review_reasons' => reasons.uniq,
        'category_step_delta' => category_delta,
        'timing_delta_hundredths' => timing_delta
      }
    end

    private

    attr_reader :category_positions

    def category_positions_for(season_id)
      return {} unless season_id.to_i.positive?

      GogglesDb::CategoryType
        .where(season_id: season_id, relay: false, out_of_race: false)
        .order(:age_begin, :age_end, :code)
        .pluck(:code)
        .each_with_index
        .to_h
    end

    def structural_reasons(candidate)
      reasons = []
      reasons << 'multiple_imported_targets' if candidate['merge_ambiguous'] == true
      reasons << 'multiple_correct_results' if candidate['correct_result_count'].to_i > 1
      reasons << 'inconsistent_target_binding' if candidate['target_prebound'] == true
      reasons << 'inconsistent_target_binding' if candidate['target_state'] == 'target_conflict' && reasons.empty?
      reasons
    end

    # 'gender_change', 'session_change', 'outcome_change' (see the class comment).
    def participation_reasons(candidate)
      reasons = []
      reasons << 'gender_change' if target_part_differs?(candidate, 'gender_code', 3)
      reasons << 'session_change' if target_part_differs?(candidate, 'session_order', 0)
      reasons << 'outcome_change' if outcome_change?(candidate)
      reasons
    end

    # True when the part +index+ of the target program key and the candidate's +key+ are both present and differ.
    def target_part_differs?(candidate, key, index)
      target_part = candidate['merge_target_program_key'].to_s.split('-', 4)[index].to_s
      own_part = candidate[key].to_s
      target_part.present? && own_part.present? && target_part != own_part
    end

    def outcome_change?(candidate)
      return false unless candidate['merge_target_import_key'].present? && candidate.key?('merge_target_timeless')

      target_invalid = candidate['merge_target_disqualified'] == true || candidate['merge_target_timeless'] == true
      own_invalid = ActiveModel::Type::Boolean.new.cast(candidate['disqualified']) == true ||
                    %w[minutes seconds hundredths].all? { |key| candidate[key].to_i.zero? }
      target_invalid != own_invalid
    end

    def category_step_delta(candidate)
      source_category = candidate['category_code'].to_s
      target_category = candidate['merge_target_program_key'].to_s.split('-', 4)[2].to_s
      source_position = category_positions[source_category]
      target_position = category_positions[target_category]
      return nil unless source_position && target_position

      (target_position - source_position).abs
    end
  end
end

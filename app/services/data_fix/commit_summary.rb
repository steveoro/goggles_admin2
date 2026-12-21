# frozen_string_literal: true

module DataFix
  #
  # = DataFix::CommitSummary
  #
  # Read model of the commit summary page (and of the 'summary' JSON stored on Ops::CommitReport): how the meeting
  # was matched, existing / new counts per entity, the confidently-new teams and swimmers (DataFix::ReviewRules),
  # results to create or update, overwrite deletions and team scores. Reads the phase files and the staging rows, plus
  # the batched DB checks of DataFix::BadgeTeamChange (0.10.111: the badge team changes, a moved badge counts as an
  # existing badge) and of DataFix::ResultOutcomePlanner (the results changing team).
  #
  class CommitSummary
    Row = Data.define(:key, :existing, :new)
    LIST_LIMIT = 50

    attr_reader :pipeline, :summary

    def initialize(pipeline:, summary: nil)
      @pipeline = pipeline
      @summary = summary || pipeline.summary
    end

    def meeting
      data = pipeline.phase_data(1)
      { 'id' => data['id'], 'name' => data['name'], 'code' => data['code'], 'header_date' => data['header_date'],
        'matched_by' => matched_by(data) }
    end

    # 'fin' (FIN event id), 'operator' (meeting chosen in Step 1), 'other' (name match), or nil (new meeting).
    def matched_by(data = pipeline.phase_data(1))
      return nil if data['id'].blank?
      return 'fin' if DataFix::ReviewRules.meeting_matched_by_fin?(data)
      return 'operator' if pipeline.phase_meta(1)['operator_edit'].present?

      'other'
    end

    def rows
      p1 = pipeline.phase_data(1)
      p2 = pipeline.phase_data(2)
      p3 = pipeline.phase_data(3)
      events = Array(pipeline.phase_data(4)['sessions']).flat_map { |session| Array(session['events']) }
      individual_existing = outcome_counts[:no_change].to_i + outcome_counts[:update].to_i +
                            outcome_counts[:reassign].to_i + outcome_counts[:merge_target].to_i + staged[:mrr_existing]
      individual_new = outcome_counts[:physical_creates].to_i + staged[:mrr_new]
      moved = badge_team_change_detections.select { |_key, detection| detection['action'] == 'move' }
      [
        split(:sessions, Array(p1['meeting_session'])) { |row| row['id'].present? },
        split(:teams, teams_once(Array(p2['teams']))) { |row| row['team_id'].present? },
        split(:swimmers, swimmers_once(Array(p3['swimmers']), Array(p2['teams']))) { |row| row['swimmer_id'].present? },
        # (a badge moved to the new team keeps its id: existing, although its 'badge_id' is nil, i.e. "no exact match")
        split(:badges, Array(p3['badges'])) { |row| row['badge_id'].present? || moved.key?(DataFix::BadgeTeamChange.key_for(row)) },
        split(:events, events) { |row| row['id'].present? || row['meeting_event_id'].present? },
        Row.new(key: :results, existing: individual_existing, new: individual_new)
      ]
    end

    delegate :new_teams, to: :summary
    delegate :new_swimmers, to: :summary

    def overwrite_deletions
      return 0 unless DataFix::OverwriteMetadata.purge_enabled?(overwrite_metadata)

      Array(overwrite_metadata.dig('snapshot', 'candidates')).count { |candidate| candidate['action'] == 'delete' }
    end

    # The stored relays marked for deletion that the commit deletes (the relay block's Purge switch is on).
    def relay_overwrite_deletions
      return 0 unless DataFix::OverwriteMetadata.purge_enabled?(relay_overwrite_metadata)

      relay_candidates.count { |candidate| candidate['action'] == 'delete' }
    end

    # Every destructive deletion the commit acknowledgement covers: individual results plus stored relays.
    def purge_deletions_total = overwrite_deletions + relay_overwrite_deletions

    # What the relay reconciliation block does at commit (the same rules as the individual block: a move needs
    # Correction on, a deletion Purge on): { moves:, deleted:, merged:, kept:, review:, correction_inactive:, delete_inactive: }
    # (deleted includes the merged ones; inactive = actions set while their switch is off).
    def relay_overwrite_breakdown
      correction = DataFix::OverwriteMetadata.correction_enabled?(relay_overwrite_metadata)
      purge = DataFix::OverwriteMetadata.purge_enabled?(relay_overwrite_metadata)
      corrects = relay_candidates.count { |candidate| candidate['action'] == 'correct' }
      deletes = relay_candidates.select { |candidate| candidate['action'] == 'delete' }
      {
        moves: correction ? corrects : 0, correction_inactive: correction ? 0 : corrects,
        deleted: purge ? deletes.size : 0, delete_inactive: purge ? 0 : deletes.size,
        merged: purge ? deletes.count { |candidate| candidate['merge'] == true && candidate['target_state'] == 'target_bound' } : 0,
        kept: relay_candidates.count { |candidate| candidate['action'] == 'keep' },
        review: relay_candidates.count { |candidate| candidate['review_required'] == true || candidate['target_state'] == 'target_conflict' }
      }
    end

    # Why the stored relays move to another program ({ reason => count }, non-zero only).
    def relay_move_reasons
      DataFix::OverwriteMetadata.move_reasons_in(pipeline.phase_meta(5), key: DataFix::OverwriteMetadata::RELAY_META_KEY)
    end

    def result_outcome_planner
      @result_outcome_planner ||= DataFix::ResultOutcomePlanner.new(
        source_path: pipeline.source_path,
        meeting_id: meeting['id'] || pipeline.phase_data(1)['meeting_id'],
        season_id: pipeline.season&.id,
        correction_enabled: DataFix::OverwriteMetadata.correction_enabled?(overwrite_metadata),
        purge_enabled: DataFix::OverwriteMetadata.purge_enabled?(overwrite_metadata),
        overwrite_candidates: overwrite_metadata.dig('snapshot', 'candidates') || [],
        badge_rows: Array(pipeline.phase_data(3)['badges']),
        team_name_by_key: DataFix::BadgeTeamChange.team_name_by_key(pipeline.phase_data(2)),
        badge_team_changes: badge_team_change_detections
      )
    end

    def outcome_counts = result_outcome_planner.counts

    # { team_changes:, badge_moves:, badge_team_change_creates: } (DataFix::ResultOutcomePlanner counts): existing results
    # changing team, old badges moved to the new team, new badges created next to a badge of another team.
    def team_change_counts
      %i[team_changes badge_moves badge_team_change_creates].index_with { |key| outcome_counts[key].to_i }
    end

    # { "swimmer_key|team_key" => detection } of DataFix::BadgeTeamChange for the source (computed once).
    def badge_team_change_detections
      @badge_team_change_detections ||= DataFix::BadgeTeamChange.for_pipeline(pipeline)
    end

    # The badge team changes, by swimmer name: { 'swimmer_key', 'swimmer_name', 'swimmer_id', 'badge_id' (the old badge),
    # 'from_team_id', 'from_team_name', 'to_team_id' (nil = new team), 'to_team_name', 'to_team_label', 'action'
    # (effective: 'move' | 'create'), 'blockers', 'resolved' (a valid Step 3 choice), 'choice_stale' }.
    def badge_team_changes
      @badge_team_changes ||= begin
        names = swimmer_names_by_key
        badge_team_change_detections.values.map { |detection| badge_team_change_entry(detection, names) }
                                    .sort_by { |entry| [entry['swimmer_name'].to_s, entry['swimmer_key'].to_s] }
      end
    end

    # Every candidate outcome of DataFix::ResultOutcomePlanner: the *_inactive ones are actions set while their mode
    # (correction / purge) is off, so the commit leaves those MIRs untouched.
    def overwrite_breakdown
      {
        reassign: outcome_counts[:candidate_reassign].to_i,
        merge: outcome_counts[:candidate_merge].to_i,
        delete: outcome_counts[:candidate_delete].to_i,
        ignored: outcome_counts[:candidate_ignored].to_i,
        correction_inactive: outcome_counts[:candidate_correction_inactive].to_i,
        delete_inactive: outcome_counts[:candidate_delete_inactive].to_i
      }
    end

    def team_scores = Array(pipeline.phase_data(2)['team_scores'])

    # (0.20.49) The team scores the commit stores: one per team (DataFix::TeamScores).
    def team_scores_count = DataFix::TeamScores.new(team_scores, pipeline.phase_data(2)['teams']).kept_count

    delegate :result_free?, to: :pipeline

    # (0.20.31) The source rule recorded by Phase 1 (DataFix::SourceChoice::Choice#to_meta: 'source', 'reason', 'pdf',
    # 'crawl', 'provider'), or nil for a source the rule does not cover.
    def source_choice
      choice = pipeline.phase_meta(1)['source_choice']
      choice.is_a?(Hash) ? choice : nil
    end

    # The line saying which source is committed (the crawl the rule weighed, or the LT4 of a result PDF) and whether the
    # rule chose it, with its reason; nil without a recorded choice.
    def source_choice_text
      choice = source_choice
      return unless choice

      kind = File.basename(pipeline.source_path.to_s) == choice['crawl'].to_s ? 'crawl' : 'pdf'
      chosen = choice['source'].to_s == kind ? 'chosen' : 'not_chosen'
      provider = I18n.t("data_fix.source_choice.providers.#{choice['provider']}", default: choice['provider'].to_s)
      reason = I18n.t("data_fix.source_choice.reasons.#{choice['reason']}", pdf: choice['pdf'].to_s, provider:, default: choice['reason'].to_s)
      I18n.t("data_fix.commit_summary.source_choice.#{kind}_#{chosen}", provider:, pdf: choice['pdf'].to_s, reason:)
    end

    def to_h
      { 'meeting' => meeting, 'stage' => summary.stage, 'source_choice' => source_choice,
        'rows' => rows.to_h { |row| [row.key.to_s, { 'existing' => row.existing, 'new' => row.new }] },
        'new_teams' => new_teams.first(LIST_LIMIT), 'new_swimmers' => new_swimmers.first(LIST_LIMIT),
        'new_teams_count' => new_teams.size, 'new_swimmers_count' => new_swimmers.size,
        'overwrite_deletions' => overwrite_deletions, 'overwrite_breakdown' => overwrite_breakdown,
        'relay_overwrite_deletions' => relay_overwrite_deletions, 'relay_overwrite_breakdown' => relay_overwrite_breakdown,
        'result_outcomes' => outcome_counts, 'result_warnings' => result_outcome_planner.warnings,
        'badge_team_changes' => badge_team_changes.first(LIST_LIMIT), 'badge_team_changes_count' => badge_team_changes.size,
        'team_scores' => team_scores_count, 'result_free' => result_free? }
    end

    private

    def swimmer_names_by_key
      Array(pipeline.phase_data(3)['swimmers']).each_with_object({}) do |swimmer, index|
        name = swimmer['complete_name'].presence || [swimmer['last_name'], swimmer['first_name']].compact.join(' ').presence
        index[swimmer['key']] ||= name if swimmer['key'].present? && name
      end
    end

    def badge_team_change_entry(detection, names)
      to_team_name = detection['to_team_name'].presence || detection['team_key']
      to_team_label = detection['to_team_id'] ? to_team_name : "#{to_team_name} (#{I18n.t('data_import.data_fix.new_team_label')})"
      {
        'swimmer_key' => detection['swimmer_key'], 'swimmer_name' => names[detection['swimmer_key']] || detection['swimmer_key'],
        'swimmer_id' => detection['swimmer_id'], 'badge_id' => detection['from_badge_id'], 'from_team_id' => detection['from_team_id'],
        'from_team_name' => detection['from_team_name'], 'to_team_id' => detection['to_team_id'], 'to_team_name' => to_team_name,
        'to_team_label' => to_team_label, 'action' => detection['action'], 'blockers' => Array(detection['blockers']),
        'resolved' => detection['resolved'] == true, 'choice_stale' => detection['choice_stale'] == true
      }
    end

    # (a malformed block reads as none: the commit preflight shown on the same page blocks it)
    def overwrite_metadata
      @overwrite_metadata ||= DataFix::OverwriteMetadata.readable_overwrite(pipeline.phase_meta(5)['individual_result_overwrite']) || {}
    end

    def relay_overwrite_metadata
      @relay_overwrite_metadata ||= DataFix::OverwriteMetadata.readable_overwrite(
        pipeline.phase_meta(5)[DataFix::OverwriteMetadata::RELAY_META_KEY], key: DataFix::OverwriteMetadata::RELAY_META_KEY
      ) || {}
    end

    def relay_candidates = Array(relay_overwrite_metadata.dig('snapshot', 'candidates'))

    # (0.20.42) The Phase 2 teams without the new keys the commit joins to another key (DataFix::TeamAliases, as the
    # Phase 2 verdict counts them).
    def teams_once(teams)
      aliases = DataFix::TeamAliases.aliases(teams)
      teams.reject { |team| team['team_id'].blank? && aliases.key?(team['key']) }
    end

    # (0.20.42) The Phase 3 swimmers without the new keys the commit gives the id of another key ('same_swimmer_as' of
    # DataFix::SharedSwimmerIds, on copies, as the Phase 3 verdict counts them).
    def swimmers_once(swimmers, teams)
      copies = swimmers.map(&:dup)
      DataFix::SharedSwimmerIds.annotate_same_swimmers!(copies, team_ids: DataFix::SharedSwimmerIds.team_ids_for(teams))
      copies.reject { |swimmer| swimmer['swimmer_id'].blank? && swimmer['same_swimmer_as'].present? }
    end

    def split(key, list, &)
      existing = list.count(&)
      Row.new(key:, existing:, new: list.size - existing)
    end

    def staged
      @staged ||= begin
        mirs = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: pipeline.source_path)
        mrrs = GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: pipeline.source_path)
        { mir_existing: mirs.where.not(meeting_individual_result_id: nil).count, mir_new: mirs.where(meeting_individual_result_id: nil).count,
          mrr_existing: mrrs.where.not(meeting_relay_result_id: nil).count, mrr_new: mrrs.where(meeting_relay_result_id: nil).count }
      end
    end
  end
end

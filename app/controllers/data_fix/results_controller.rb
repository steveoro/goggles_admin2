# frozen_string_literal: true

module DataFix
  # ResultsController: Phase 5 (results) review, per-row overwrite metadata and result verification endpoints.
  class ResultsController < BaseController
    # Actions that change which DB rows the staged rows carry (an overwrite mode or action, a binding): after a
    # successful one the rank step of Phase 5 runs again (#rerank_programs!), so the staged ranks stay the ones the
    # commit must write. (A review GET re-ranks when it rebuilt the overwrite block: BaseController#review_overwrite_block.)
    RERANK_ACTIONS = %i[toggle_individual_result_overwrite update_individual_result_overwrite_candidate
                        update_individual_result_merge_candidate bulk_update_individual_result_overwrite
                        verify_result verify_all_results confirm_result_duplicate].freeze
    # The ids a confirmed duplicate takes from the existing relay result (#confirm_result_duplicate; an individual
    # result: DataFix::ResultVerifier::AUTO_FIX_COLUMNS).
    RELAY_BOUND_IDS = %i[meeting_program_id team_id team_affiliation_id].freeze

    after_action :rerank_programs!, only: RERANK_ACTIONS

    def review_results
      source_path = @source_path
      phase_path = pipeline.phase_path(5)

      # Build/rebuild phase 5 (staging rows + program list) when missing, on rescan, or when stale without edits
      return unless ensure_phase_file!(phase: 5, review_path: method(:review_results_path))

      @retry_needed = pipeline.settle!(5)
      # FINA/LEN source: its printed ranks are the official places, kept as printed (the alert at the top of the page)
      @international_federation = Recompute::International.federation_code(pipeline.season)

      # Load phase5 JSON with program groups
      if File.exist?(phase_path)
        phase5_json = JSON.parse(File.read(phase_path))

        # Load staging rows before overwrite metadata: a refresh without the build lease (rendered from memory) is
        # derived from the same staged MIR rows.
        staging = DataFix::StagingRows.load_staging_rows(source_path)
        phase1_path = pipeline.phase_path(1)
        phase3_path = pipeline.phase_path(3)
        phase1_data = File.exist?(phase1_path) ? JSON.parse(File.read(phase1_path))['data'] || {} : {}
        phase3_data = File.exist?(phase3_path) ? JSON.parse(File.read(phase3_path))['data'] || {} : {}

        phase5_meta = phase5_json['_meta'].is_a?(Hash) ? phase5_json['_meta'] : {}
        overwrite_meta = step5_overwrite_metadata(phase5_meta['individual_result_overwrite'],
                                                  meeting_id: phase1_data['id'] || phase1_data['meeting_id'], import_rows: staging[:mirs])
        relay_meta = step5_overwrite_metadata(phase5_meta['relay_result_overwrite'], meeting_id: phase1_data['id'] || phase1_data['meeting_id'],
                                                                                     import_rows: staging[:mrrs], key: DataFix::OverwriteMetadata::RELAY_META_KEY)
        # (a rebuilt block re-ranked the programs: the rows read above may hold the previous ranks)
        staging = DataFix::StagingRows.load_staging_rows(source_path) if @ranks_refreshed

        overwrite_snapshot = overwrite_meta['snapshot'].is_a?(Hash) ? overwrite_meta['snapshot'] : {}
        @overwrite_correction_enabled = DataFix::OverwriteMetadata.correction_enabled?(overwrite_meta)
        @overwrite_purge_enabled = DataFix::OverwriteMetadata.purge_enabled?(overwrite_meta)
        @overwrite_existing_results = @overwrite_correction_enabled || @overwrite_purge_enabled
        @overwrite_candidates = Array(overwrite_snapshot['candidates'])
        overwrite_counts = DataFix::OverwriteMetadata.overwrite_counts(overwrite_snapshot)
        @overwrite_selected_count = overwrite_counts[:selected_count]
        @overwrite_correct_count = overwrite_counts[:correct_count]
        @overwrite_delete_count = overwrite_counts[:delete_count]
        @overwrite_keep_count = overwrite_counts[:keep_count]
        @overwrite_review_count = overwrite_counts[:review_count]
        @overwrite_merge_count = overwrite_counts[:merge_count]
        @overwrite_review_candidates = @overwrite_candidates.select do |candidate|
          candidate['review_required'] == true || candidate['target_state'] == 'target_conflict'
        end
        @overwrite_candidates_by_program_key = @overwrite_candidates.group_by do |candidate|
          [candidate['session_order'], candidate['event_code'], candidate['category_code'], candidate['gender_code']].join('-')
        end
        load_relay_overwrite_section(relay_meta)
        # The relays the build could not place (DataFix::RelayBuildReportComponent)
        @relay_build_populate = phase5_meta['populate']
        @phase5_meta = {
          'name' => phase5_json['name'],
          'source_file' => phase5_json['source_file'],
          'retry_needed' => @retry_needed,
          'individual_result_overwrite' => overwrite_meta
        }
        all_programs = phase5_json['programs'] || []
        existing_program_keys = all_programs.to_set do |program|
          [program['session_order'], program['event_code'], program['category_code'], program['gender_code']].join('-')
        end
        @overwrite_candidates_by_program_key.each do |program_key, candidates|
          next if existing_program_keys.include?(program_key)

          candidate = candidates.first
          all_programs << {
            'session_order' => candidate['session_order'],
            'event_key' => candidate['event_code'],
            'event_code' => candidate['event_code'],
            'category_code' => candidate['category_code'],
            'gender_code' => candidate['gender_code'],
            'relay' => false,
            'result_count' => 0,
            'deletion_count' => candidates.size
          }
        end
        @total_programs_count = all_programs.size # Track unfiltered count

        # The already-loaded staging rows are reused by issue detection, filters,
        # pagination counts and the view instead of per-program LIKE queries.
        @result_outcome_planner = DataFix::ResultOutcomePlanner.new(
          source_path:,
          meeting_id: phase1_data['id'] || phase1_data['meeting_id'],
          season_id: pipeline.season&.id,
          correction_enabled: @overwrite_correction_enabled,
          purge_enabled: @overwrite_purge_enabled,
          overwrite_candidates: @overwrite_candidates,
          badge_rows: phase3_data['badges'] || [],
          # (a result moving to a new team is labelled with the Phase 2 name of its team key)
          team_name_by_key: DataFix::BadgeTeamChange.team_name_by_key(pipeline.phase_data(2))
        )
        @result_outcome_counts = @result_outcome_planner.counts
        @result_outcome_warnings = @result_outcome_planner.warnings

        # ALWAYS run server-side issue detection BEFORE pagination
        # This ensures we know about issues regardless of filtering or pagination
        filter_data = DataFix::IssueDetector.load_filter_data(source_path, staging)
        @programs_with_issues = DataFix::IssueDetector.detect_programs_with_issues(all_programs, filter_data, staging)
        @issue_count = @programs_with_issues.size
        # (phase 12) issue markers of the program cards: next/previous issue navigation
        @issue_program_keys = @programs_with_issues.to_set { |program| program_key_for(program) }

        # Server-side filtering: only show programs with issues if filter is active.
        # An explicit filter_issues param always wins; when absent, the filter
        # auto-activates on first render whenever issues are detected (the
        # operator can still toggle it off with filter_issues=0).
        @filter_active = params[:filter_issues].present? ? params[:filter_issues] == '1' : @issue_count.positive?
        all_programs = @programs_with_issues if @filter_active && @issue_count.positive?

        # Filter to show only programs with any new (will-be-created) rows:
        # unmatched parent MIR/MRR OR matched parents that have new child rows (laps, MRS, relay_laps)
        @filter_new_active = params[:filter_new] == '1'
        if @filter_new_active
          all_programs = all_programs.select do |prog|
            program_key = "#{prog['session_order']}-#{prog['event_code']}-#{prog['category_code']}-#{prog['gender_code']}"
            if prog['relay']
              (staging[:mrrs_by_program][program_key] || []).any? { |row| row.meeting_relay_result_id.nil? } ||
                (staging[:relay_swimmers_by_program][program_key] || []).any? { |row| row.meeting_relay_swimmer_id.nil? } ||
                (staging[:relay_laps_by_program][program_key] || []).any? { |row| row.relay_lap_id.nil? }
            else
              (staging[:mirs_by_program][program_key] || []).any? { |row| row.meeting_individual_result_id.nil? } ||
                (staging[:laps_by_program][program_key] || []).any? { |row| row.lap_id.nil? }
            end
          end
        end

        # Filter to show only programs with unmatched parent result rows (MIR/MRR with nil matched ID)
        # This is stricter than filter_new: ignores child rows (laps, MRS, relay_laps)
        @filter_unmatched_active = params[:filter_unmatched] == '1'
        if @filter_unmatched_active
          all_programs = all_programs.select do |prog|
            program_key = "#{prog['session_order']}-#{prog['event_code']}-#{prog['category_code']}-#{prog['gender_code']}"
            if prog['relay']
              (staging[:mrrs_by_program][program_key] || []).any? { |row| row.meeting_relay_result_id.nil? }
            else
              (staging[:mirs_by_program][program_key] || []).any? { |row| row.meeting_individual_result_id.nil? }
            end
          end
        end

        # Count new results for summary display
        @new_result_count = staging[:mirs].count { |row| row.meeting_individual_result_id.nil? } +
                            staging[:mrrs].count { |row| row.meeting_relay_result_id.nil? }

        # Count unmatched parent results (for the (+) filter banner)
        @unmatched_parent_count = @new_result_count

        # Sort programs by event order from phase4 (individual events first, then relays)
        phase4_path = source_resolver.default_phase_path_for(source_path, 4)
        all_programs = Phase5::Paginator.sort_by_event_order(all_programs, phase4_path)

        # Apply pagination to prevent UI slowdown
        @current_page = [params[:page].to_i, 1].max
        @phase5_programs, @total_pages = Phase5::Paginator.paginate(all_programs, @current_page, staging)
        @issue_nav = results_issue_nav(all_programs, staging)
      else
        @phase5_meta = {}
        @phase5_programs = []
        @total_programs_count = 0
        @current_page = 1
        @total_pages = 1
      end

      # Populate data_import_* tables for detailed review (triggered by populate_db only)
      if params[:populate_db].present?
        # (an explicit operator rebuild of phase 5: same recipe as the build, through the pipeline)
        broadcast_progress('Populating DB from phase 5 data...', 0, 100)
        pipeline.build_phase!(5, force: true, strict_upstream: false)
        @populate_stats = pipeline.last_build_result[:stats]
        flash.now[:info] = I18n.t('data_fix.flash.populated', results: @populate_stats[:mir_created], laps: @populate_stats[:laps_created],
                                                              relay_results: @populate_stats[:relay_results_created],
                                                              relay_swimmers: @populate_stats[:relay_swimmers_created],
                                                              relay_laps: @populate_stats[:relay_laps_created],
                                                              programs: @populate_stats[:programs_matched])

        # populate! rewrote the staging tables: reload before rendering
        staging = DataFix::StagingRows.load_staging_rows(source_path)
      end

      @issue_program_keys ||= Set.new
      # Query data_import tables for display (loaded once, reused per program bucket)
      staging ||= DataFix::StagingRows.load_staging_rows(source_path)
      @mirs_by_program = staging[:mirs_by_program]
      @mrrs_by_program = staging[:mrrs_by_program]
      @all_results = staging[:mirs]

      # Also check for relay results to determine if commit button should be visible
      @has_relay_results = staging[:mrrs].any?

      # Result-free sources (e.g. manifest-only files) can still commit the bare
      # meeting structure: in that case the commit gate requires a valid meeting
      # with valid sessions instead of staged result rows. When staging rows are
      # already present the source is treated as result-bearing and the regular
      # results review UI is rendered.
      @result_free = source_resolver.source_result_free?(source_path) && staging[:mirs].empty? && staging[:mrrs].empty?
      if @result_free
        phase1_path = source_resolver.default_phase_path_for(source_path, 1)
        phase1_data = File.exist?(phase1_path) ? PhaseFileManager.new(phase1_path).data : {}
        @structure_report = Import::StructureValidator.new(phase1_data: phase1_data)
        @structure_errors = @structure_report.error_messages
      end

      # Eager-load swimmers and teams to avoid N+1 queries
      # NOTE: Load ALL swimmer/team IDs from source file, not just from @all_results (which is limited)
      # This ensures the view can find swimmers for any program displayed via pagination
      swimmer_ids = staging[:mirs].filter_map(&:swimmer_id).uniq
      team_ids = staging[:mirs].filter_map(&:team_id).uniq
      @swimmers_by_id = GogglesDb::Swimmer.where(id: swimmer_ids).index_by(&:id)
      @teams_by_id = GogglesDb::Team.includes(:city).where(id: team_ids).index_by(&:id)

      # Load phase 2 and phase 3 data for team/badge lookup by key
      phase2_path = source_resolver.default_phase_path_for(source_path, 2)
      phase3_path = source_resolver.default_phase_path_for(source_path, 3)
      @phase2_data = JSON.parse(File.read(phase2_path)) if File.exist?(phase2_path)
      @phase3_data = JSON.parse(File.read(phase3_path)) if File.exist?(phase3_path)

      # Build team lookup by key (for unmatched teams)
      if @phase2_data
        teams = @phase2_data.dig('data', 'teams') || []
        @teams_by_key = teams.index_by { |t| t['key'] }
      end

      # Build badge/team key mapping: swimmer_key => team_key
      # Also index by partial key (without gender) for flexible lookup
      if @phase3_data
        badges = @phase3_data.dig('data', 'badges') || []
        @team_key_by_swimmer_key = badges.each_with_object({}) do |badge, hash|
          swimmer_key = badge['swimmer_key']
          team_key = badge['team_key']
          # Index by full key
          hash[swimmer_key] = team_key
          # Also index by partial key (gender stripped, team preserved)
          partial_key = DataFix::SwimmerKey.normalize_swimmer_key_for_lookup(swimmer_key)
          next unless partial_key

          # Store both with and without leading pipe for flexible lookup
          hash[partial_key] = team_key
          hash[partial_key.sub(/^\|/, '')] = team_key # Without leading pipe
        end

        swimmers = @phase3_data.dig('data', 'swimmers') || []
        @swimmers_by_key = swimmers.index_by { |s| s['key'] }
      end

      # Eager-load laps for ALL individual results in this source file
      @laps_by_parent_key = staging[:laps].group_by(&:parent_import_key)

      # All relay results for display (relay swimmers need all parent keys)
      @all_relay_results = staging[:mrrs]

      # Eager-load relay teams (add to existing team query)
      relay_team_ids = @all_relay_results.filter_map(&:team_id).uniq
      additional_teams = GogglesDb::Team.includes(:city).where(id: relay_team_ids - team_ids).index_by(&:id)
      @teams_by_id.merge!(additional_teams)

      # Eager-load relay swimmers and laps for ALL relay results in this source file
      @relay_swimmers_by_parent_key = staging[:relay_swimmers].group_by(&:parent_import_key)
      @relay_laps_by_parent_key = staging[:relay_laps].group_by(&:parent_import_key)

      # Build swimmer lookup for relay swimmers (add to existing swimmer query if needed)
      relay_swimmer_ids = @relay_swimmers_by_parent_key.values.flatten.filter_map(&:swimmer_id).uniq
      additional_swimmers = GogglesDb::Swimmer.where(id: relay_swimmer_ids - swimmer_ids).index_by(&:id)
      @swimmers_by_id.merge!(additional_swimmers)

      # Build relay swimmer name lookup from source data for unmatched swimmers
      # Maps: {mrr_import_key => {relay_order => {name, key}}}
      relay_import_keys = @all_relay_results.to_set(&:import_key)
      @relay_swimmer_names = DataFix::RelayNamesBuilder.new(source_resolver).build_from_source(source_path, relay_import_keys)
    end

    # Toggle correction or purge mode for Phase 5 individual-result reconciliation. Either way the block is refreshed
    # from the current discovery (switches and operator choices kept, see DataFix::OverwriteMetadata.refresh_phase5!),
    # so the stored block always holds a valid snapshot, and only that block of the file is written, under the build
    # lease (a build taking it first: alert, nothing written); then the ranks are checked again (RERANK_ACTIONS).
    def toggle_individual_result_overwrite
      file_path = @file_path
      source_path = @source_path
      phase5_path = source_resolver.default_phase_path_for(source_path, 5)
      phase1_path = source_resolver.default_phase_path_for(source_path, 1)
      unless File.exist?(phase5_path) && File.exist?(phase1_path)
        redirect_to(review_results_path(file_path: source_path, phase5_v2: 1),
                    alert: I18n.t('data_import.data_fix.individual_result_overwrite_phases_missing')) && return
      end

      enabled = ActiveModel::Type::Boolean.new.cast(params[:enabled])
      mode = params[:mode].presence || 'correction'
      unless %w[correction purge].include?(mode)
        redirect_to(review_results_path(file_path: source_path, phase5_v2: 1),
                    alert: I18n.t('data_import.data_fix.individual_result_overwrite_invalid_mode')) && return
      end

      key = mode == 'purge' ? 'purge_enabled' : 'correction_enabled'
      overwrite = pipeline.hold_lease! do
        DataFix::OverwriteMetadata.refresh_phase5!(pipeline, skip_result_free: false, key: overwrite_key) { |block| block.merge(key => enabled) }
      end
      count = Array(overwrite.dig('snapshot', 'candidates')).size
      notice = I18n.t("data_import.data_fix.#{relay_overwrite? ? 'relay' : 'individual'}_result_#{mode}_#{enabled ? 'enabled' : 'disabled'}", count:)
      redirect_to(review_results_path(file_path: source_path, phase5_v2: 1), notice: notice)
    rescue DataFix::Pipeline::LeaseBusyError
      redirect_to(review_results_path(file_path: file_path, phase5_v2: 1), alert: I18n.t('data_fix.pipeline.lease_busy'))
    rescue JSON::ParserError, ArgumentError => e
      redirect_to(review_results_path(file_path: file_path, phase5_v2: 1), alert: "Invalid Phase 5 metadata: #{e.message}")
    end

    def update_individual_result_overwrite_candidate
      action = params[:candidate_action].presence
      action ||= ActiveModel::Type::Boolean.new.cast(params[:selected]) ? 'correct' : 'keep'
      snapshot = update_overwrite_snapshot! do |stored|
        overwrite_reconciler.update_action(snapshot: stored, candidate_id: params[:candidate_id], action:)
      end
      return if performed?

      candidate = snapshot['candidates'].find { |entry| entry['id'].to_i == params[:candidate_id].to_i }
      render json: DataFix::OverwriteMetadata.overwrite_counts(snapshot).merge(success: true, candidate_id: params[:candidate_id].to_i,
                                                                               action: candidate['action'],
                                                                               merge: candidate['merge'])
    end

    def update_individual_result_merge_candidate
      snapshot = update_overwrite_snapshot! do |stored|
        overwrite_reconciler.update_merge_selection(snapshot: stored, candidate_id: params[:candidate_id], merge: params[:merge])
      end
      return if performed?

      candidate = snapshot['candidates'].find { |entry| entry['id'].to_i == params[:candidate_id].to_i }
      render json: DataFix::OverwriteMetadata.overwrite_counts(snapshot).merge(
        success: true,
        candidate_id: params[:candidate_id].to_i,
        merge: candidate['merge']
      )
    end

    def bulk_update_individual_result_overwrite
      changes = nil
      snapshot = update_overwrite_snapshot! do |stored|
        updated, changes = overwrite_reconciler.apply_bulk_operation(snapshot: stored, operation: params[:operation])
        updated
      end
      return if performed?

      render json: DataFix::OverwriteMetadata.overwrite_counts(snapshot).merge(success: true, changes:)
    end

    # AJAX endpoint: verify if a result already exists in the DB (duplicate detection).
    # For individual results, uses 4-tier classification (perfect/partial/team_mismatch/other_events).
    # If a perfect match is found, auto-fixes the import row immediately.
    # Returns JSON with match info and swimmer's other badges in the season.
    def verify_result
      import_key = params[:import_key]
      result_type = params[:result_type] || 'individual' # 'individual' or 'relay'

      checker = Import::Verification::ResultDuplicateChecker.new

      if result_type == 'relay'
        data_import_row = scoped_import_row(GogglesDb::DataImportMeetingRelayResult, import_key)
        unless data_import_row
          render json: { error: 'Result not found' }, status: :not_found
          return
        end

        result = checker.check_relay(
          meeting_program_id: data_import_row.meeting_program_id,
          team_id: data_import_row.team_id,
          timing: { minutes: data_import_row.minutes, seconds: data_import_row.seconds,
                    hundredths: data_import_row.hundredths }
        )
      else
        data_import_row = scoped_import_row(GogglesDb::DataImportMeetingIndividualResult, import_key)
        unless data_import_row
          render json: { error: 'Result not found' }, status: :not_found
          return
        end

        merge_source = DataFix::OverwriteMetadata.merge_target_for(data_import_row)
        source_path = data_import_row.phase_file_path
        season_id = source_resolver.detect_season_from_pathname(source_path)&.id if source_path.present?
        if merge_source
          result = DataFix::ResultVerifier.new(source_path:, season_id:, checker:)
                                          .verify_row(data_import_row, merge_target: true)
          result[:merge_target] = true
          result[:merge_source_mir_id] = merge_source['id']
          result[:merge_message] = I18n.t('data_import.data_fix.merge_target_no_autofix', mir_id: merge_source['id'])
        else
          # Auto-fix: if exactly 1 perfect match found, apply it immediately (DataFix::ResultVerifier)
          result = DataFix::ResultVerifier.new(source_path:, season_id:, checker:)
                                          .verify_row(data_import_row, merge_target: false)
          # (a new binding: the ranks of its source are checked again, #rerank_programs!)
          @edited_source_path = source_path if result[:auto_fixed]
        end
      end

      render json: result
    end

    # POST data_fix/verify_all_results?file_path= ("Verify all" of Step 5, phase 12): matches every unmatched staged
    # individual result having exactly one perfect duplicate in the DB (DataFix::ResultVerifier, also run after each
    # Phase 5 populate; never touches a merge target, never commits), then reopens Step 5 with its filters and the
    # counts (fixed, partial = possible duplicates left to review, none). The program cards are rendered again.
    def verify_all_results
      message = I18n.t('data_fix.verify_all.progress')
      progress_sink.call(message, 0, 1) # (at once: the season lookup comes first)
      outcome = DataFix::ResultVerifier.new(source_path: @source_path, season_id: pipeline.season&.id)
                                       .verify_all!(progress: progress_sink, message:)
      kept = params.slice(:filter_issues, :filter_new, :filter_unmatched, :page).permit!.to_h
      back = review_results_path(kept.merge(file_path: @source_path, phase5_v2: 1))
      return redirect_to(back, flash: { error: I18n.t('data_fix.verify_all.failed', error: outcome['error']) }) if outcome['error'].present?

      checked = outcome['checked'].to_i
      fixed = outcome['verified'].to_i
      partial = Array(outcome['partial']).size
      redirect_to(back, notice: I18n.t('data_fix.verify_all.done', checked:, fixed:, partial:, none: [checked - fixed - partial, 0].max))
    end

    # Binds a staged result to the existing DB row the operator recognized as the same result ("Fix with this" of the
    # Step 5 verification panel). The staged row takes the ids of the existing row only (those of the auto-verify,
    # DataFix::ResultVerifier, or RELAY_BOUND_IDS): rank, timing, flags and points stay the source's, so the commit updates
    # the existing row with them (the source is the truth, the ranks are Phase 5's, see #rerank_programs!).
    # The existing row must belong to the staged row's own program (its program id, or its program key when it has
    # none): an individual result of another program is the overwrite reconciler's, a relay of another program is
    # refused (binding it would make the commit fail on the program mismatch; relays filed under the wrong category
    # have no reconciler yet). params[:mode] ('overwrite' | 'keep_timing', still sent by the verification panel) is
    # echoed back and no longer changes what is copied.
    def confirm_result_duplicate
      import_key = params[:import_key]
      existing_id = params[:existing_id].to_i
      relay = params[:result_type] == 'relay'
      mode = params[:mode] || 'overwrite'
      unless existing_id.positive? && import_key.present?
        render json: { error: 'Missing required params' }, status: :unprocessable_content
        return
      end

      data_import_row = scoped_import_row(relay ? GogglesDb::DataImportMeetingRelayResult : GogglesDb::DataImportMeetingIndividualResult, import_key)
      @edited_source_path = data_import_row&.phase_file_path
      # (no set_source_path here: the source is the one of the staged row, which the lease guard could not know yet)
      @source_path = @edited_source_path if @edited_source_path.present?
      return render(json: { error: I18n.t('pipeline_automation.review.edit_refused') }, status: :conflict) if source_leased?

      refusal = duplicate_binding_refusal(data_import_row, relay:)
      return render(json: { error: refusal }, status: :unprocessable_content) if refusal

      existing = (relay ? GogglesDb::MeetingRelayResult : GogglesDb::MeetingIndividualResult).find_by(id: existing_id)
      return render(json: { error: 'Record not found' }, status: :not_found) unless data_import_row && existing

      if wrong_program?(data_import_row, existing)
        key = relay ? 'relay_duplicate_wrong_program_rejected' : 'duplicate_wrong_program_rejected'
        return render(json: { error: I18n.t("data_import.data_fix.#{key}") }, status: :unprocessable_content)
      end

      bound_ids = relay ? RELAY_BOUND_IDS : DataFix::ResultVerifier::AUTO_FIX_COLUMNS
      data_import_row.update!(bound_ids.index_with { |column| existing.public_send(column) }
                                       .merge((relay ? :meeting_relay_result_id : :meeting_individual_result_id) => existing.id))
      render json: { success: true, import_key: import_key, existing_id: existing_id, mode: mode }
    rescue ActiveRecord::RecordInvalid => e
      render json: { error: e.message }, status: :unprocessable_content
    end

    private

    # (after_action of RERANK_ACTIONS) The rank step of Phase 5 on the source the action changed, once it succeeded
    # (BaseController#edit_succeeded?): @edited_source_path for the endpoints taking the row or the Phase 5 file
    # (set by #verify_result only when it bound a row), else the source of the request.
    def rerank_programs!
      source_path = @edited_source_path.presence || @source_path
      return if source_path.blank? || !edit_succeeded?

      lease_pipeline = if source_path == @source_path
                         pipeline
                       else
                         DataFix::Pipeline.for(source_path, progress: Import::Progress::Null.new, user_id: current_user&.id, source_resolver:)
                       end
      refresh_program_ranks!(lease_pipeline)
    end

    # The refusal message of a duplicate confirmation on the staged +data_import_row+ before any lookup (nil when
    # allowed): an individual row that an active overwrite candidate merges into belongs to the reconciliation.
    def duplicate_binding_refusal(data_import_row, relay:)
      return nil if relay

      merge_source = DataFix::OverwriteMetadata.merge_target_for(data_import_row)
      merge_source ? I18n.t('data_import.data_fix.merge_target_no_manual_fix', mir_id: merge_source['id']) : nil
    end

    # True when the existing result is not in the program of the staged +row+: by program id, or by program key for a
    # row without one.
    def wrong_program?(row, existing)
      return existing.meeting_program_id.to_i != row.meeting_program_id.to_i if row.meeting_program_id.to_i.positive?

      row.meeting_program_key.present? && meeting_program_key_for_model(existing.meeting_program) != row.meeting_program_key.to_s
    end

    # Step 5 overwrite block (BaseController#review_overwrite_block); while another build holds the lease nothing is
    # written and the block refreshed in memory is rendered.
    # (+key+: the relay block of '_meta' with DataFix::OverwriteMetadata::RELAY_META_KEY)
    def step5_overwrite_metadata(raw, meeting_id:, import_rows:, key: DataFix::OverwriteMetadata::META_KEY)
      review_overwrite_block(raw, key:) || DataFix::OverwriteMetadata.refresh_overwrite(overwrite: raw, meeting_id:, import_rows:, key:)
    end

    # The "Stored relays to correct" section of Step 5 (@relay_overwrite_*): the switches, the candidates (stored
    # relays no imported relay binds) and the counts of the relay block.
    def load_relay_overwrite_section(relay_meta)
      snapshot = relay_meta['snapshot'].is_a?(Hash) ? relay_meta['snapshot'] : {}
      @relay_overwrite_correction_enabled = DataFix::OverwriteMetadata.correction_enabled?(relay_meta)
      @relay_overwrite_purge_enabled = DataFix::OverwriteMetadata.purge_enabled?(relay_meta)
      @relay_overwrite_candidates = Array(snapshot['candidates'])
      @relay_overwrite_counts = DataFix::OverwriteMetadata.overwrite_counts(snapshot)
      @relay_overwrite_review_candidates = @relay_overwrite_candidates.select do |candidate|
        candidate['review_required'] == true || candidate['target_state'] == 'target_conflict'
      end
    end

    # True when the overwrite endpoints work on the relay block (params[:kind] = 'relay'), else on the individual one.
    def relay_overwrite? = params[:kind].to_s == 'relay'

    # The block of the Phase 5 '_meta' and the reconciler the overwrite endpoints work on (see #relay_overwrite?).
    def overwrite_key = relay_overwrite? ? DataFix::OverwriteMetadata::RELAY_META_KEY : DataFix::OverwriteMetadata::META_KEY
    def overwrite_reconciler = DataFix::OverwriteMetadata.reconciler_for(overwrite_key)

    # The JSON overwrite endpoints (individual results, or relays with kind=relay): under the build lease of the source,
    # reads the stored block (normalized), lets the
    # block return the updated snapshot and stores only that block (DataFix::OverwriteMetadata.store_overwrite!: the
    # file is re-read right before the write). Returns the snapshot, or renders the JSON error and returns nil
    # (422: no or a malformed block, a refused change; 409: a build holds the lease).
    def update_overwrite_snapshot!
      phase5_path = DataFix::OverwriteMetadata.overwrite_phase5_path_for(params[:file_path])
      @edited_source_path = edited_source_for(phase5_path)
      lease_pipeline = DataFix::Pipeline.for(@edited_source_path, progress: Import::Progress::Null.new, user_id: current_user&.id,
                                                                  source_resolver:)
      lease_pipeline.hold_lease! do
        _payload, overwrite = DataFix::OverwriteMetadata.read_overwrite_metadata!(phase5_path, key: overwrite_key)
        snapshot = yield(overwrite['snapshot'])
        DataFix::OverwriteMetadata.store_overwrite!(phase5_path, overwrite.merge('snapshot' => snapshot), key: overwrite_key)
        snapshot
      end
    rescue DataFix::Pipeline::LeaseBusyError
      render(json: { success: false, error: I18n.t('data_fix.pipeline.lease_busy') }, status: :conflict) && nil
    rescue ArgumentError => e
      render(json: { success: false, error: e.message }, status: :unprocessable_content) && nil
    rescue JSON::ParserError => e
      render(json: { success: false, error: "Invalid Phase 5 metadata: #{e.message}" }, status: :unprocessable_content) && nil
    end

    def scoped_import_row(model_class, import_key)
      scope = model_class.where(import_key:)
      if params[:file_path].present?
        source_path = source_resolver.resolve_working_source_path(params[:file_path])
        scope = scope.where(phase_file_path: source_path)
      end
      scope.first
    end

    def meeting_program_key_for_model(program)
      event = program&.meeting_event
      [
        event&.meeting_session&.session_order,
        event&.event_type&.code,
        program&.category_type&.code,
        program&.gender_type&.code
      ].compact.join('-')
    end

    def program_key_for(program)
      "#{program['session_order']}-#{program['event_code']}-#{program['category_code']}-#{program['gender_code']}"
    end

    # Next/previous issue across the Phase 5 pages (Phase5::Paginator splits them by row count): the issue programs
    # per page, then the nearest page holding one, opened on its first / last issue card.
    def results_issue_nav(all_programs, staging)
      counts = if @total_pages.to_i > 1
                 (1..@total_pages).map do |page|
                   Phase5::Paginator.paginate(all_programs, page, staging).first.count { |program| @issue_program_keys.include?(program_key_for(program)) }
                 end
               else
                 [@phase5_programs.count { |program| @issue_program_keys.include?(program_key_for(program)) }]
               end
      DataFix::IssueNav.for_pages(counts, page: @current_page) do |page, edge|
        review_results_path(request.query_parameters.merge(file_path: @file_path, phase5_v2: 1, page:, anchor: "issue-#{edge}"))
      end
    end

    # Source path of a Phase 5 file (for the edit marker of the JSON overwrite endpoints).
    def edited_source_for(phase5_path)
      phase5_path.to_s.sub(/-phase5\.json\z/, '.json')
    end
  end
end

# frozen_string_literal: true

require 'bigdecimal'

module Import
  module Committers
    #
    # = Main
    #
    # Commits all entities from phase files (1-4) and data_import tables (phase 5)
    # to the production database in correct dependency order.
    #
    # == Usage:
    #   committer = Import::Committers::Main.new(
    #     phase1_path: '/path/to/phase1.json',
    #     phase2_path: '/path/to/phase2.json',
    #     phase3_path: '/path/to/phase3.json',
    #     phase4_path: '/path/to/phase4.json',
    #     source_path: '/path/to/source.json'
    #   )
    #   committer.commit_all
    #
    # @author Steve A.
    #
    class Main # rubocop:disable Metrics/ClassLength
      BOOLEAN_TYPE = ActiveModel::Type::Boolean.new

      attr_reader :phase1_path, :phase2_path, :phase3_path, :phase4_path, :phase5_path, :source_path,
                  :phase1_data, :phase2_data, :phase3_data, :phase4_data, :phase5_data,
                  :sql_log, :stats, :logger, :categories_cache

      def initialize(phase1_path:, phase2_path:, phase3_path:, phase4_path:, phase5_path:, source_path:, log_path: nil,
                     categories_cache: nil, progress: Import::Progress.default)
        @phase1_path = phase1_path
        @progress = progress || Import::Progress::Null.new
        @phase2_path = phase2_path
        @phase3_path = phase3_path
        @phase4_path = phase4_path
        @phase5_path = phase5_path
        @source_path = source_path
        @categories_cache = categories_cache
        @sql_log = []
        @stats = {
          cities_created: 0, cities_updated: 0,
          pools_created: 0, pools_updated: 0,
          meetings_created: 0, meetings_updated: 0,
          calendars_created: 0, calendars_updated: 0,
          sessions_created: 0, sessions_updated: 0,
          teams_created: 0, teams_updated: 0,
          affiliations_created: 0, affiliations_updated: 0,
          swimmers_created: 0, swimmers_updated: 0,
          badges_created: 0, badges_updated: 0, badge_categories_updated: 0,
          events_created: 0, events_updated: 0,
          programs_created: 0, programs_updated: 0,
          mirs_created: 0, mirs_updated: 0, mirs_deleted: 0, mirs_merged: 0, mirs_reassigned: 0,
          laps_created: 0, laps_updated: 0, laps_deleted: 0, laps_merged: 0, laps_reassigned: 0,
          mrrs_created: 0, mrrs_updated: 0,
          mrss_created: 0, mrss_updated: 0,
          relay_laps_created: 0, relay_laps_updated: 0,
          team_scores_created: 0, team_scores_updated: 0, team_scores_skipped: 0,
          team_links_auto_fixed: 0,
          affiliation_links_auto_fixed: 0,
          # Badge team changes (DataFix::BadgeTeamChange): old badges moved to the import's team in place, new badges
          # created next to an old one on another team, imported results whose team changed (bound or corrected in
          # place), results of this meeting moved with their badge (absent from the source), laps realigned to the
          # new team of their result (bound and moved results; corrected ones count in laps_reassigned)
          badges_team_moved: 0, badge_team_change_creates: 0,
          mirs_team_changed: 0, mirs_team_swept: 0, laps_team_realigned: 0,
          errors: []
        }
        # Initialize logger
        @log_path = log_path || source_path.to_s.gsub('.json', '.log')
        @logger = Import::PhaseCommitLogger.new(log_path: @log_path)
        @transaction_rolled_back = false
        @top_level_error = nil

        # Session order → meeting_session_id mapping (populated in Phase 1, used in Phase 4)
        @session_id_by_order = {}
        # Event key → meeting_event_id mapping (populated in Phase 4, used in Phase 5)
        @event_id_by_key = {}
        # Program key → meeting_program_id mapping (populated in Phase 5, used by merge)
        @program_id_by_key = {}
        # DataImport MIR import_key → committed MIR ID / program ID mapping (populated in Phase 5, used by merge)
        @mir_id_by_import_key = {}
        @mir_program_id_by_import_key = {}
        # Overwrite deletion/merge plan populated by prepare_overwrite_deletions!
        @overwrite_deletion_ids = []
        @overwrite_merge_targets = {}
        @overwrite_reassign_targets = {}
        @overwrite_reassign_by_import_key = {}
        # Badge team change plan ("swimmer_key|team_key" => detection) populated by prepare_badge_team_changes!, and
        # the badges moved by Phase 3 ([{ 'key', 'badge_id', 'from_team_id' }], swept by sweep_moved_badge_results!)
        @badge_team_changes = {}
        @moved_badges = []
        # Meeting and season IDs (populated in Phase 1, passed to child committers)
        @meeting = nil
        @season_id = nil
        # Categories cache (populated after season is known, passed to Badge committer)
        @categories_cache = nil
      end
      # -----------------------------------------------------------------------

      # Main entry point: commits all entities in dependency order within a transaction
      #
      # == Params:
      # - before_commit: optional callable invoked INSIDE the transaction, after the error check, with the final
      #   SQL text (the log plus its closing 'COMMIT;', i.e. #sql_log_content after a successful run). The Phase 6
      #   controller registers the SQL script there (Outbox::Writer): when it raises, the local commit is rolled
      #   back, so no committed change exists without its script.
      def commit_all(before_commit: nil)
        load_phase_files!
        broadcast_progress('Loading phase files', 0, 6)

        # Add SQL transaction wrapper
        meeting_name = phase1_data&.dig('data', 'name') || 'Unknown Meeting'
        meeting_date = phase1_data&.dig('data', 'header_date') || Time.current.to_date
        @sql_log << "-- #{meeting_name}"
        @sql_log << "-- #{meeting_date}\r\n"
        @sql_log << 'SET SQL_MODE = "NO_AUTO_VALUE_ON_ZERO";'
        @sql_log << 'SET AUTOCOMMIT = 0;'
        @sql_log << 'START TRANSACTION;'
        @sql_log << "--\r\n"

        # Reset outcome flags for this run
        @transaction_rolled_back = false
        @top_level_error = nil

        begin
          ActiveRecord::Base.transaction do
            prepare_overwrite_deletions!
            prepare_badge_team_changes!
            broadcast_progress('Committing Phase 1', 1, 6)
            commit_phase1_entities  # Meeting, Sessions, Pools, Cities

            broadcast_progress('Committing Phase 2', 2, 6)
            commit_phase2_entities  # Teams, TeamAffiliations

            broadcast_progress('Committing Phase 3', 3, 6)
            commit_phase3_entities  # Swimmers, Badges

            broadcast_progress('Committing Phase 4', 4, 6)
            commit_phase4_entities  # MeetingEvents

            delete_overwrite_candidates!
            broadcast_progress('Committing Phase 5', 5, 6)
            commit_phase5_entities  # MeetingPrograms, MIRs, Laps (from DB tables)

            broadcast_progress('Merging overwrite candidates', 5, 6)
            merge_overwrite_candidates! # Move laps from wrong source MIRs to imported targets
            sweep_moved_badge_results! # Results of this meeting left on the old team of a moved badge
            commit_team_scores # Overall team ranking from Phase 2 (no-op without 'team_scores')
            mark_results_acquired! # Flag the meeting as having results (no-op for result-free commits)

            # CRITICAL: Check for any errors collected during commit phases.
            # If any errors occurred, raise an exception to trigger transaction rollback.
            # This ensures ALL changes are rolled back when ANY error occurs, maintaining
            # DB consistency for the final SQL script that will run on the target server.
            # NOTE: We use RuntimeError (not ActiveRecord::Rollback) because Rollback is
            # silently swallowed by Rails and won't propagate to our rescue block.
            if @stats[:errors].any?
              error_summary = @stats[:errors].first(5).join('; ')
              error_summary += " (and #{@stats[:errors].size - 5} more)" if @stats[:errors].size > 5
              raise "Commit halted due to #{@stats[:errors].size} error(s): #{error_summary}"
            end

            before_commit&.call((@sql_log + ["\r\n--\r\n", 'COMMIT;']).join("\n"))
          end

          # Close SQL transaction with COMMIT
          @sql_log << "\r\n--\r\n"
          @sql_log << 'COMMIT;'
        rescue StandardError => e
          # Mark transaction as rolled back in SQL log, record error for logging, and re-raise
          @sql_log << "\r\n--\r\n"
          @sql_log << 'ROLLBACK;'
          @transaction_rolled_back = true
          @top_level_error = e.message
          @stats[:errors] << e.message
          @logger.log_error(message: e.message)
          raise
        ensure
          # Always write log file so Phase 6 report can reference it
          broadcast_progress('Writing log file', 6, 6)
          @logger.write_log_file(
            stats: @stats,
            rolled_back: @transaction_rolled_back,
            top_level_error: @top_level_error
          )
        end

        stats
      end
      # -----------------------------------------------------------------------

      # Returns the SQL log as a formatted string
      def sql_log_content
        sql_log.join("\n")
      end

      # ID of the committed (or being committed) Meeting, once Phase 1 ran; nil before.
      def meeting_id
        @meeting&.id
      end

      # True once #commit_all committed its local transaction (even when something failed afterwards).
      def committed?
        !@transaction_rolled_back && @sql_log.last == 'COMMIT;'
      end
      # -----------------------------------------------------------------------

      private

      # Load all phase JSON files
      def load_phase_files!
        @phase1_data = JSON.parse(File.read(phase1_path)) if File.exist?(phase1_path)
        @phase2_data = JSON.parse(File.read(phase2_path)) if File.exist?(phase2_path)
        @phase3_data = JSON.parse(File.read(phase3_path)) if File.exist?(phase3_path)
        @phase4_data = JSON.parse(File.read(phase4_path)) if File.exist?(phase4_path)
        @phase5_data = JSON.parse(File.read(phase5_path)) if File.exist?(phase5_path)

        Rails.logger.info('[Main] Loaded phase files (including phase5 with programs)')
      end
      # -----------------------------------------------------------------------

      # Phase 1: Cities, SwimmingPools, Meetings, MeetingSessions
      # Dependency order: City → SwimmingPool → Meeting → MeetingSession
      def commit_phase1_entities
        raise StandardError, 'Null phase 1 data object!' if phase1_data.blank?

        Rails.logger.info('[Main] Committing Phase 1: Meeting, SwimmingPools, Cities & Sessions')
        # Meeting data is directly under 'data', not 'data.meeting'
        meeting_data = phase1_data['data'] || {}

        sessions_data = Array(meeting_data.delete('meeting_session')).map.with_index do |session_hash, index|
          normalize_session_attributes(session_hash, meeting_data['id'], index: index)
        end

        # Commit meeting (returns resulting meeting_id or raises an error)
        meeting_id = meeting_committer.commit(meeting_data)
        @meeting = GogglesDb::Meeting.find(meeting_id)
        @season_id = @meeting.season_id # Link to the actual season ID from the committed meeting

        # Initialize categories cache for efficient category lookups
        @categories_cache ||= PdfResults::CategoriesCache.cached_for(@meeting.season)

        calendar_committer.commit(meeting_data.merge('meeting_id' => @meeting.id))

        # Update sessions with the resulting meeting id so they can be persisted
        sessions_data.each_with_index do |session_hash, index|
          session_hash['meeting_id'] = @meeting.id
          session_hash['session_order'] ||= index + 1
          # Commit bindings for sessions and capture IDs for Phase 4 lookup
          session_id = commit_bindings_for_meeting_session(session_hash) # TODO: move this into MeetingSession committer, passing also SwimmingPool committer in init
          session_order = session_hash['session_order']
          @session_id_by_order[session_order] = session_id if session_id && session_order
        end
      end
      # -----------------------------------------------------------------------

      # Commit bindings for MeetingSession (SwimmingPool, City)
      # Pool/city are optional on MeetingSession: blank nested hashes are skipped.
      def commit_bindings_for_meeting_session(session_hash)
        meeting_id = session_hash['meeting_id'] || @meeting.id
        raise StandardError, 'Null meeting_id in meeting session hash!' if meeting_id.to_i.zero?

        pool_hash = session_hash['swimming_pool']
        swimming_pool_id = nil

        if pool_hash.present?
          # Commit nested city first (if new)
          city_hash = pool_hash['city']
          city_id = city_committer.commit(city_hash) if city_hash.present?
          pool_hash = pool_hash.merge('city_id' => city_id) if city_id
          swimming_pool_id = swimming_pool_committer.commit(pool_hash)
        end

        normalized_session = session_hash.merge('swimming_pool_id' => swimming_pool_id)
        meeting_session_committer.commit(normalized_session)
      end
      # -----------------------------------------------------------------------

      # Phase 2: Teams, TeamAffiliations
      # Dependency order: Team → TeamAffiliation
      def commit_phase2_entities
        Rails.logger.info('[Main] Committing Phase 2: Teams & Affiliations')
        return unless phase2_data

        teams_data = Array(phase2_data.dig('data', 'teams'))
        affiliations_data = Array(phase2_data.dig('data', 'team_affiliations'))

        # Commit all teams first (Team committer handles ID mapping internally)
        total = teams_data.size
        teams_data.each_with_index do |team_hash, idx|
          team_committer.commit(team_hash)
          broadcast_progress('Committing Teams...', idx + 1, total)
        end
        broadcast_progress('Committing Teams done.', total, total)

        # Then commit affiliations (TeamAffiliation committer handles ID mapping internally)
        affiliations_total = affiliations_data.size
        affiliations_data.each_with_index do |affiliation_hash, idx|
          team_affiliation_committer.commit(affiliation_hash)
          broadcast_progress('Committing Team Affiliations...', idx + 1, affiliations_total)
        end
        broadcast_progress('Committing Team Affiliations done.', affiliations_total, affiliations_total)
      end
      # -----------------------------------------------------------------------

      # Keep phase2 team hashes consistent with canonical affiliation IDs found in DB.
      # When an affiliation already points to an existing row, DB links are authoritative,
      # but explicit manual review intent has priority:
      # if a team hash has team_id=nil (new team), keep it and clear stale affiliation links.
      def hydrate_phase2_team_links_from_affiliations!(teams_data, affiliations_data)
        teams_by_key = teams_data.index_by { |team| team['key'] }

        affiliations_data.each do |affiliation_hash|
          team_key = affiliation_hash['team_key']
          next if team_key.blank?

          team_hash = teams_by_key[team_key]
          manual_new_team = team_hash&.key?('team_id') && team_hash['team_id'].blank?

          if manual_new_team
            if affiliation_hash['team_affiliation_id'].to_i.positive?
              affiliation_hash['team_affiliation_id'] = nil
              stats[:affiliation_links_auto_fixed] += 1
            end

            if affiliation_hash['team_id'].to_i.positive?
              affiliation_hash['team_id'] = nil
              stats[:affiliation_links_auto_fixed] += 1
            end
            next
          end

          canonical_id = affiliation_hash['team_affiliation_id'].to_i
          next unless canonical_id.positive?

          canonical_row = GogglesDb::TeamAffiliation.find_by(id: canonical_id)
          next unless canonical_row

          if canonical_row.team_id.to_i.positive? && GogglesDb::Team.exists?(id: canonical_row.team_id)
            if team_hash && team_hash['team_id'].to_i != canonical_row.team_id
              team_hash['team_id'] = canonical_row.team_id
              stats[:team_links_auto_fixed] += 1
            end

            if affiliation_hash['team_id'].to_i != canonical_row.team_id
              affiliation_hash['team_id'] = canonical_row.team_id
              stats[:affiliation_links_auto_fixed] += 1
            end
          end

          if canonical_row.season_id.to_i.positive? && affiliation_hash['season_id'].to_i != canonical_row.season_id
            affiliation_hash['season_id'] = canonical_row.season_id
            stats[:affiliation_links_auto_fixed] += 1
          end
        end
      end
      # -----------------------------------------------------------------------

      # Phase 3: Swimmers, Badges
      # Dependency order: Swimmer → Badge (requires Swimmer + Team + Season + Category)
      def commit_phase3_entities
        Rails.logger.info('[Main] Committing Phase 3: Swimmers & Badges')
        return unless phase3_data

        swimmers_data = Array(phase3_data.dig('data', 'swimmers'))
        badges_data = Array(phase3_data.dig('data', 'badges'))

        # Commit all swimmers first (Swimmer committer handles ID mapping internally)
        total = swimmers_data.size
        swimmers_data.each_with_index do |swimmer_hash, idx|
          swimmer_committer.commit(swimmer_hash)
          broadcast_progress('Committing Swimmers...', idx + 1, total)
        end
        broadcast_progress('Committing Swimmers done.', total, total)

        # Then commit badges (Badge committer handles ID mapping internally)
        badges_total = badges_data.size
        badges_data.each_with_index do |badge_hash, idx|
          commit_badge_entry(badge_hash)
          broadcast_progress('Committing Badges...', idx + 1, badges_total)
        end
        broadcast_progress('Committing Badges done.', badges_total, badges_total)
      end
      # -----------------------------------------------------------------------

      # One phase3 badge entry: the old badge of a badge team change moved in place when the effective action of its
      # detection is 'move' (Badge#move_team!), else the usual commit (a 'create' of a detected team change is
      # counted and noted in the SQL log).
      def commit_badge_entry(badge_hash)
        key = DataFix::BadgeTeamChange.key_for(badge_hash)
        detection = @badge_team_changes[key]
        if detection && detection['action'] == 'move'
          # (a repeated entry of the same key reuses the badge already moved)
          moved = @moved_badges.find { |move| move['key'] == key }
          return moved['badge_id'] if moved

          badge_id = badge_committer.move_team!(badge_hash, detection:, meeting_id: @meeting.id, phase_file_path: source_path)
          @moved_badges << { 'key' => key, 'badge_id' => badge_id, 'from_team_id' => detection['from_team_id'].to_i }
          return badge_id
        end

        log_badge_team_change_create!(detection) if detection
        badge_committer.commit(badge_hash)
      end

      def log_badge_team_change_create!(detection)
        @stats[:badge_team_change_creates] += 1
        old_badge = if detection['from_badge_id']
                      "next to badge #{detection['from_badge_id']} on team #{detection['from_team_id']}"
                    else
                      "next to badges #{Array(detection['candidate_badge_ids']).join(', ')}"
                    end
        reasons = Array(detection['blockers']).presence&.join(', ') || (detection['resolved'] ? 'operator choice' : 'default')
        line = "-- Badge team change (create): new badge of swimmer #{detection['swimmer_id']} for team '#{detection['team_key']}' " \
               "(season #{detection['season_id']}) #{old_badge} (#{reasons})"
        @sql_log << line.gsub(/[\r\n]+/, ' ')
        @logger.log_operation(action: 'badge_team_change_create', details: line.delete_prefix('-- '))
      end
      # -----------------------------------------------------------------------

      # Phase 4: MeetingEvents
      # MeetingPrograms deferred to Phase 5 (created when committing results)
      def commit_phase4_entities
        Rails.logger.info('[Main] Committing Phase 4: Events')
        return unless phase4_data

        # Phase 4 data is structured as { "data": { "sessions": [ { "session_order": 1, "events": [...] }, ... ] } }
        sessions = Array(phase4_data.dig('data', 'sessions'))
        sessions.each_with_index do |session_hash, sess_idx|
          session_order = session_hash['session_order']
          meeting_session_id = @session_id_by_order[session_order]

          unless meeting_session_id
            Rails.logger.warn("[Main] No meeting_session_id found for session_order=#{session_order}")
            next
          end

          events = Array(session_hash['events'])
          session_total = events.size
          events.each_with_index do |event_hash, evt_idx|
            # Inject the resolved meeting_session_id into the event hash
            event_hash_with_session = event_hash.merge('meeting_session_id' => meeting_session_id)

            # Resolve event_type_id if missing (common for relay events)
            event_hash_with_session['event_type_id'] ||= resolve_event_type_id(event_hash)

            event_id = meeting_event_committer.commit(event_hash_with_session)

            # Store event_id for Phase 5 program creation
            # Use event's internal session_order (should match parent after proper editing)
            if event_id
              event_key = event_hash['key'] # e.g., "50SL", "4x50MI"
              event_session_order = event_hash['session_order'] || session_order
              lookup_key = "#{event_session_order}-#{event_key}"
              @event_id_by_key[lookup_key] = event_id
              Rails.logger.debug { "[Main] Phase4 stored: @event_id_by_key['#{lookup_key}'] = #{event_id}" }
            end

            broadcast_progress("Committing Events for session #{sess_idx + 1}", evt_idx + 1, session_total)
          end
          broadcast_progress("Committing Events for session #{sess_idx + 1} done.", session_total, session_total)
        end
      end
      # -----------------------------------------------------------------------

      # Overall team ranking: commits the Phase 2 'team_scores' (PDF-derived sources only) as
      # MeetingTeamScore rows for the committed meeting, last as in the legacy flow.
      # A score whose team (or affiliation) can't be resolved is skipped, counted and logged:
      # it never halts the commit.
      def commit_team_scores
        scores = Array(phase2_data&.dig('data', 'team_scores'))
        return if scores.empty? || @meeting.nil?

        Rails.logger.info("[Main] Committing #{scores.size} team scores")
        teams_by_key = Array(phase2_data.dig('data', 'teams')).index_by { |team| team['key'] }
        scores.each_with_index do |score_hash, idx|
          team_key = score_hash['team_key']
          team_hash = teams_by_key[team_key]
          # No Phase 2 entry (team removed in review) => orphan score: never resolve it through the
          # loose full-text fallback of the Team committer, which could pick an unrelated team.
          team_id = team_hash ? resolve_team_id(team_hash['team_id'], team_key) : nil
          team_affiliation_id = nil
          team_affiliation_id = resolve_team_affiliation_id_for_result(team_id:, team_key:, create_missing: true) if team_id.to_i.positive?

          if team_id.to_i.positive? && team_affiliation_id.to_i.positive?
            meeting_team_score_committer.commit(score_hash, meeting_id: @meeting.id, season_id: @season_id,
                                                            team_id:, team_affiliation_id:)
          else
            @stats[:team_scores_skipped] += 1
            @logger.log_operation(
              action: 'team_score_skipped',
              details: "rank #{score_hash['rank']}, team '#{team_key}': " \
                       "unresolved #{team_id.to_i.positive? ? 'team affiliation' : 'team'}"
            )
            Rails.logger.warn("[Main] Team score skipped (rank #{score_hash['rank']}, team_key=#{team_key}): unresolved team/affiliation")
          end
          broadcast_progress('Committing Team Scores...', idx + 1, scores.size)
        end
      end
      # -----------------------------------------------------------------------

      # Sets meetings.results_acquired once the committed meeting has at least one
      # individual or relay result, logging the UPDATE in the SQL script.
      # Structure-only (result-free) commits leave the flag untouched; meetings.manifest is never changed.
      def mark_results_acquired!
        return if @meeting.nil? || @meeting.results_acquired?
        return unless @meeting.meeting_individual_results.exists? || @meeting.meeting_relay_results.exists?

        changes = { 'results_acquired' => true }
        @meeting.update!(changes)
        @sql_log << SqlMaker.new(row: @meeting).log_update(changes)
        @stats[:meetings_updated] += 1
        @logger.log_success(entity_type: 'Meeting', entity_id: @meeting.id, action: 'updated (results_acquired)')
        Rails.logger.info("[Main] Meeting ID=#{@meeting.id} marked with results_acquired")
      end
      # -----------------------------------------------------------------------

      # Validate and delete stale individual results selected during Phase 5.
      def prepare_overwrite_deletions!
        raw_overwrite = phase5_data&.dig('_meta', 'individual_result_overwrite')
        overwrite = raw_overwrite.is_a?(Hash) ? DataFix::OverwriteMetadata.normalize_overwrite(raw_overwrite) : nil
        correction_enabled = DataFix::OverwriteMetadata.correction_enabled?(overwrite)
        purge_enabled = DataFix::OverwriteMetadata.purge_enabled?(overwrite)
        unless overwrite.is_a?(Hash) && (correction_enabled || purge_enabled)
          @overwrite_deletion_ids = []
          @overwrite_merge_targets = {}
          @overwrite_reassign_targets = {}
          @overwrite_reassign_by_import_key = {}
          return
        end

        import_rows = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path).to_a
        meeting_id = phase1_data&.dig('data', 'id') || phase1_data&.dig('data', 'meeting_id')
        plan = DataFix::IndividualResultOverwriteReconciler.commit_plan_for(
          meeting_id: meeting_id,
          import_rows: import_rows,
          snapshot: overwrite['snapshot'],
          correction_enabled: correction_enabled,
          purge_enabled: purge_enabled
        )
        @overwrite_deletion_ids = plan['delete_ids']
        @overwrite_merge_targets = plan['merge_targets']
        @overwrite_reassign_targets = plan['reassign_targets'] || {}
        @overwrite_reassign_by_import_key = @overwrite_reassign_targets.to_h do |source_id, target|
          [target['import_key'], target.merge('source_mir_id' => source_id)]
        end
      end

      # Badge team changes (DataFix::BadgeTeamChange) of the phase3 badge entries, detected on the DB inside the
      # commit transaction (Phase 1 meeting id, this source's staging rows): { "swimmer_key|team_key" => detection }.
      # Fails closed when a stored choice is stale, whatever its action (the facts changed, or a 'move' is no longer
      # movable): the operator decided on other facts, so the default never replaces the choice and the swimmer must be
      # reviewed again (Step 3). Runs before any committer is built (season unknown yet).
      def prepare_badge_team_changes!
        @badge_team_changes = {}
        @moved_badges = []
        return unless phase2_data && phase3_data

        phase1 = phase1_data&.dig('data') || {}
        phase3 = phase3_data['data'] || {}
        season_id = badge_team_change_season_id(phase1, phase3)
        return unless season_id

        detections = DataFix::BadgeTeamChange.from_phase_data(
          phase2_data: phase2_data['data'], phase3_data: phase3, season_id:,
          meeting_id: phase1['id'] || phase1['meeting_id'], source_path:
        )
        stale = detections.values.select { |detection| detection['choice_stale'] }
        if stale.any?
          listed = stale.first(5).map do |detection|
            "#{detection['swimmer_key']} ('#{detection.dig('choice', 'action')}', badge #{detection['from_badge_id'].inspect})"
          end
          raise StandardError, "Badge team change: #{stale.size} stored choice(s) are stale (review the swimmers in Step 3): #{listed.join(', ')}"
        end

        @badge_team_changes = detections
      end

      # The import season of the badge team changes: phase 3, else phase 1, else the season of the Phase 1 meeting.
      def badge_team_change_season_id(phase1, phase3)
        [phase3['season_id'], phase1['season_id']].map(&:to_i).find(&:positive?) ||
          (phase1['id'].to_i.positive? ? GogglesDb::Meeting.where(id: phase1['id'].to_i).pick(:season_id) : nil)
      end

      def delete_overwrite_candidates!
        return if @overwrite_deletion_ids.blank?

        ids = @overwrite_deletion_ids
        lap_scope = GogglesDb::Lap.where(meeting_individual_result_id: ids)
        lap_count = lap_scope.count
        lap_scope.delete_all
        mir_count = GogglesDb::MeetingIndividualResult.where(id: ids).delete_all

        @stats[:laps_deleted] += lap_count
        @stats[:mirs_deleted] += mir_count
        where_clause = ids.size == 1 ? "= #{ids.first}" : "IN (#{ids.join(', ')})"
        @sql_log << "DELETE FROM laps WHERE meeting_individual_result_id #{where_clause};" if lap_count.positive?
        @sql_log << "DELETE FROM meeting_individual_results WHERE id #{where_clause};" if mir_count.positive?
        ids.each do |id|
          @logger.log_success(entity_type: 'MIR', entity_id: id, action: 'deleted')
        end
      end
      # -----------------------------------------------------------------------

      # Merge selected overwrite candidates into their matching imported targets.
      # This runs after commit_phase5_entities so target MIRs and programs exist.
      def merge_overwrite_candidates!
        return if @overwrite_merge_targets.blank?

        @overwrite_merge_targets.each do |source_id, target|
          source_mir = GogglesDb::MeetingIndividualResult.find_by(id: source_id)
          unless source_mir
            Rails.logger.warn("[Main] Merge source MIR #{source_id} not found, skipping")
            next
          end

          target_mir = resolve_target_mir(target)
          unless target_mir
            Rails.logger.warn("[Main] Merge target for source MIR #{source_id} not found, falling back to deletion")
            delete_source_mir_and_laps!(source_mir)
            next
          end

          replace_target_laps_for_timing_change!(target, target_mir)
          moved_lap_ids = target['timing_exact'] == false ? [] : move_laps_to_target(source_mir, target_mir)
          delete_remaining_source_laps!(source_mir, moved_lap_ids)
          delete_source_mir!(source_mir, merged: true)
        end
      end

      def resolve_target_mir(target)
        import_key = target['import_key']

        # Prefer the in-memory mapping populated by commit_individual_results_for_program
        target_mir_id = @mir_id_by_import_key[import_key]
        if target_mir_id.to_i.positive?
          target_mir = GogglesDb::MeetingIndividualResult.find_by(id: target_mir_id)
          return target_mir if target_mir
        end

        # Fallback: the DataImport row may have been pre-linked to an existing MIR
        data_import_target = GogglesDb::DataImportMeetingIndividualResult.find_by(phase_file_path: source_path, import_key: import_key)
        if data_import_target&.meeting_individual_result_id.to_i.positive?
          target_mir = GogglesDb::MeetingIndividualResult.find_by(id: data_import_target.meeting_individual_result_id)
          return target_mir if target_mir
        end

        # Last resort: locate the MIR by its committed program and stable key data
        target_program_id = @program_id_by_key[target['program_key']] || target['meeting_program_id'].to_i
        return nil unless target_program_id.to_i.positive? && data_import_target

        # (whatever the team: the staged row of a new team has no team id, and a swimmer swims for one team per meeting)
        GogglesDb::MeetingIndividualResult.find_by(
          meeting_program_id: target_program_id,
          swimmer_id: data_import_target.swimmer_id,
          minutes: data_import_target.minutes,
          seconds: data_import_target.seconds,
          hundredths: data_import_target.hundredths
        )
      end

      # A reassignment (correction in place) keeps the swimmer; it changes the team only when the reconciler planned
      # it ('team_change') from the team the source result still has, for the team key of the staged row.
      def validate_reassignment_target!(reassignment, data_import_mir, program_id)
        source_id = reassignment['source_mir_id'].to_i
        source_mir = GogglesDb::MeetingIndividualResult.find_by(id: source_id)
        unless source_mir
          raise_phase5_binding_error!(entity_type: 'MeetingIndividualResult', import_key: data_import_mir.import_key,
                                      details: "reassign source MIR #{source_id} not found")
        end
        if source_mir.swimmer_id.to_i != data_import_mir.swimmer_id.to_i
          raise_phase5_binding_error!(entity_type: 'MeetingIndividualResult', import_key: data_import_mir.import_key,
                                      details: "reassign source MIR #{source_id} swimmer mismatch")
        end
        if source_mir.team_id.to_i != data_import_mir.team_id.to_i && !planned_team_change?(reassignment, source_mir, data_import_mir)
          raise_phase5_binding_error!(entity_type: 'MeetingIndividualResult', import_key: data_import_mir.import_key,
                                      details: "reassign source MIR #{source_id} team mismatch (team #{source_mir.team_id} -> " \
                                               "#{data_import_mir.team_id.inspect}, not a planned team change)")
        end
        if source_mir.meeting_program_id.to_i == program_id.to_i
          raise_phase5_binding_error!(entity_type: 'MeetingIndividualResult', import_key: data_import_mir.import_key,
                                      details: "reassign source MIR #{source_id} already belongs to target program #{program_id}")
        end
        if reassignment['timing'].to_s != data_import_mir.to_timing.to_s
          raise_phase5_binding_error!(entity_type: 'MeetingIndividualResult', import_key: data_import_mir.import_key,
                                      details: 'staged target timing changed after reconciliation planning')
        end
        conflict = GogglesDb::MeetingIndividualResult.where(meeting_program_id: program_id, swimmer_id: data_import_mir.swimmer_id)
                                                     .where.not(id: source_id).exists?
        return unless conflict

        raise_phase5_binding_error!(entity_type: 'MeetingIndividualResult', import_key: data_import_mir.import_key,
                                    details: "correct-program MIR already exists for program #{program_id}")
      end

      def planned_team_change?(reassignment, source_mir, data_import_mir)
        reassignment['team_change'] == true && reassignment['from_team_id'].to_i == source_mir.team_id.to_i &&
          reassignment['team_key'].to_s == data_import_mir.team_key.to_s
      end

      def reconcile_reassigned_laps!(mir_id, reassignment, imported_laps)
        lap_scope = GogglesDb::Lap.where(meeting_individual_result_id: mir_id)
        unless reassignment['timing_exact'] == true
          imported_lengths = imported_laps.filter_map(&:length_in_meters).uniq
          stale_scope = lap_scope
          stale_scope = stale_scope.where.not(length_in_meters: imported_lengths) if imported_lengths.any?
          stale_ids = stale_scope.pluck(:id)
          if stale_ids.any?
            stale_scope.delete_all
            stats[:laps_deleted] += stale_ids.size
            where_clause = stale_ids.size == 1 ? "id = #{stale_ids.first}" : "id IN (#{stale_ids.join(', ')})"
            sql_log << "DELETE FROM laps WHERE #{where_clause};"
          end
        end

        mir = GogglesDb::MeetingIndividualResult.find(mir_id)
        stats[:mirs_reassigned] += 1
        surviving_scope = GogglesDb::Lap.where(meeting_individual_result_id: mir_id)
        lap_ids = surviving_scope.pluck(:id)
        if lap_ids.empty?
          logger.log_success(entity_type: 'MIR', entity_id: mir_id, action: 'reassigned to corrected program')
          return
        end

        update_sql = bulk_lap_realign_sql(mir)
        sql_log << update_sql
        GogglesDb::Lap.connection.update(update_sql)
        stats[:laps_reassigned] += lap_ids.size
        logger.log_success(entity_type: 'MIR', entity_id: mir_id, action: 'reassigned to corrected program')
      end

      def bulk_lap_realign_sql(mir)
        connection = GogglesDb::Lap.connection
        changes = {
          meeting_program_id: mir.meeting_program_id,
          swimmer_id: mir.swimmer_id,
          team_id: mir.team_id
        }
        set_clause = changes.map do |column, value|
          "#{connection.quote_column_name(column)}=#{connection.quote(value)}"
        end.join(', ')
        "UPDATE #{connection.quote_table_name(GogglesDb::Lap.table_name)}
  " \
          "SET #{set_clause}
  WHERE meeting_individual_result_id = #{connection.quote(mir.id)};"
      end

      def replace_target_laps_for_timing_change!(target, target_mir)
        return if target['timing_exact'] != false

        imported_lengths = GogglesDb::DataImportLap.where(parent_import_key: target['import_key'], phase_file_path: source_path)
                                                   .pluck(:length_in_meters).compact.uniq
        stale_scope = GogglesDb::Lap.where(meeting_individual_result_id: target_mir.id)
        stale_scope = stale_scope.where.not(length_in_meters: imported_lengths) if imported_lengths.any?
        stale_ids = stale_scope.pluck(:id)
        return if stale_ids.empty?

        stale_scope.delete_all
        stats[:laps_deleted] += stale_ids.size
        where_clause = stale_ids.size == 1 ? "id = #{stale_ids.first}" : "id IN (#{stale_ids.join(', ')})"
        sql_log << "DELETE FROM laps WHERE #{where_clause};"
      end

      def move_laps_to_target(source_mir, target_mir)
        target_lengths = GogglesDb::Lap.where(meeting_individual_result_id: target_mir.id).distinct.pluck(:length_in_meters)
        movable_scope = GogglesDb::Lap.where(meeting_individual_result_id: source_mir.id)
        movable_scope = movable_scope.where.not(length_in_meters: target_lengths) if target_lengths.any?
        moved_lap_ids = movable_scope.pluck(:id)
        return moved_lap_ids if moved_lap_ids.empty?

        changes = {
          meeting_individual_result_id: target_mir.id,
          meeting_program_id: target_mir.meeting_program_id,
          swimmer_id: target_mir.swimmer_id,
          team_id: target_mir.team_id
        }
        merge_sql = bulk_lap_merge_sql(source_mir.id, target_lengths, changes)
        sql_log << merge_sql
        GogglesDb::Lap.connection.update(merge_sql)

        stats[:laps_merged] += moved_lap_ids.size
        moved_lap_ids.each do |lap_id|
          logger.log_success(entity_type: 'Lap', entity_id: lap_id, action: 'merged')
        end
        moved_lap_ids
      end

      def bulk_lap_merge_sql(source_mir_id, target_lengths, changes)
        connection = GogglesDb::Lap.connection
        set_clause = changes.map do |column, value|
          "#{connection.quote_column_name(column)}=#{connection.quote(value)}"
        end.join(', ')
        conditions = ["#{connection.quote_column_name('meeting_individual_result_id')}=#{connection.quote(source_mir_id)}"]
        if target_lengths.any?
          quoted_lengths = target_lengths.map { |length| connection.quote(length) }.join(', ')
          conditions << "#{connection.quote_column_name('length_in_meters')} NOT IN (#{quoted_lengths})"
        end

        "UPDATE #{connection.quote_table_name(GogglesDb::Lap.table_name)}\r\n  " \
          "SET #{set_clause}\r\n  WHERE #{conditions.join(' AND ')};"
      end

      def delete_remaining_source_laps!(source_mir, moved_lap_ids)
        remaining_scope = GogglesDb::Lap.where(meeting_individual_result_id: source_mir.id)
        remaining_scope = remaining_scope.where.not(id: moved_lap_ids) if moved_lap_ids.any?
        remaining_ids = remaining_scope.pluck(:id)
        return if remaining_ids.empty?

        remaining_scope.delete_all
        stats[:laps_deleted] += remaining_ids.size

        where_clause = remaining_ids.size == 1 ? "id = #{remaining_ids.first}" : "id IN (#{remaining_ids.join(', ')})"
        sql_log << "DELETE FROM laps WHERE #{where_clause};"
      end

      def delete_source_mir!(source_mir, merged: false)
        GogglesDb::MeetingIndividualResult.where(id: source_mir.id).delete_all
        action = merged ? 'merged (laps moved, source deleted)' : 'deleted'
        stats_key = merged ? :mirs_merged : :mirs_deleted
        stats[stats_key] += 1
        sql_log << "DELETE FROM meeting_individual_results WHERE id = #{source_mir.id};"
        logger.log_success(entity_type: 'MIR', entity_id: source_mir.id, action: action)
      end

      def delete_source_mir_and_laps!(source_mir)
        lap_scope = GogglesDb::Lap.where(meeting_individual_result_id: source_mir.id)
        lap_count = lap_scope.count
        lap_scope.delete_all
        stats[:laps_deleted] += lap_count
        where_clause = "= #{source_mir.id}"
        sql_log << "DELETE FROM laps WHERE meeting_individual_result_id #{where_clause};" if lap_count.positive?
        delete_source_mir!(source_mir)
      end

      # -----------------------------------------------------------------------

      # Phase 5: MeetingPrograms, MeetingIndividualResults, Laps, MeetingRelayResults, etc.
      # Iterates over programs from phase5 JSON, then queries data_import_* tables for results
      # Dependency order: MeetingProgram → (MIR → Lap) or (MRR → MRS → RelayLap)
      def commit_phase5_entities
        Rails.logger.info('[Main] Committing Phase 5: Programs and Results')
        return unless phase5_data

        programs = Array(phase5_data['programs'])
        Rails.logger.info("[Main] Processing #{programs.size} programs from phase5 data")

        # Preload badges/affiliations referenced by the staging rows once:
        # per-row validations below reuse these maps instead of N+1 lookups.
        preload_phase5_validation_data!

        programs.each_with_index do |program, prog_idx|
          session_order = program['session_order']
          event_key = program['event_key']     # e.g., "50SL", "S4X50MI"
          event_code = program['event_code']   # Same, for display
          category_code = program['category_code']
          gender_code = program['gender_code']
          is_relay = program['relay'] == true

          # Build program key for querying data_import tables
          program_key = "#{session_order}-#{event_code}-#{category_code}-#{gender_code}"

          # Find meeting_event_id from Phase 4 mapping
          event_lookup_key = "#{session_order}-#{event_key}"
          meeting_event_id = @event_id_by_key[event_lookup_key]

          unless meeting_event_id
            @stats[:errors] << "MeetingProgram error: meeting_event_id not found for #{event_lookup_key}"
            Rails.logger.error("[Main] No meeting_event_id for event_lookup_key=#{event_lookup_key}")
            next # Skip this program but continue with others
          end

          # Create or find MeetingProgram
          program_id = commit_meeting_program(
            meeting_event_id: meeting_event_id,
            category_code: category_code,
            gender_code: gender_code,
            is_relay: is_relay,
            program_key: program_key
          )

          unless program_id
            Rails.logger.error("[Main] Failed to create MeetingProgram for #{program_key}")
            next
          end

          @program_id_by_key[program_key] = program_id

          broadcast_progress("Committing Program #{event_code} #{category_code}-#{gender_code}", prog_idx + 1, programs.size)

          if is_relay
            # Commit relay results for this program
            commit_relay_results_for_program(program_key, program_id)
          else
            # Commit individual results for this program
            commit_individual_results_for_program(program_key, program_id)
          end
        end
      end
      # -----------------------------------------------------------------------

      # Commit MeetingProgram and return its ID
      # For relays with unknown category/gender, attempts auto-computation from swimmer data.
      def commit_meeting_program(meeting_event_id:, category_code:, gender_code:, is_relay: false, program_key: nil)
        category_type = resolve_category_type(category_code, is_relay: is_relay)
        gender_type = gender_type_instance_from_code(gender_code)

        # For relays with unknown category/gender, try auto-computation from swimmer data
        if is_relay && program_key.present?
          # Auto-compute category if resolution failed (e.g., 'N/A' or unrecognized code)
          if category_type.nil?
            computed_category = compute_relay_category_from_swimmers(program_key)
            if computed_category
              Rails.logger.info("[Main] Auto-computed relay category: #{computed_category.code} (was: #{category_code})")
              category_type = computed_category
            end
          end

          # Auto-compute gender if resolution failed
          if gender_type.nil?
            computed_gender_code = compute_relay_gender_from_swimmers(program_key)
            if computed_gender_code
              Rails.logger.info("[Main] Auto-computed relay gender: #{computed_gender_code} (was: #{gender_code})")
              gender_type = gender_type_instance_from_code(computed_gender_code)
            end
          end
        end

        # rubocop:disable-next Layout/LineLength
        unless category_type && gender_type
          @stats[:errors] << "MeetingProgram error: category=#{category_code} or gender=#{gender_code} not found (season=#{@season_id}, relay=#{is_relay}, meeting_event_id=#{meeting_event_id})"
          Rails.logger.warn("[Main] MeetingProgram lookup failed: category=#{category_code}, gender=#{gender_code}, season=#{@season_id}, relay=#{is_relay}, meeting_event_id=#{meeting_event_id}")
          return nil
        end

        program_hash = {
          'meeting_event_id' => meeting_event_id,
          'category_type_id' => category_type.id,
          'gender_type_id' => gender_type.id,
          'event_order' => 0
        }

        meeting_program_committer.commit(program_hash)
      end
      # -----------------------------------------------------------------------

      # Resolve CategoryType from code, handling relay categories specially.
      # Relay categories in source data use simplified codes like "M100", "M120",
      # but DB stores them as age ranges like "100-119", "120-159".
      # For relays, we extract the age from the code and use find_category_for_age.
      def resolve_category_type(category_code, is_relay: false)
        return nil if category_code.blank?

        # Direct cache lookup first (handles DB-format codes like "100-119")
        category_type = @categories_cache&.[](category_code)
        return category_type if category_type

        # IND. RESULTS:
        return GogglesDb::CategoryType.find_by(code: category_code, season_id: @season_id) unless is_relay

        # RELAYS: Direct DB lookup by code
        category_type = GogglesDb::CategoryType.find_by(code: category_code, season_id: @season_id, relay: true)
        return category_type if category_type

        # Fallback: extract age from simplified code (e.g., "M100" → 100) and find by age range
        age = extract_relay_age_from_code(category_code)
        if age && @categories_cache
          _category_code, category_type = @categories_cache.find_category_for_age(age, relay: true)
          return category_type
        end

        # Fallback: try direct DB lookup with age-range pattern
        if age
          category = GogglesDb::CategoryType.where(season_id: @season_id, relay: true)
                                            .where('age_begin <= ? AND age_end >= ?', age, age)
                                            .first
          return category if category
        end

        # Fallback to DB query

        nil
      end
      # -----------------------------------------------------------------------

      # Extract age from relay category code (e.g., "M100" → 100, "M80" → 80)
      def extract_relay_age_from_code(category_code)
        return nil if category_code.blank?

        # Match codes like "M100", "M80", "M120", etc.
        match = category_code.match(/^M?(\d+)$/i)
        match ? match[1].to_i : nil
      end
      # -----------------------------------------------------------------------

      # Commit individual results (MIR + Laps) for a given program
      def commit_individual_results_for_program(program_key, program_id)
        # Retrieve MIRs bound to the program's key
        mirs = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path, meeting_program_key: program_key)
                                                           .order(:import_key).to_a
        # Retrieve all laps bound to these MIRs in one query, bucketed by parent key
        laps_by_parent_key = GogglesDb::DataImportLap.where(parent_import_key: mirs.map(&:import_key), phase_file_path: source_path)
                                                     .order(:import_key).group_by(&:parent_import_key)
        previous_team_by_mir = previous_teams_of_updated_results(mirs)
        mirs.each do |data_import_mir|
          data_import_mir.meeting_program_id ||= program_id
          hydrate_individual_result_links!(data_import_mir)
          validate_individual_result_row!(data_import_mir, expected_program_id: program_id)

          reassignment = @overwrite_reassign_by_import_key[data_import_mir.import_key]
          if reassignment
            validate_reassignment_target!(reassignment, data_import_mir, program_id)
            data_import_mir.meeting_individual_result_id = reassignment['source_mir_id'].to_i
          end

          # Pass resolved IDs explicitly to committer. For a reassignment this is
          # the pre-existing wrong-program MIR, so the committer updates it in place.
          mir_id = mir_committer.commit(data_import_mir, season_id: @season_id)
          data_import_mir.meeting_individual_result_id = mir_id
          @mir_id_by_import_key[data_import_mir.import_key] = mir_id
          @mir_program_id_by_import_key[data_import_mir.import_key] = program_id

          # Commit laps
          imported_laps = laps_by_parent_key[data_import_mir.import_key] || []
          imported_laps.each do |data_import_lap|
            lap_committer.commit(data_import_lap, data_import_mir:)
          end
          reconcile_reassigned_laps!(mir_id, reassignment, imported_laps) if reassignment
          track_result_team_change!(mir_id, previous_team_by_mir[mir_id], data_import_mir, reassigned: reassignment.present?)
        end
      end
      # -----------------------------------------------------------------------

      # { mir_id => team_id } of the existing results the staged rows of a program will update (bound rows and
      # reassignment sources), read before the update (one query).
      def previous_teams_of_updated_results(mirs)
        ids = mirs.map { |row| row.meeting_individual_result_id.to_i }
        ids += mirs.map { |row| @overwrite_reassign_by_import_key.dig(row.import_key, 'source_mir_id').to_i }
        ids = ids.select(&:positive?).uniq
        return {} if ids.empty?

        GogglesDb::MeetingIndividualResult.unscoped.where(id: ids).pluck(:id, :team_id).to_h
      end

      # An existing result updated to another team (a bound row of a new or corrected team, or a correction in
      # place): counted, and the laps of a bound one realigned (a correction realigns its laps by itself).
      def track_result_team_change!(mir_id, previous_team_id, data_import_mir, reassigned:)
        return if previous_team_id.nil? || previous_team_id.to_i == data_import_mir.team_id.to_i

        @stats[:mirs_team_changed] += 1
        logger.log_success(entity_type: 'MIR', entity_id: mir_id, action: "team changed #{previous_team_id} -> #{data_import_mir.team_id}")
        realign_laps_to_result!(mir_id) unless reassigned
      end

      # Realigns every lap of the result to its program, swimmer and team when some lap is on another team (laps of
      # lengths the source doesn't list keep the old team otherwise).
      def realign_laps_to_result!(mir_id)
        mir = GogglesDb::MeetingIndividualResult.unscoped.find(mir_id)
        stale_count = GogglesDb::Lap.unscoped.where(meeting_individual_result_id: mir_id)
                                    .where('team_id IS NULL OR team_id <> ?', mir.team_id).count
        return if stale_count.zero?

        update_sql = bulk_lap_realign_sql(mir)
        sql_log << update_sql
        GogglesDb::Lap.connection.update(update_sql)
        @stats[:laps_team_realigned] += stale_count
      end

      # The results of this meeting still on the old team of a badge moved by Phase 3 (Badge#move_team!), e.g. the
      # rows of the first import absent from the new source: moved to the badge's new team and affiliation, with
      # their laps. Each statement is logged, then run (scoped to the ids found, the badge and the old team).
      def sweep_moved_badge_results!
        return if @moved_badges.blank? || @meeting.nil?

        @moved_badges.each do |move|
          badge = GogglesDb::Badge.unscoped.find_by(id: move['badge_id'])
          next unless badge

          mir_ids = GogglesDb::MeetingIndividualResult.unscoped.joins(meeting_program: { meeting_event: :meeting_session })
                                                      .where(meeting_sessions: { meeting_id: @meeting.id })
                                                      .where(badge_id: badge.id, team_id: move['from_team_id'])
                                                      .order(:id).pluck(:id)
          next if mir_ids.empty?

          sweep_results_to_badge_team!(badge, mir_ids, from_team_id: move['from_team_id'])
        end
      end

      def sweep_results_to_badge_team!(badge, mir_ids, from_team_id:)
        connection = GogglesDb::MeetingIndividualResult.connection
        id_list = mir_ids.map(&:to_i).join(', ')
        mir_sql = "UPDATE `meeting_individual_results`\r\n  " \
                  "SET `team_id`=#{connection.quote(badge.team_id)}, `team_affiliation_id`=#{connection.quote(badge.team_affiliation_id)}\r\n  " \
                  "WHERE `id` IN (#{id_list}) AND `badge_id`=#{badge.id.to_i} AND `team_id`=#{from_team_id.to_i};"
        sql_log << mir_sql
        connection.update(mir_sql)
        @stats[:mirs_team_swept] += mir_ids.size
        mir_ids.each { |id| logger.log_success(entity_type: 'MIR', entity_id: id, action: "moved with badge #{badge.id} to team #{badge.team_id}") }

        lap_count = GogglesDb::Lap.unscoped.where(meeting_individual_result_id: mir_ids)
                                  .where('team_id IS NULL OR team_id <> ?', badge.team_id).count
        return if lap_count.zero?

        lap_sql = "UPDATE `laps`\r\n  SET `team_id`=#{connection.quote(badge.team_id)}\r\n  WHERE `meeting_individual_result_id` IN (#{id_list});"
        sql_log << lap_sql
        connection.update(lap_sql)
        @stats[:laps_team_realigned] += lap_count
      end
      # -----------------------------------------------------------------------

      # Commit relay results (MRR + MRS + RelayLaps) for a given program
      def commit_relay_results_for_program(program_key, program_id)
        # Retrieve MRRs bound to the program's key
        mrrs = GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: source_path, meeting_program_key: program_key)
                                                      .includes(data_import_meeting_relay_swimmers: :data_import_relay_laps)
                                                      .order(:import_key)
        mrrs.each do |data_import_mrr|
          data_import_mrr.meeting_program_id ||= program_id
          hydrate_relay_result_links!(data_import_mrr)
          validate_relay_result_row!(data_import_mrr, expected_program_id: program_id)

          # Pass resolved IDs explicitly to committer
          mrr_id = mrr_committer.commit(data_import_mrr, program_id: program_id, season_id: @season_id)

          # Commit relay swimmers and their laps
          data_import_mrr.data_import_meeting_relay_swimmers.each do |data_import_mrs|
            if data_import_mrs.meeting_relay_result_id.to_i.positive? && data_import_mrs.meeting_relay_result_id.to_i != mrr_id
              raise_phase5_binding_error!(
                entity_type: 'MeetingRelaySwimmer',
                import_key: data_import_mrs.import_key,
                details: "meeting_relay_result_id=#{data_import_mrs.meeting_relay_result_id} mismatches parent mrr_id=#{mrr_id}"
              )
            end
            data_import_mrs.meeting_relay_result_id = mrr_id
            hydrate_relay_swimmer_links!(data_import_mrs, parent_mrr: data_import_mrr)
            validate_relay_swimmer_row!(data_import_mrs, parent_mrr: data_import_mrr)

            # Fail fast if commit fails:
            mrs_id = mrs_committer.commit(data_import_mrs)

            data_import_mrs.data_import_relay_laps.each do |data_import_relay_lap|
              relay_lap_committer.commit(
                data_import_relay_lap,
                mrs_id: mrs_id,
                mrr_id: mrr_id,
                swimmer_id: data_import_mrs.swimmer_id,
                team_id: data_import_mrr.team_id,
                mrs_length: data_import_mrs.length_in_meters
              )
            end
          end
        end
      end
      # -----------------------------------------------------------------------

      def validate_individual_result_row!(data_import_mir, expected_program_id:)
        if data_import_mir.meeting_program_id.to_i.positive? && data_import_mir.meeting_program_id.to_i != expected_program_id.to_i
          raise_phase5_binding_error!(
            entity_type: 'MeetingIndividualResult',
            import_key: data_import_mir.import_key,
            details: "meeting_program_id=#{data_import_mir.meeting_program_id} mismatches expected program_id=#{expected_program_id}"
          )
        end

        effective_program_id = data_import_mir.meeting_program_id.to_i.positive? ? data_import_mir.meeting_program_id.to_i : expected_program_id.to_i
        missing = []
        missing << 'meeting_program_id' unless effective_program_id.positive?
        missing << 'swimmer_id' unless data_import_mir.swimmer_id.to_i.positive?
        missing << 'team_id' unless data_import_mir.team_id.to_i.positive?

        if missing.any?
          raise_phase5_binding_error!(
            entity_type: 'MeetingIndividualResult',
            import_key: data_import_mir.import_key,
            details: "missing required FK(s): #{missing.join(', ')}"
          )
        end

        unless data_import_mir.badge_id.to_i.positive?
          raise_phase5_binding_error!(
            entity_type: 'MeetingIndividualResult',
            import_key: data_import_mir.import_key,
            details: "unresolvable badge for swimmer_id=#{data_import_mir.swimmer_id}, team_id=#{data_import_mir.team_id}, season_id=#{@season_id}"
          )
        end

        badge = badge_for_validation(data_import_mir.badge_id)
        unless badge && badge.swimmer_id == data_import_mir.swimmer_id && badge.team_id == data_import_mir.team_id
          raise_phase5_binding_error!(
            entity_type: 'MeetingIndividualResult',
            import_key: data_import_mir.import_key,
            details: "badge/team/swimmer mismatch: badge_id=#{data_import_mir.badge_id}, " \
                     "swimmer_id=#{data_import_mir.swimmer_id}, team_id=#{data_import_mir.team_id}"
          )
        end

        return if team_affiliation_for_team_id(data_import_mir.team_id)

        raise_phase5_binding_error!(
          entity_type: 'MeetingIndividualResult',
          import_key: data_import_mir.import_key,
          details: "unresolvable team_affiliation for team_id=#{data_import_mir.team_id}, season_id=#{@season_id}"
        )
      end
      # -----------------------------------------------------------------------

      def validate_relay_result_row!(data_import_mrr, expected_program_id:)
        if data_import_mrr.meeting_program_id.to_i.positive? && data_import_mrr.meeting_program_id.to_i != expected_program_id.to_i
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelayResult',
            import_key: data_import_mrr.import_key,
            details: "meeting_program_id=#{data_import_mrr.meeting_program_id} mismatches expected program_id=#{expected_program_id}"
          )
        end

        effective_program_id = data_import_mrr.meeting_program_id.to_i.positive? ? data_import_mrr.meeting_program_id.to_i : expected_program_id.to_i
        missing = []
        missing << 'meeting_program_id' unless effective_program_id.positive?
        missing << 'team_id' unless data_import_mrr.team_id.to_i.positive?

        if missing.any?
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelayResult',
            import_key: data_import_mrr.import_key,
            details: "missing required FK(s): #{missing.join(', ')}"
          )
        end

        unless data_import_mrr.team_affiliation_id.to_i.positive?
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelayResult',
            import_key: data_import_mrr.import_key,
            details: "unresolvable team_affiliation for team_id=#{data_import_mrr.team_id}, season_id=#{@season_id}"
          )
        end

        affiliation = team_affiliation_by_id(data_import_mrr.team_affiliation_id)
        return if affiliation && affiliation.team_id == data_import_mrr.team_id && affiliation.season_id == @season_id

        raise_phase5_binding_error!(
          entity_type: 'MeetingRelayResult',
          import_key: data_import_mrr.import_key,
          details: "team_affiliation mismatch: team_affiliation_id=#{data_import_mrr.team_affiliation_id}, " \
                   "team_id=#{data_import_mrr.team_id}, season_id=#{@season_id}"
        )
      end
      # -----------------------------------------------------------------------

      def validate_relay_swimmer_row!(data_import_mrs, parent_mrr:)
        unless parent_mrr&.team_id.to_i.positive?
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelaySwimmer',
            import_key: data_import_mrs.import_key,
            details: "parent relay team is missing for parent_import_key=#{data_import_mrs.parent_import_key}"
          )
        end

        missing = []
        missing << 'swimmer_id' unless data_import_mrs.swimmer_id.to_i.positive?

        if missing.any?
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelaySwimmer',
            import_key: data_import_mrs.import_key,
            details: "missing required FK(s): #{missing.join(', ')}"
          )
        end

        unless data_import_mrs.badge_id.to_i.positive?
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelaySwimmer',
            import_key: data_import_mrs.import_key,
            details: "unresolvable badge for swimmer_id=#{data_import_mrs.swimmer_id}, parent_team_id=#{parent_mrr.team_id}, season_id=#{@season_id}"
          )
        end

        badge = badge_for_validation(data_import_mrs.badge_id)
        return if badge && badge.swimmer_id == data_import_mrs.swimmer_id && badge.team_id == parent_mrr.team_id

        raise_phase5_binding_error!(
          entity_type: 'MeetingRelaySwimmer',
          import_key: data_import_mrs.import_key,
          details: "badge/team/swimmer mismatch: badge_id=#{data_import_mrs.badge_id}, " \
                   "swimmer_id=#{data_import_mrs.swimmer_id}, parent_team_id=#{parent_mrr.team_id}"
        )
      end
      # -----------------------------------------------------------------------

      # Preload per-meeting validation data referenced by the staging rows:
      # badge IDs from MIRs/MRSs and team affiliations for MIR/MRR teams in this season.
      # Maps are read-through (misses fall back to a query and are cached), so badges
      # or affiliations created later in the same commit still resolve correctly.
      def preload_phase5_validation_data!
        badge_ids = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path).distinct.pluck(:badge_id) |
                    GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).distinct.pluck(:badge_id)
        @validation_badges_by_id = GogglesDb::Badge.where(id: badge_ids).index_by(&:id)

        team_ids = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path).distinct.pluck(:team_id) |
                   GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: source_path).distinct.pluck(:team_id)
        affiliations = GogglesDb::TeamAffiliation.where(team_id: team_ids.compact, season_id: @season_id).to_a
        @validation_affiliations_by_team_id = affiliations.index_by(&:team_id)
        @validation_affiliations_by_id = affiliations.index_by(&:id)
      end

      def badge_for_validation(badge_id)
        key = badge_id.to_i
        return nil unless key.positive?

        @validation_badges_by_id ||= {}
        return @validation_badges_by_id[key] if @validation_badges_by_id.key?(key)

        @validation_badges_by_id[key] = GogglesDb::Badge.find_by(id: key)
      end

      def team_affiliation_for_team_id(team_id)
        key = team_id.to_i
        return nil unless key.positive?

        @validation_affiliations_by_team_id ||= {}
        return @validation_affiliations_by_team_id[key] if @validation_affiliations_by_team_id.key?(key)

        @validation_affiliations_by_team_id[key] = GogglesDb::TeamAffiliation.find_by(team_id: key, season_id: @season_id)
      end

      def team_affiliation_by_id(team_affiliation_id)
        key = team_affiliation_id.to_i
        return nil unless key.positive?

        @validation_affiliations_by_id ||= {}
        return @validation_affiliations_by_id[key] if @validation_affiliations_by_id.key?(key)

        @validation_affiliations_by_id[key] = GogglesDb::TeamAffiliation.find_by(id: key)
      end

      def raise_phase5_binding_error!(entity_type:, import_key:, details:)
        message = "#{entity_type} preflight error (#{import_key}): #{details}"
        stats[:errors] << message
        logger.log_error(message: message)
        raise StandardError, message
      end
      # -----------------------------------------------------------------------

      def hydrate_individual_result_links!(data_import_mir)
        data_import_mir.swimmer_id ||= swimmer_committer.resolve_id(data_import_mir.swimmer_key)
        data_import_mir.team_id ||= team_committer.resolve_id(data_import_mir.team_key)

        return if data_import_mir.badge_id.to_i.positive?

        resolved_badge_id = resolve_badge_id_for_result(
          swimmer_id: data_import_mir.swimmer_id,
          swimmer_key: data_import_mir.swimmer_key,
          team_id: data_import_mir.team_id,
          team_key: data_import_mir.team_key
        )
        data_import_mir.badge_id = resolved_badge_id if resolved_badge_id.to_i.positive?
      end
      # -----------------------------------------------------------------------

      def hydrate_relay_result_links!(data_import_mrr)
        data_import_mrr.team_id ||= resolve_team_id(data_import_mrr.team_id, data_import_mrr.team_key)

        return if data_import_mrr.team_affiliation_id.to_i.positive?

        resolved_ta_id = resolve_team_affiliation_id_for_result(
          team_id: data_import_mrr.team_id,
          team_key: data_import_mrr.team_key,
          create_missing: true
        )
        data_import_mrr.team_affiliation_id = resolved_ta_id if resolved_ta_id.to_i.positive?
      end
      # -----------------------------------------------------------------------

      def hydrate_relay_swimmer_links!(data_import_mrs, parent_mrr:)
        data_import_mrs.swimmer_id ||= resolve_swimmer_id(data_import_mrs.swimmer_id, data_import_mrs.swimmer_key)
        parent_mrr.team_id ||= resolve_team_id(parent_mrr.team_id, parent_mrr.team_key)

        return if data_import_mrs.badge_id.to_i.positive?

        resolved_badge_id = resolve_badge_id_for_result(
          swimmer_id: data_import_mrs.swimmer_id,
          swimmer_key: data_import_mrs.swimmer_key,
          team_id: parent_mrr.team_id,
          team_key: parent_mrr.team_key,
          create_missing: true
        )
        data_import_mrs.badge_id = resolved_badge_id if resolved_badge_id.to_i.positive?
      end
      # -----------------------------------------------------------------------

      def resolve_badge_id_for_result(swimmer_id:, swimmer_key:, team_id:, team_key:, create_missing: false)
        resolved_swimmer_id = resolve_swimmer_id(swimmer_id, swimmer_key)
        resolved_team_id = resolve_team_id(team_id, team_key)
        return nil unless resolved_swimmer_id.to_i.positive? && resolved_team_id.to_i.positive?

        if swimmer_key.present? && team_key.present?
          cached_badge_id = badge_committer.resolve_id(swimmer_key, team_key)
          return cached_badge_id if cached_badge_id.to_i.positive?
        end

        badge = GogglesDb::Badge.find_by(
          season_id: @season_id,
          swimmer_id: resolved_swimmer_id,
          team_id: resolved_team_id
        )
        if badge
          badge_committer.store_id(swimmer_key, team_key, badge.id) if swimmer_key.present? && team_key.present?
          return badge.id
        end

        return nil unless create_missing

        canonical_team_key = canonical_team_key_for(team_key, resolved_team_id)
        return nil if swimmer_key.blank? || canonical_team_key.blank?

        resolve_team_affiliation_id_for_result(
          team_id: resolved_team_id,
          team_key: canonical_team_key,
          create_missing: true
        )

        created_badge_id = badge_committer.commit(
          {
            'swimmer_key' => swimmer_key,
            'team_key' => canonical_team_key,
            'swimmer_id' => resolved_swimmer_id,
            'team_id' => resolved_team_id,
            'season_id' => @season_id,
            'category_type_id' => resolve_category_type_id_for_badge(swimmer_id: resolved_swimmer_id),
            'number' => '?',
            'badge_id' => nil
          }
        )
        badge_committer.store_id(swimmer_key, canonical_team_key, created_badge_id) if created_badge_id.to_i.positive?
        created_badge_id
      rescue StandardError => e
        Rails.logger.warn("[Main] Unable to derive badge for swimmer_key=#{swimmer_key}, team_key=#{team_key}: #{e.message}")
        nil
      end
      # -----------------------------------------------------------------------

      def resolve_team_affiliation_id_for_result(team_id:, team_key:, create_missing: false)
        resolved_team_id = resolve_team_id(team_id, team_key)
        return nil unless resolved_team_id.to_i.positive? && @season_id.to_i.positive?

        if team_key.present?
          cached_ta_id = team_affiliation_committer.resolve_id(team_key, team_id: resolved_team_id, season_id: @season_id)
          return cached_ta_id if cached_ta_id.to_i.positive?
        end

        affiliation = GogglesDb::TeamAffiliation.find_by(team_id: resolved_team_id, season_id: @season_id)
        if affiliation
          team_affiliation_committer.store_id(team_key, affiliation.id, team_id: affiliation.team_id, season_id: affiliation.season_id)
          return affiliation.id
        end

        return nil unless create_missing

        canonical_team_key = canonical_team_key_for(team_key, resolved_team_id)
        return nil if canonical_team_key.blank?

        team_affiliation_committer.commit(
          {
            'team_key' => canonical_team_key,
            'team_id' => resolved_team_id,
            'season_id' => @season_id,
            'team_affiliation_id' => nil
          }
        )
      rescue StandardError => e
        Rails.logger.warn("[Main] Unable to derive team affiliation for team_key=#{team_key}, team_id=#{resolved_team_id}: #{e.message}")
        nil
      end
      # -----------------------------------------------------------------------

      def resolve_team_id(team_id, team_key)
        team_id.to_i.positive? ? team_id.to_i : team_committer.resolve_id(team_key)
      end
      # -----------------------------------------------------------------------

      def resolve_swimmer_id(swimmer_id, swimmer_key)
        swimmer_id.to_i.positive? ? swimmer_id.to_i : swimmer_committer.resolve_id(swimmer_key)
      end
      # -----------------------------------------------------------------------

      def canonical_team_key_for(team_key, team_id)
        return team_key if team_key.present?

        team = GogglesDb::Team.find_by(id: team_id)
        team&.editable_name || team&.name
      end
      # -----------------------------------------------------------------------

      def resolve_category_type_id_for_badge(swimmer_id:)
        swimmer = GogglesDb::Swimmer.find_by(id: swimmer_id)
        return nil unless swimmer && @season_id.to_i.positive?

        target_date = @meeting&.header_date || Time.zone.today
        age = swimmer.age(target_date)
        return nil unless age.to_i.positive?

        season_match_id = GogglesDb::CategoryType.where(season_id: @season_id, relay: false)
                                                 .where('age_begin <= ? AND age_end >= ?', age, age)
                                                 .pick(:id)
        return season_match_id if season_match_id.to_i.positive?

        historical_category_id = swimmer.last_category_type_by_badge&.id
        return historical_category_id if historical_category_id.to_i.positive?

        season_type = GogglesDb::Season.find_by(id: @season_id)&.season_type
        swimmer.latest_category_type(season_type)&.id
      rescue StandardError => e
        Rails.logger.debug { "[Main] Unable to resolve fallback category_type for swimmer_id=#{swimmer_id}: #{e.message}" }
        nil
      end
      # -----------------------------------------------------------------------

      # =========================================================================
      # Phase 1 Commit Methods
      # =========================================================================

      def meeting_committer
        @meeting_committer ||= Import::Committers::Meeting.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def calendar_committer
        @calendar_committer ||= Import::Committers::Calendar.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def city_committer
        @city_committer ||= Import::Committers::City.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def swimming_pool_committer
        @swimming_pool_committer ||= Import::Committers::SwimmingPool.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def meeting_session_committer
        @meeting_session_committer ||= Import::Committers::MeetingSession.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def team_committer
        @team_committer ||= Import::Committers::Team.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def swimmer_committer
        @swimmer_committer ||= Import::Committers::Swimmer.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def team_affiliation_committer
        @team_affiliation_committer ||= Import::Committers::TeamAffiliation.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log,
          team_committer: team_committer,
          season_id: @season_id
        )
      end
      # -----------------------------------------------------------------------

      def badge_committer
        @badge_committer ||= Import::Committers::Badge.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log,
          swimmer_committer: swimmer_committer,
          team_committer: team_committer,
          team_affiliation_committer: team_affiliation_committer,
          categories_cache: @categories_cache,
          season_id: @season_id,
          meeting: @meeting
        )
      end
      # -----------------------------------------------------------------------

      def meeting_event_committer
        @meeting_event_committer ||= Import::Committers::MeetingEvent.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def meeting_program_committer
        @meeting_program_committer ||= Import::Committers::MeetingProgram.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def mir_committer
        @mir_committer ||= Import::Committers::MeetingIndividualResult.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def lap_committer
        @lap_committer ||= Import::Committers::Lap.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def mrr_committer
        @mrr_committer ||= Import::Committers::MeetingRelayResult.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def mrs_committer
        @mrs_committer ||= Import::Committers::MeetingRelaySwimmer.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def meeting_team_score_committer
        @meeting_team_score_committer ||= Import::Committers::MeetingTeamScore.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      def relay_lap_committer
        @relay_lap_committer ||= Import::Committers::RelayLap.new(
          stats: @stats,
          logger: @logger,
          sql_log: @sql_log
        )
      end
      # -----------------------------------------------------------------------

      # =========================================================================
      # Helper Methods
      # =========================================================================

      # Resolve event_type_id from event hash attributes (fallback for relay events)
      # Uses key, distance, stroke to find the correct EventType
      def resolve_event_type_id(event_hash)
        # First try using the 'key' field (most reliable for relays)
        # Key format: "4x50MI", "50SL", "100DO", etc.
        event_key = event_hash['key']
        if event_key.present?
          # Normalize: 4x50MI -> 4X50MI
          normalized_key = event_key.to_s.gsub(/(\d)x(\d)/i, '\1X\2').upcase
          event_type_id = event_type_id_by_code(normalized_key)
          return event_type_id if event_type_id
        end

        # Fallback: build from distance + stroke
        distance = event_hash['distance']
        stroke = event_hash['stroke']

        return nil unless distance.to_i.positive? && stroke.present?

        event_code = "#{distance}#{stroke}".upcase
        event_type_id = event_type_id_by_code(event_code)
        return event_type_id if event_type_id

        Rails.logger.warn("[Main] Could not resolve event_type_id for event: #{event_hash.inspect}")
        nil
      end
      # -----------------------------------------------------------------------

      # Tiny immutable reference tables, memoized per committer run (nil-cached for unknown codes)
      def event_type_id_by_code(code)
        cached_lookup(@event_type_id_by_code ||= {}, code) { GogglesDb::EventType.find_by(code:)&.id }
      end

      def pool_type_id_by_code(code)
        cached_lookup(@pool_type_id_by_code ||= {}, code) { GogglesDb::PoolType.find_by(code:)&.id }
      end

      def heat_type_id_by_code(code)
        cached_lookup(@heat_type_id_by_code ||= {}, code) { GogglesDb::HeatType.find_by(code:)&.id }
      end

      def cached_lookup(cache, key, &)
        cache.fetch(key) { cache[key] = yield }
      end
      # -----------------------------------------------------------------------

      # Find meeting_session_id from phase 1 data by session key/order
      def find_meeting_session_id_by_key(session_key)
        return nil unless phase1_data && session_key

        sessions = Array(phase1_data.dig('data', 'sessions'))
        session = sessions.find { |s| s['key'] == session_key || s['session_order'].to_s == session_key.to_s }
        session&.dig('meeting_session_id')
      end
      # -----------------------------------------------------------------------

      # =========================================================================
      # Phase 5 Commit Methods (legacy helper, kept for reference)
      # =========================================================================

      # Find meeting_event_id from import_key using the mappings populated during Phase 4 commit
      def find_meeting_event_id_from_import_key(import_key)
        # Extract program key: "1-100SL-M45-M" from "1-100SL-M45-M/ROSSI|MARIO|1978"
        # Or for relays: "1-4x50MI-M120-X/TEAM NAME-1'23.45"
        program_key = import_key.split('/').first
        key_parts = program_key.split('-')

        session_order = key_parts[0].to_i # "1" -> 1
        event_code = key_parts[1]         # "100SL" or "4x50MI"

        # Use the mapping populated during Phase 4 commit
        event_key = "#{session_order}-#{event_code}"
        meeting_event_id = @event_id_by_key[event_key]

        Rails.logger.warn("[Main] No meeting_event_id found for event_key=#{event_key} (import_key=#{import_key})") unless meeting_event_id

        meeting_event_id
      end
      # -----------------------------------------------------------------------

      # =========================================================================
      # Helper Methods
      # =========================================================================

      # Build normalized meeting attributes matching DB schema
      def normalize_meeting_attributes(raw_meeting)
        meeting_hash = raw_meeting.deep_dup

        meeting_hash['description'] = meeting_hash['name']
        meeting_hash['autofilled'] = true if meeting_hash['autofilled'].nil?
        meeting_hash['allows_under25'] = meeting_hash.fetch('allows_under25', true)
        meeting_hash['cancelled'] = meeting_hash.fetch('cancelled', false)
        meeting_hash['confirmed'] = meeting_hash.fetch('confirmed', false)
        meeting_hash['max_individual_events'] ||= GogglesDb::Meeting.columns_hash['max_individual_events'].default
        meeting_hash['max_individual_events_per_session'] ||= GogglesDb::Meeting.columns_hash['max_individual_events_per_session'].default
        meeting_hash['notes'] = build_meeting_notes(meeting_hash)
        meeting_hash['notes']

        meeting_hash['header_date'] = "#{meeting_hash['header_date']}-#{meeting_hash['header_date']}-#{meeting_hash['header_date']}"
      end
      # -----------------------------------------------------------------------

      def build_meeting_notes(meeting_hash)
        meeting_url = meeting_hash['meetingURL'] || meeting_hash['meeting_url']
        return meeting_hash['notes'] if meeting_url.blank?

        note_line = "meetingURL: #{meeting_url}"
        existing_notes = meeting_hash['notes']
        return note_line if existing_notes.blank?

        notes = existing_notes.split("\n")
        notes.prepend(note_line) unless notes.include?(note_line)
        notes.join("\n")
      end
      # -----------------------------------------------------------------------

      def normalize_session_attributes(session_hash, meeting_id, index: 0)
        normalized = session_hash.deep_dup
        normalized['meeting_id'] ||= meeting_id
        normalized['session_order'] ||= index + 1
        normalized['autofilled'] = normalized.fetch('autofilled', true)
        normalized['description'] ||= "Session #{normalized['session_order']}"
        normalized['day_part_type_id'] ||= GogglesDb::DayPartType::MORNING_ID
        normalized
      end
      # -----------------------------------------------------------------------

      def normalize_swimming_pool_attributes(pool_hash, city_id:)
        normalized = pool_hash.deep_dup.with_indifferent_access
        normalized['city_id'] ||= city_id if city_id

        pool_type_code = normalized.delete('pool_type_code')
        normalized['pool_type_id'] = pool_type_id_by_code(pool_type_code) if normalized['pool_type_id'].blank? && pool_type_code.present?

        %w[multiple_pools garden bar restaurant gym child_area read_only].each do |flag|
          next unless normalized.key?(flag)

          normalized[flag] = BOOLEAN_TYPE.cast(normalized[flag])
        end

        sanitize_attributes(normalized, GogglesDb::SwimmingPool)
      end
      # -----------------------------------------------------------------------

      def normalize_meeting_event_attributes(event_hash, meeting_session_id:, event_type_id:)
        normalized = event_hash.deep_dup.with_indifferent_access
        normalized['meeting_session_id'] = meeting_session_id
        normalized['event_type_id'] ||= event_type_id

        heat_type_code = normalized.delete('heat_type') || normalized.delete(:heat_type)
        normalized['heat_type_id'] = heat_type_id_by_code(heat_type_code) if normalized['heat_type_id'].blank? && heat_type_code.present?

        %w[out_of_race autofilled split_gender_start_list split_category_start_list].each do |flag|
          next unless normalized.key?(flag)

          normalized[flag] = BOOLEAN_TYPE.cast(normalized[flag])
        end

        normalized['event_order'] ||= normalized['event_order'] || 0

        sanitize_attributes(normalized, GogglesDb::MeetingEvent)
      end
      # -----------------------------------------------------------------------

      def normalize_meeting_program_attributes(program_hash, meeting_event_id:, category_type_id:, gender_type_id:)
        normalized = program_hash.deep_dup.with_indifferent_access
        normalized['meeting_event_id'] ||= meeting_event_id
        normalized['category_type_id'] ||= category_type_id
        normalized['gender_type_id'] ||= gender_type_id

        %w[out_of_race autofilled].each do |flag|
          next unless normalized.key?(flag)

          normalized[flag] = BOOLEAN_TYPE.cast(normalized[flag])
        end

        sanitize_attributes(normalized, GogglesDb::MeetingProgram)
      end
      # -----------------------------------------------------------------------

      def integer_or_nil(value)
        return nil if value.nil? || (value.respond_to?(:blank?) && value.blank?)

        value.to_i
      end
      # -----------------------------------------------------------------------

      def decimal_or_nil(value)
        return nil if value.nil? || (value.respond_to?(:blank?) && value.blank?)

        return value if value.is_a?(BigDecimal)

        BigDecimal(value.to_s)
      rescue ArgumentError
        nil
      end
      # -----------------------------------------------------------------------

      # Returns the prefixed gender_types.id value for the specified code.
      # @see app/models/goggles_db/gender_type.rb
      def gender_type_id_from_code(gender_code)
        case gender_code
        when 'M'
          GogglesDb::GenderType::MALE_ID
        when 'F'
          GogglesDb::GenderType::FEMALE_ID
        when 'X'
          GogglesDb::GenderType::INTERMIXED_ID
        end
      end

      # Returns the cached gender_types row instance for the specified code.
      # @see app/models/goggles_db/gender_type.rb
      def gender_type_instance_from_code(gender_code)
        case gender_code
        when 'M'
          GogglesDb::GenderType.male
        when 'F'
          GogglesDb::GenderType.female
        when 'X'
          GogglesDb::GenderType.intermixed
        end
      end
      # -----------------------------------------------------------------------

      # =========================================================================
      # Relay Category/Gender Auto-Computation
      # =========================================================================

      # (Post-)Computes relay category from swimmer ages when category_code is unknown ('N/A' or nil).
      # Queries data_import_meeting_relay_swimmers for the program's relay results,
      # extracts YOBs from swimmer_keys, sums ages, and finds matching relay category.
      #
      # Note that data_import_* tables won't be updated with the new correct key, code and ID:
      # only the SQL script will contain the proper values.
      #
      # == Params:
      # - program_key: program key pattern (e.g., "1-M4X50SL-N/A-X")
      #
      # == Returns:
      # GogglesDb::CategoryType instance or nil if computation fails
      #
      def compute_relay_category_from_swimmers(program_key)
        return nil unless @meeting && @categories_cache

        # Query MRRs for this program pattern (may have 'N/A' or other unknown category)
        mrrs = GogglesDb::DataImportMeetingRelayResult.where('meeting_program_key LIKE ?', "#{program_key.split('-')[0..1].join('-')}-%")
        return nil if mrrs.empty?

        meeting_year = @meeting.header_date&.year || Date.current.year

        # Collect all swimmer ages from all MRS records
        swimmer_ages = []
        mrrs.each do |mrr|
          mrr.data_import_meeting_relay_swimmers.order(:relay_order).each do |mrs|
            yob = extract_yob_from_swimmer_key(mrs.swimmer_key)
            next unless yob&.positive?

            age = meeting_year - yob
            swimmer_ages << age
          end
        end

        return nil if swimmer_ages.empty?

        # For relay category, sum ages of first complete relay team (4 swimmers)
        # If we have multiple relays, use the first one as reference
        relay_size = 4 # Standard relay team size
        return nil if swimmer_ages.size < relay_size

        overall_age = swimmer_ages.first(relay_size).sum
        Rails.logger.info("[Main] Computed relay overall_age=#{overall_age} from #{relay_size} swimmers")

        # Find matching relay category by age
        _code, category_type = @categories_cache.find_category_for_age(overall_age, relay: true)
        category_type
      end
      # -----------------------------------------------------------------------

      # (Post-)Computes relay gender from swimmer genders when gender_code is unknown.
      # Queries data_import_meeting_relay_swimmers for the program's relay results,
      # extracts gender codes from swimmer_keys or phase3 data.
      #
      # Note that data_import_* tables won't be updated with the new correct key, code and ID:
      # only the SQL script will contain the proper values.
      #
      # == Params:
      # - program_key: program key pattern (e.g., "1-4X50SL-M120-X")
      #
      # == Returns:
      # 'M', 'F', or 'X' based on swimmer composition, or nil if computation fails
      #
      def compute_relay_gender_from_swimmers(program_key)
        # Query MRRs for this program pattern
        mrrs = GogglesDb::DataImportMeetingRelayResult.where('meeting_program_key LIKE ?', "#{program_key.split('-')[0..1].join('-')}-%")
        return nil if mrrs.empty?

        # Collect all swimmer genders from MRS records
        gender_codes = []
        mrrs.each do |mrr|
          mrr.data_import_meeting_relay_swimmers.each do |mrs|
            gender = extract_gender_from_swimmer_key(mrs.swimmer_key)
            gender ||= lookup_swimmer_gender_from_phase3(mrs.swimmer_key)
            gender_codes << gender if gender.present?
          end
        end

        return nil if gender_codes.empty?

        unique_genders = gender_codes.compact.uniq
        return 'F' if unique_genders == ['F']
        return 'M' if unique_genders == ['M']

        'X' # Mixed or indeterminate
      end
      # -----------------------------------------------------------------------

      # Extracts year of birth from swimmer_key.
      # Handles optional trailing team token: "GENDER|LAST|FIRST|YOB|TEAM" or "|LAST|FIRST|YOB|TEAM".
      # YOB is always at offset 2 (after LAST, FIRST), regardless of gender prefix.
      #
      # == Returns:
      # Integer year of birth or nil
      #
      def extract_yob_from_swimmer_key(swimmer_key)
        return nil if swimmer_key.blank?

        tokens = swimmer_key.split('|')
        return nil if tokens.size < 3

        offset = tokens[0].to_s.match?(/\A[MF]\z/i) ? 1 : 0
        yob_idx = offset + 2
        return nil if tokens.size <= yob_idx

        yob = tokens[yob_idx].to_i
        yob.positive? && yob > 1900 && yob < 2100 ? yob : nil
      end
      # -----------------------------------------------------------------------

      # Extracts gender code from swimmer_key if present as first token.
      # Handles optional trailing team token: "GENDER|LAST|FIRST|YOB|TEAM".
      #
      # == Returns:
      # 'M' or 'F' if found, nil otherwise
      #
      def extract_gender_from_swimmer_key(swimmer_key)
        return nil if swimmer_key.blank?

        tokens = swimmer_key.split('|')
        return nil if tokens.size < 3

        gender_code = tokens[0].to_s.strip.upcase
        %w[M F].include?(gender_code) ? gender_code : nil
      end
      # -----------------------------------------------------------------------

      # Looks up swimmer gender from phase3 data using swimmer_key.
      # Handles partial key matching (ignoring gender prefix).
      #
      # == Returns:
      # 'M' or 'F' if found, nil otherwise
      #
      def lookup_swimmer_gender_from_phase3(swimmer_key)
        return nil unless phase3_data && swimmer_key.present?

        swimmers = phase3_data.dig('data', 'swimmers') || []

        # Try exact match first
        swimmer = swimmers.find { |s| s['key'] == swimmer_key }
        return normalize_gender_code(swimmer['gender_type_code']) if swimmer&.dig('gender_type_code')

        # Build partial key for matching (|LAST|FIRST|YOB or LAST|FIRST|YOB)
        partial_key = normalize_to_partial_key(swimmer_key)
        return nil if partial_key.blank?

        # Find swimmers with matching partial key
        matching = swimmers.select do |s|
          s_partial = normalize_to_partial_key(s['key'])
          s_partial == partial_key
        end

        matching.find { |s| s['gender_type_code'].present? }&.dig('gender_type_code')&.then { |g| normalize_gender_code(g) }
      end
      # -----------------------------------------------------------------------

      # Normalizes swimmer_key to partial key format (|LAST|FIRST|YOB) for matching.
      # Strips gender prefix if present.
      # Swimmer keys are either 3-token (LAST|FIRST|YEAR) or 4-token (GENDER|LAST|FIRST|YEAR).
      # Team is never included in swimmer keys (stored as separate field in phase3 data).
      #
      def normalize_to_partial_key(swimmer_key)
        return nil if swimmer_key.blank?

        tokens = swimmer_key.split('|')
        if tokens.size >= 4
          # 4-token: "GENDER|LAST|FIRST|YEAR" -> "|LAST|FIRST|YEAR"
          "|#{tokens[1]}|#{tokens[2]}|#{tokens[3]}"
        elsif tokens.size == 3
          # 3-token: "LAST|FIRST|YEAR" -> "|LAST|FIRST|YEAR"
          "|#{tokens[0]}|#{tokens[1]}|#{tokens[2]}"
        end
      end
      # -----------------------------------------------------------------------

      # Normalizes gender code to M/F
      def normalize_gender_code(gender_code)
        return nil if gender_code.blank?

        code = gender_code.to_s.strip.upcase
        return 'M' if code.start_with?('M')
        return 'F' if code.start_with?('F')

        nil
      end
      # -----------------------------------------------------------------------

      # Progress updates through the injected sink (see Import::Progress; Null by default)
      def broadcast_progress(message, current, total)
        @progress.call(message, current, total)
      end
      # -----------------------------------------------------------------------

      # Check if any attributes have changed (for UPDATE detection)
      def attributes_changed?(model, new_attributes)
        new_attributes.except('id', :id).any? do |key, value|
          model_value = begin
            model.send(key.to_sym)
          rescue StandardError
            nil
          end
          model_value != value
        end
      end
      # -----------------------------------------------------------------------

      # Remove attributes not in the model's column list
      def sanitize_attributes(attributes, model_class)
        column_names = model_class.column_names.map(&:to_s)
        attributes.slice(*column_names).except('id').stringify_keys
      end
      # -----------------------------------------------------------------------
    end
  end
end

# frozen_string_literal: true

module DataFix
  module Verdicts
    #
    # = DataFix::Verdicts::Phase5 (results)
    #
    # Blocked: populate errors; cross-source staging collisions ("waiting for <other> to be committed"); staged rows
    # differing from the source rows (parity); one swimmer staged twice in a program ('swimmer_twice_in_program',
    # DataFix::SharedSwimmerIds.twice_in_a_program); staged rows matching several existing results of the same swimmer in a
    # program (Import::Phase5Populator#bind_remaining_rows_by_swimmer!: 'ambiguous_mir_bindings', never bound);
    # programs flagged by DataFix::IssueDetector (today's Step 5 gate); nothing staged for a result-bearing source;
    # Import::CommitPreflight errors (among them an outdated overwrite snapshot, deletions of referenced results and
    # out-of-date ranks: 'preflight_ranks_stale').
    # Review: relays left out of the staging because their category or gender is unknown ('relay_category_unresolved',
    # from '_meta.populate.relay_categories': such a relay is never counted by the parity check, and the preflight error
    # saying the same is not listed again; the commit summary asks to confirm the commit without them, 0.20.56);
    # relays printed under a category their members' age sum does not fit ('relay_category_inconsistent', any
    # source: the printed category is kept); overwrite actions that act with the current modes (corrections with
    # correction on, deletions with purge on) and corrections marked while correction is off; partial duplicate
    # matches found by the auto-verify; programs
    # whose ranks could not be checked because the DB holds valid results the source lacks ('ranks_unverified');
    # ranks recomputed from the times for a PDF-extracted source ('_meta.source' 'pdf_profile': a rank that disagrees
    # with the times suggests a misread row; an info line for any other source); ranks out of date with the current
    # staging, bindings or overwrite actions ('ranks_stale', see Import::Phase5Steps::ProgramRanks.stale?: the safety
    # net when the preflight did not report them already).
    # Relay overwrite block ('_meta.relay_result_overwrite', DataFix::RelayResultOverwriteReconciler, checked by
    # RelayOverwriteReport::Checks#check_relay_overwrite): review for the actions that act ('relay_overwrite_selected'), the corrections marked while
    # correction is off ('relay_overwrite_correction_inactive'), the stored relays it could not pair
    # ('relay_overwrite_undecided') and the stored relays staying beside a staged relay of their team and time that the
    # commit creates ('relay_overwrite_duplicate_risk'); info for its inert deletions ('relay_overwrite_deletions_inactive').
    # Info: deletions marked while purge is off ('overwrite_deletions_inactive': inert until Purge is switched on).
    # Only the preflight blocks on the ranks.
    # A result-free source is clean when Phase 1 is structurally valid and nothing is staged.
    #
    class Phase5 < Base # rubocop:disable Metrics/ClassLength
      include RelayOverwriteReport::Checks

      PHASE = 5
      # Programs named in the details of a rank issue (with at most RANK_ROWS_SHOWN rows each).
      RANK_ROWS_SHOWN = 3
      # Preflight errors listed by another check of this verdict under their own code (one reason per problem).
      PREFLIGHT_LISTED_ELSEWHERE = %w[relays_not_staged].freeze

      protected

      def check
        return check_result_free if pipeline.result_free?

        populate = meta['populate'].is_a?(Hash) ? meta['populate'] : {}
        check_populate(populate)
        check_relay_categories(populate)
        check_ambiguous_bindings(populate)
        check_staging
        check_preflight
        check_overwrite_and_verify(populate)
        check_relay_overwrite
        check_ranks
      end

      private

      def check_result_free
        valid = Import::StructureValidator.new(phase1_data: pipeline.phase_data(1)).valid?
        blocked!(:structure_invalid) unless valid
        counts['result_free'] = true
      end

      def check_populate(populate)
        blocked!(:populate_errors, count: populate['errors_count'].to_i, details: populate['errors'])
        collisions = Array(populate['collisions'])
        others = collisions.filter_map { |row| row['other_source'] }.uniq.map { |path| File.basename(path.to_s) }
        blocked!(:collisions, count: populate['collisions_count'].to_i, message: others.join(', '), details: others)
        parity = populate['parity'].is_a?(Hash) ? populate['parity'] : {}
        mismatched = Array(parity['mismatched_programs'])
        blocked!(:parity, count: mismatched.size, details: mismatched) if mismatched.any?
      end

      # '_meta.populate.relay_categories' (Phase5::DataIntegrator#relay_categories_report), both for review: the relays
      # left out of the staging (their category or gender is unknown: fixed, or left out of the commit by the operator's
      # confirmation) and the printed categories that the members' age sum does not fit.
      def check_relay_categories(populate)
        report = RelayCategoryReport.new(populate['relay_categories'])
        review!(:relay_category_unresolved, count: report.not_staged, message: report.not_staged_message, details: report.unresolved_details)
        review!(:relay_category_inconsistent, count: report.inconsistent, details: report.inconsistent_details)
      end

      def check_ambiguous_bindings(populate)
        details = Array(populate['ambiguous_bindings']).filter_map do |row|
          next unless row.is_a?(Hash)

          "program #{row['meeting_program_id']}, swimmer #{row['swimmer_id']}: staged #{Array(row['import_keys']).join(', ')}; " \
            "existing MIRs #{Array(row['mir_ids']).join(', ')}"
        end
        blocked!(:ambiguous_mir_bindings, count: populate['ambiguous_bindings_count'].to_i, details:)
        blocked!(:ambiguous_relay_bindings, count: populate['ambiguous_relay_bindings_count'].to_i,
                                            details: RelayBindingReport.ambiguous_details(populate))
        blocked!(:relay_swimmer_conflicts, count: populate['relay_swimmer_conflicts_count'].to_i,
                                           details: RelayBindingReport.swimmer_conflict_details(populate))
      end

      def check_staging # rubocop:disable Metrics/AbcSize
        staging = DataFix::StagingRows.load_staging_rows(pipeline.source_path)
        programs = Array(data['programs'])
        staged = staging[:mirs].size + staging[:mrrs].size
        blocked!(:nothing_staged) if staged.zero?
        if staged.positive?
          filter_data = DataFix::IssueDetector.load_filter_data(pipeline.source_path, staging)
          flagged = DataFix::IssueDetector.detect_programs_with_issues(programs, filter_data, staging)
          blocked!(:result_issues, count: flagged.size)
          twice = DataFix::SharedSwimmerIds.twice_in_a_program(staging[:mirs])
          blocked!(:swimmer_twice_in_program, count: twice.size, details: twice)
        end
        counts.merge!('programs' => programs.size, 'results' => staging[:mirs].size, 'relay_results' => staging[:mrrs].size,
                      'new_results' => staging[:mirs].count { |row| row.meeting_individual_result_id.nil? } +
                                       staging[:mrrs].count { |row| row.meeting_relay_result_id.nil? })
      end

      def check_preflight
        preflight = Import::CommitPreflight.new(pipeline:).call
        @preflight_error_codes = preflight.errors.to_set { |row| row[:code].to_s }
        preflight.errors.each { |row| preflight_issue!(:blocked, row) unless PREFLIGHT_LISTED_ELSEWHERE.include?(row[:code].to_s) }
        preflight.warnings.each { |row| preflight_issue!(:info, row) }
      end

      def preflight_issue!(level, row)
        issue!(:"preflight_#{row[:code]}", level, message: row[:message], count: [row[:count].to_i, 1].max)
      end

      # The overwrite actions that act with the current modes ('overwrite_selected', review): corrections with
      # correction on, deletions with purge on. Corrections marked while correction is off stay a review item
      # ('overwrite_correction_inactive': the source rows are then created next to the old ones); deletions marked
      # while purge is off are inert (the default deletions of provable duplicates): an info line only
      # ('overwrite_deletions_inactive'), so the operator still sees them.
      # (a malformed overwrite block reads as none here: check_preflight already blocks it as 'overwrite_snapshot_invalid')
      def check_overwrite_and_verify(populate)
        overwrite = DataFix::OverwriteMetadata.readable_overwrite(meta['individual_result_overwrite'])
        check_overwrite_actions(overwrite) if overwrite
        partial = Array(populate.dig('auto_verify', 'partial')).size
        review!(:partial_duplicates, count: partial)
        counts['auto_verified'] = populate.dig('auto_verify', 'verified').to_i
      end

      def check_overwrite_actions(overwrite)
        actions = Array(overwrite.dig('snapshot', 'candidates')).map { |candidate| candidate['action'].to_s }
        corrections = actions.count('correct')
        deletions = actions.count('delete')
        correction = DataFix::OverwriteMetadata.correction_enabled?(overwrite)
        purge = DataFix::OverwriteMetadata.purge_enabled?(overwrite)
        review!(:overwrite_selected, count: (correction ? corrections : 0) + (purge ? deletions : 0))
        review!(:overwrite_correction_inactive, count: correction ? 0 : corrections)
        info!(:overwrite_deletions_inactive, count: purge ? 0 : deletions)
        counts['overwrite_deletions'] = purge ? deletions : 0
      end

      # '_meta.ranks' (Import::Phase5Steps::ProgramRanks, read through RankNotes) and the read-only stale check.
      def check_ranks
        notes = Import::Phase5Steps::RankNotes.new(meta[Import::Phase5Steps::RankNotes::META_KEY])
        recomputed = { count: notes.recomputed_count, details: notes.recomputed.map { |entry| rank_detail(entry) } }
        pdf_source? ? review!(:ranks_recomputed, **recomputed) : info!(:ranks_recomputed, **recomputed)
        review!(:ranks_unverified, count: notes.unverified_count, details: notes.unverified.map { |entry| unverified_detail(entry) })
        record_rank_counts(notes)
        # (the safety net: once the preflight blocked the stale ranks, the same issue is not listed twice)
        review!(:ranks_stale) if Array(@preflight_error_codes).exclude?('ranks_stale') && ranks_stale?
      end

      # The rank counts; the kept programs of a FINA/LEN source (official places, kept as printed) as an info line, never
      # a review item.
      def record_rank_counts(notes)
        info!(:ranks_kept, count: notes.kept_count)
        counts.merge!('ranks_recomputed' => notes.recomputed_count, 'ranks_unverified' => notes.unverified_count, 'ranks_kept' => notes.kept_count)
      end

      def pdf_source? = pipeline.source_json.dig('_meta', 'source') == 'pdf_profile'

      # "<program key>: NAME time printed → computed, ..." (relay programs prefixed with 'relay').
      def rank_detail(entry)
        rows = Array(entry['rows'])
        shown = rows.first(RANK_ROWS_SHOWN).map { |row| "#{row['name']} #{row['time']} #{row['printed']} → #{row['computed']}" }
        more = [entry['rows_count'].to_i, rows.size].max - shown.size
        shown << "+#{more}" if more.positive?
        "#{'relay ' if entry['relay']}#{entry['program_key']}: #{shown.join(', ')}"
      end

      def unverified_detail(entry)
        ids = Array(entry['missing_ids']).join(', ')
        "#{'relay ' if entry['relay']}#{entry['program_key']}: #{entry['missing_count'].to_i} valid DB result(s) not in the source (#{ids})"
      end

      # (a failing check never fails the verdict)
      def ranks_stale?
        Import::Phase5Steps::ProgramRanks.stale?(pipeline)
      rescue StandardError => e
        Rails.logger.warn("[DataFix::Verdicts::Phase5] rank check failed for #{pipeline.source_path}: #{e.class}: #{e.message}")
        false
      end
    end
  end
end

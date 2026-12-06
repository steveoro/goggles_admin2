# frozen_string_literal: true

module DataFix
  module Verdicts
    #
    # = DataFix::Verdicts::Phase5 (results)
    #
    # Blocked: populate errors; cross-source staging collisions ("waiting for <other> to be committed"); staged rows
    # differing from the source rows (parity); staged rows matching several existing results of the same swimmer in a
    # program (Import::Phase5Populator#bind_remaining_rows_by_swimmer!: 'ambiguous_mir_bindings', never bound);
    # programs flagged by DataFix::IssueDetector (today's Step 5 gate);
    # nothing staged for a result-bearing source; Import::CommitPreflight errors.
    # Review: overwrite mode with selected deletions; partial duplicate matches found by the auto-verify; programs
    # whose ranks could not be checked because the DB holds valid results the source lacks ('ranks_unverified');
    # ranks recomputed from the times for a PDF-extracted source ('_meta.source' 'pdf_profile': a rank that disagrees
    # with the times suggests a misread row; an info line for any other source); ranks out of date with the current
    # staging, bindings or overwrite actions ('ranks_stale', see Import::Phase5Steps::ProgramRanks.stale?).
    # The ranks are never "blocked".
    # A result-free source is clean when Phase 1 is structurally valid and nothing is staged.
    #
    class Phase5 < Base
      PHASE = 5
      # Programs named in the details of a rank issue (with at most RANK_ROWS_SHOWN rows each).
      RANK_ROWS_SHOWN = 3

      protected

      def check
        return check_result_free if pipeline.result_free?

        populate = meta['populate'].is_a?(Hash) ? meta['populate'] : {}
        check_populate(populate)
        check_ambiguous_bindings(populate)
        check_staging
        check_preflight
        check_overwrite_and_verify(populate)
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

      def check_ambiguous_bindings(populate)
        details = Array(populate['ambiguous_bindings']).filter_map do |row|
          next unless row.is_a?(Hash)

          "program #{row['meeting_program_id']}, swimmer #{row['swimmer_id']}: staged #{Array(row['import_keys']).join(', ')}; " \
            "existing MIRs #{Array(row['mir_ids']).join(', ')}"
        end
        blocked!(:ambiguous_mir_bindings, count: populate['ambiguous_bindings_count'].to_i, details:)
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
        end
        counts.merge!('programs' => programs.size, 'results' => staging[:mirs].size, 'relay_results' => staging[:mrrs].size,
                      'new_results' => staging[:mirs].count { |row| row.meeting_individual_result_id.nil? } +
                                       staging[:mrrs].count { |row| row.meeting_relay_result_id.nil? })
      end

      def check_preflight
        preflight = Import::CommitPreflight.new(pipeline:).call
        preflight.errors.each { |row| blocked!(:"preflight_#{row[:code]}", message: row[:message], count: [row[:count].to_i, 1].max) }
        preflight.warnings.each { |row| info!(:"preflight_#{row[:code]}", message: row[:message], count: [row[:count].to_i, 1].max) }
      end

      # (a malformed overwrite block reads as none here: check_preflight already blocks it as 'overwrite_snapshot_invalid')
      def check_overwrite_and_verify(populate)
        overwrite = DataFix::OverwriteMetadata.readable_overwrite(meta['individual_result_overwrite'])
        if overwrite
          candidates = Array(overwrite.dig('snapshot', 'candidates'))
          selected = candidates.count { |candidate| candidate['action'] != 'keep' }
          deletions = candidates.count { |candidate| candidate['action'] == 'delete' }
          review!(:overwrite_selected, count: selected)
          counts['overwrite_deletions'] = DataFix::OverwriteMetadata.purge_enabled?(overwrite) ? deletions : 0
        end
        partial = Array(populate.dig('auto_verify', 'partial')).size
        review!(:partial_duplicates, count: partial)
        counts['auto_verified'] = populate.dig('auto_verify', 'verified').to_i
      end

      # '_meta.ranks' (Import::Phase5Steps::ProgramRanks, read through RankNotes) and the read-only stale check.
      def check_ranks
        notes = Import::Phase5Steps::RankNotes.new(meta[Import::Phase5Steps::RankNotes::META_KEY])
        recomputed = { count: notes.recomputed_count, details: notes.recomputed.map { |entry| rank_detail(entry) } }
        pdf_source? ? review!(:ranks_recomputed, **recomputed) : info!(:ranks_recomputed, **recomputed)
        review!(:ranks_unverified, count: notes.unverified_count, details: notes.unverified.map { |entry| unverified_detail(entry) })
        counts.merge!('ranks_recomputed' => notes.recomputed_count, 'ranks_unverified' => notes.unverified_count)
        review!(:ranks_stale) if ranks_stale?
      end

      def pdf_source?
        pipeline.source_json.dig('_meta', 'source') == 'pdf_profile'
      end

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

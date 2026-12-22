# frozen_string_literal: true

module Import
  #
  # = Import::CommitPreflight
  #
  # Read-only checks run before a Phase 6 commit (modelled on Import::StructureValidator): it writes nothing and
  # returns +errors+ / +warnings+ (Hashes with :code, :message, :count, :phase, :details) for what today only
  # Import::Committers::Main finds while committing:
  #
  # - every Phase 5 program must find its event ("<session_order>-<event_key>") among the Phase 4 events
  #   committable under a Phase 1 session (Main skips the program otherwise);
  # - category and gender of every program resolvable; a relay program by Import::Committers::RelayPrograms, as Main
  #   reads it (nothing computes a relay category at commit any more: an unresolvable one is an error);
  # - no relay left out of the staging because its category or gender is unknown ('_meta.populate.relay_categories',
  #   Phase5::DataIntegrator#relay_categories_report: the commit would silently miss it), downgraded to a warning by
  #   +relays_ack+ (0.20.56: the operator confirmed the commit without those relays);
  # - the overwrite snapshot of the current version (DataFix::OverwriteMetadata.outdated_snapshot_error) and still valid
  #   (DataFix::IndividualResultOverwriteReconciler.commit_plan_for), its deletions and merge sources not referenced
  #   by a season score or a record (Import::Committers::ResultReferences): Main refuses all three before writing;
  # - the same for the relay overwrite snapshot ('_meta.relay_result_overwrite', DataFix::RelayResultOverwriteReconciler,
  #   Import::Committers::RelayResultReferences): Import::Committers::RelayOverwrite refuses all three before writing
  #   ('relay_overwrite_snapshot_outdated', 'relay_overwrite_snapshot_invalid', 'relay_overwrite_deletions_referenced');
  # - the FIN event id not linked to a calendar of ANOTHER meeting (Import::Committers::Calendar);
  # - EXACT-NAME check: every nil-id team (editable name or name) and nil-id swimmer (complete name + year +
  #   gender) that would be created is looked up in the local DB: a hit is an error ("would duplicate team 123;
  #   refresh matches"), downgraded to a warning by +create_anyway+ (the operator's explicit override);
  # - a team score whose team key has no Phase 2 team: warning;
  # - badge team changes (DataFix::BadgeTeamChange): a stored choice now stale, whatever its action, is an error (Main
  #   would refuse the commit: the swimmer goes back to Step 3), the unconfirmed ones a warning (their default action
  #   applies);
  # - individual results staged by older Phase 5 binding rules ('_meta.populate.binding_version' lower than
  #   Import::Phase5Populator::BINDING_VERSION): an error (rebuild phase 5);
  # - a PDF-extracted source written before the outcome markers ('_meta.writer_version' lower than
  #   PdfResults::Lt4Writer::WRITER_VERSION): an error (extract the PDF again);
  # - staged ranks out of date (Import::Phase5Steps::ProgramRanks.stale?): an error (rebuild phase 5);
  # - Phases 3 or 5 built with other team groups (DataFix::TeamAliases) than Phase 2 gives now: an error (rebuild them).
  #
  # Runs in the Phase 5 verdict, on the commit summary page and again at commit job start.
  #
  class CommitPreflight # rubocop:disable Metrics/ClassLength
    # The codes of the exact-name check, confirmed by +create_anyway+.
    EXACT_NAME_CODES = %w[existing_team_name existing_swimmer_name].freeze
    # The code of the relays left out of the staging, confirmed by +relays_ack+.
    RELAYS_NOT_STAGED = 'relays_not_staged'

    Result = Data.define(:errors, :warnings) do
      def ok? = errors.empty?

      # What the operator may confirm, already confirmed (a warning) or not (an error): the exact-name hits (true /
      # false) and the row of the relays left out (nil when none).
      def exact_names? = (errors + warnings).any? { |row| EXACT_NAME_CODES.include?(row[:code]) }
      def relays_left_out = (errors + warnings).find { |row| row[:code] == RELAYS_NOT_STAGED }

      # The errors no confirmation covers: the commit stays refused until they are fixed.
      def blocking_errors = errors.reject { |row| [*EXACT_NAME_CODES, RELAYS_NOT_STAGED].include?(row[:code]) }

      def to_h
        { 'errors' => errors.map { |row| row.transform_keys(&:to_s) }, 'warnings' => warnings.map { |row| row.transform_keys(&:to_s) } }
      end
    end

    GENDER_CODES = %w[M F X].freeze
    # The errors an operator may confirm on the commit summary: the keywords of #initialize, the names of the request
    # params and the keys stored on the commit report and on the rehearsal request.
    CONFIRMATIONS = %i[create_anyway relays_ack].freeze

    attr_reader :pipeline, :create_anyway, :relays_ack

    # { create_anyway:, relays_ack: } (true / false) read from the request params ('1') or from a stored Hash (true).
    def self.confirmations(values)
      CONFIRMATIONS.index_with { |key| %w[1 true].include?(values[key.to_s].to_s) }
    end

    # == Params
    # - pipeline: the DataFix::Pipeline of the source;
    # - create_anyway: true when the operator confirmed the creation of entities whose exact names already exist;
    # - relays_ack: true when the operator confirmed the commit without the relays Phase 5 left out.
    def initialize(pipeline:, create_anyway: false, relays_ack: false)
      @pipeline = pipeline
      @create_anyway = create_anyway
      @relays_ack = relays_ack
      @errors = []
      @warnings = []
    end

    def call # rubocop:disable Metrics/AbcSize
      check_fin_link
      check_exact_names
      check_badge_team_changes
      check_team_groups
      unless pipeline.result_free?
        check_programs
        check_relays_not_staged
        check_overwrite
        check_relay_overwrite
        check_versions
        check_ranks
        check_team_scores
      end
      Result.new(errors: @errors, warnings: @warnings)
    rescue StandardError => e
      Rails.logger.error("[Import::CommitPreflight] #{pipeline.source_path}: #{e.class}: #{e.message}")
      Result.new(errors: @errors + [entry(:preflight_failed, "#{e.class}: #{e.message}".truncate(300), phase: 5)], warnings: @warnings)
    end

    # Nil-id teams and swimmers whose exact name exists in the local DB ({ teams: [...], swimmers: [...] }).
    def exact_name_hits
      @exact_name_hits ||= { teams: team_name_hits, swimmers: swimmer_name_hits }
    end

    private

    def entry(code, message, count: 1, phase: nil, details: nil)
      { code: code.to_s, message:, count:, phase:, details: Array(details).first(20).presence }.compact
    end

    def error!(...) = @errors << entry(...)
    def warning!(...) = @warnings << entry(...)

    def phase1 = pipeline.phase_data(1)
    def phase2 = pipeline.phase_data(2)
    def phase3 = pipeline.phase_data(3)
    def phase4 = pipeline.phase_data(4)
    def phase5 = pipeline.phase_data(5)

    def check_fin_link
      fin_event_id = FINEventId.of_source(phase1) # (FIN URLs, else the 'fin_event_id' of a linked provider crawl, 0.20.30)
      return if fin_event_id.blank? || phase1['season_id'].blank?

      row = GogglesDb::Calendar.where(season_id: phase1['season_id'], results_code: fin_event_id).first
      return if row.nil? || row.meeting_id.nil? || row.meeting_id == phase1['id'].to_i

      error!(:fin_link_conflict, "FIN event #{fin_event_id} is already linked to meeting #{row.meeting_id} (calendar #{row.id})", phase: 1)
    end

    # (F5, review of 0.20.36) Phases 3 and 5 built with other team groups (DataFix::TeamAliases) than Phase 2 gives now:
    # the commit would put a club's results on another team, or roll back on swimmer keys Phase 3 no longer has.
    def check_team_groups
      phases = [3, 5].select { |phase| pipeline.phase_exists?(phase) && pipeline.stale?(phase).any? { |reason| reason['key'] == 'p2_aliases' } }
      return if phases.empty?

      error!(:team_groups_outdated, "phases #{phases.join(' and ')} were built with other team groups than Step 2 gives now " \
                                    '(a team printed two ways): build them again', phase: phases.first)
    end

    def check_exact_names # rubocop:disable Metrics/AbcSize
      hits = exact_name_hits
      report = create_anyway ? method(:warning!) : method(:error!)
      if hits[:teams].any?
        report.call(:existing_team_name, hits[:teams].map { |hit| "#{hit['name']} (team #{hit['id']})" }.first(5).join(', '),
                    count: hits[:teams].size, phase: 2, details: hits[:teams])
      end
      return if hits[:swimmers].empty?

      report.call(:existing_swimmer_name, hits[:swimmers].map { |hit| "#{hit['name']} (swimmer #{hit['id']})" }.first(5).join(', '),
                  count: hits[:swimmers].size, phase: 3, details: hits[:swimmers])
    end

    # (one query for all the new teams; MySQL compares the names case-insensitively; 0.20.42: an alias key of a group
    # bound to a DB team is left out, the commit creates nothing for it (DataFix::TeamAliases); the alias keys of a new
    # group are looked up, a DB team named as one of them is the club the commit would create twice)
    def team_name_hits # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
      aliases = DataFix::TeamAliases.aliases(Array(phase2['teams']))
      bound_keys = Array(phase2['teams']).select { |team| team['team_id'].present? }.to_set { |team| team['key'] }
      candidates = Array(phase2['teams']).filter_map do |team|
        next if team['team_id'].present? || bound_keys.include?(aliases[team['key']])

        names = [team['editable_name'], team['name']].compact_blank.map { |name| name.to_s.strip }.uniq
        [team, names] if names.any?
      end
      return [] if candidates.empty?

      all_names = candidates.flat_map(&:last).uniq
      rows = GogglesDb::Team.where(editable_name: all_names).or(GogglesDb::Team.where(name: all_names)).order(:id)
                            .pluck(:id, :editable_name, :name)
      candidates.filter_map do |team, names|
        wanted = names.to_set(&:downcase)
        hit = rows.find { |_id, editable, name| wanted.include?(editable.to_s.downcase) || wanted.include?(name.to_s.downcase) }
        { 'key' => team['key'], 'name' => names.first, 'id' => hit.first } if hit
      end
    end

    # (one query for all the new swimmers: same complete name, year of birth and gender)
    def swimmer_name_hits # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
      candidates = Array(phase3['swimmers']).select do |swimmer|
        swimmer['swimmer_id'].blank? && swimmer['complete_name'].present? && swimmer['year_of_birth'].to_i.positive?
      end
      return [] if candidates.empty?

      gender_ids = GogglesDb::GenderType.all.to_h { |gender| [gender.code.to_s.upcase, gender.id] }
      rows = GogglesDb::Swimmer.where(complete_name: candidates.map { |swimmer| swimmer['complete_name'].to_s.strip }.uniq)
                               .order(:id).pluck(:id, :complete_name, :year_of_birth, :gender_type_id)
      candidates.filter_map do |swimmer|
        gender_id = gender_ids[swimmer['gender_type_code'].to_s.upcase]
        hit = rows.find do |_id, name, year, gender|
          name.to_s.casecmp?(swimmer['complete_name'].to_s.strip) && year.to_i == swimmer['year_of_birth'].to_i &&
            (gender_id.nil? || gender == gender_id)
        end
        { 'key' => swimmer['key'], 'name' => swimmer['complete_name'], 'id' => hit.first } if hit
      end
    end

    # Phase 4 lookup keys committable by Main (events under a Phase 1 session).
    def committable_event_keys
      session_orders = Array(phase1['meeting_session']).each_with_index.to_set { |session, index| (session['session_order'] || (index + 1)).to_i }
      Array(phase4['sessions']).each_with_object(Set.new) do |session, keys|
        next unless session_orders.include?(session['session_order'].to_i)

        Array(session['events']).each do |event|
          keys << "#{event['session_order'] || session['session_order']}-#{event['key']}"
        end
      end
    end

    def check_programs
      keys = committable_event_keys
      programs = Array(phase5['programs'])
      missing = programs.reject { |program| keys.include?("#{program['session_order']}-#{program['event_key']}") }
      if missing.any?
        error!(:program_event_missing, "#{missing.size} program(s) without a Phase 4 event", count: missing.size, phase: 4,
                                                                                             details: missing.map do |program|
                                                                                               "#{program['session_order']}-#{program['event_key']}"
                                                                                             end.uniq)
      end

      check_program_categories(programs)
    end

    def check_program_categories(programs)
      cache = pipeline.categories_cache
      relays, individuals = programs.partition { |program| program['relay'] == true }
      unresolved = individuals.reject { |program| category_resolvable?(cache, program['category_code']) }
      error!(:category_unresolved, unresolved.pluck('category_code').uniq.join(', '), count: unresolved.size, phase: 5) if unresolved.any?
      check_relay_program_categories(relays, cache)

      bad_gender = programs.reject { |program| GENDER_CODES.include?(program['gender_code'].to_s.upcase.first) }
      error!(:gender_unresolved, nil, count: bad_gender.size, phase: 5) if bad_gender.any?
    end

    # The relay programs whose category is not a relay category of the season, read as the commit reads it
    # (Import::Committers::RelayPrograms#category_type_for: Main refuses such a program before writing anything).
    def check_relay_program_categories(relays, cache)
      relay_programs = Import::Committers::RelayPrograms.new(season_id: pipeline.season&.id, categories_cache: cache)
      unresolved = relays.reject { |program| relay_programs.category_type_for(program['category_code']) }
      return if unresolved.empty?

      error!(:relay_category_unresolved, relay_programs.preflight_errors(unresolved).first, count: unresolved.size, phase: 5,
                                                                                            details: unresolved.pluck('category_code').uniq)
    end

    def category_resolvable?(cache, code)
      return false if code.blank?
      return true if cache&.[](code)

      GogglesDb::CategoryType.exists?(code:, season_id: pipeline.season&.id)
    end

    # The relays Phase 5 left out of the staging because their category or gender is unknown (Import::RelayCategory,
    # Import::RelayGender): the commit would miss them without a word, so it asks for the operator's confirmation
    # (+relays_ack+). A FICR crawl may give relays with a team and a time only: nothing in the source can fix those.
    def check_relays_not_staged
      report = pipeline.phase_meta(5).dig('populate', 'relay_categories')
      count = report.is_a?(Hash) ? report['not_staged'].to_i : 0
      return unless count.positive?

      details = Array(report['unresolved_relays']).filter_map do |relay|
        "#{relay['program_key']} #{relay['team']} #{relay['timing']} (#{relay['reason']} unknown)".squish if relay.is_a?(Hash)
      end
      left_out = "#{count} relay(s) left out of Step 5 (category or gender unknown)"
      return warning!(:relays_not_staged, "#{left_out}: not saved, as confirmed", count:, phase: 5, details:) if relays_ack

      error!(:relays_not_staged, "#{left_out}: confirm the commit without them, or fix them (the result PDF, or the category / the " \
                                 "members' gender in the source or in Step 3) and rebuild Step 5", count:, phase: 5, details:)
    end

    # The individual-result overwrite block, checked as Import::Committers::Main checks it before writing (only with
    # correction or purge on): a snapshot older than the current version is refused (its default actions are not the
    # current ones: Step 5 or the commit summary rebuild it), then the plan is built (a stale or malformed snapshot is
    # refused) and the results it deletes or merges away must not be referenced.
    def check_overwrite
      raw_overwrite = pipeline.phase_meta(5)['individual_result_overwrite']
      overwrite = raw_overwrite.is_a?(Hash) ? DataFix::OverwriteMetadata.normalize_overwrite(raw_overwrite) : nil
      correction_enabled = DataFix::OverwriteMetadata.correction_enabled?(overwrite)
      purge_enabled = DataFix::OverwriteMetadata.purge_enabled?(overwrite)
      return unless overwrite.is_a?(Hash) && (correction_enabled || purge_enabled)

      outdated = DataFix::OverwriteMetadata.outdated_snapshot_error(raw_overwrite)
      return error!(:overwrite_snapshot_outdated, outdated, phase: 5) if outdated

      plan = overwrite_plan(overwrite, correction_enabled:, purge_enabled:)
      check_overwrite_references(plan)
      overwrite_warnings(overwrite, plan)
    rescue ArgumentError => e
      error!(:overwrite_snapshot_invalid, e.message, phase: 5)
    end

    # Results the plan deletes or merges away that a season score or a record still references
    # (Import::Committers::ResultReferences): Main would refuse the commit, and roll it back.
    def check_overwrite_references(plan)
      referenced = Import::Committers::ResultReferences.counts(Array(plan['delete_ids']) + plan['merge_targets'].to_h.keys).keys.sort
      return if referenced.empty?

      error!(:overwrite_deletions_referenced, Import::Committers::ResultReferences.error_message(referenced),
             count: referenced.size, phase: 5, details: referenced)
    end

    def overwrite_plan(overwrite, correction_enabled:, purge_enabled:)
      DataFix::IndividualResultOverwriteReconciler.commit_plan_for(
        meeting_id: phase1['id'] || phase1['meeting_id'],
        import_rows: GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: pipeline.source_path).to_a,
        snapshot: overwrite['snapshot'],
        correction_enabled:,
        purge_enabled:
      )
    end

    def overwrite_warnings(overwrite, plan)
      timing_changes = Array(plan['reassign_targets'].values).count { |target| target['timing_exact'] == false }
      warning!(:overwrite_timing_corrections, 'category corrections will replace stale laps', count: timing_changes, phase: 5) if timing_changes.positive?
      candidates = Array(overwrite.dig('snapshot', 'candidates'))
      warn_inactive_deletions(candidates, plan)
      review_rows = candidates.count { |candidate| candidate['review_required'] == true || candidate['target_state'] == 'target_conflict' }
      return unless review_rows.positive?

      warning!(:overwrite_review_required, 'reconciliation rows require manual review', count: review_rows, phase: 5)
    end

    def warn_inactive_deletions(candidates, plan)
      inactive = candidates.count { |candidate| candidate['action'] == 'delete' } - plan['delete_ids'].size - plan['merge_targets'].size
      return unless inactive.positive?

      warning!(:overwrite_purge_inactive, 'rows marked for deletion are inactive because purge mode is off', count: inactive, phase: 5)
    end

    # The relay-result overwrite block, checked as Import::Committers::RelayOverwrite#prepare! checks it before writing
    # (only with correction or purge on): an outdated snapshot is refused, then the plan is built (a stale or malformed
    # snapshot is refused) and the relays it deletes or merges away must not be referenced. Warnings: the rows to review
    # and the deletions inert while purge is off.
    def check_relay_overwrite
      key = DataFix::OverwriteMetadata::RELAY_META_KEY
      raw = pipeline.phase_meta(5)[key]
      overwrite = raw.is_a?(Hash) ? DataFix::OverwriteMetadata.normalize_overwrite(raw, key:) : nil
      correction_enabled = DataFix::OverwriteMetadata.correction_enabled?(overwrite)
      purge_enabled = DataFix::OverwriteMetadata.purge_enabled?(overwrite)
      return unless overwrite.is_a?(Hash) && (correction_enabled || purge_enabled)

      outdated = DataFix::OverwriteMetadata.outdated_snapshot_error(raw, key:)
      return error!(:relay_overwrite_snapshot_outdated, outdated, phase: 5) if outdated

      plan = DataFix::RelayResultOverwriteReconciler.commit_plan_for(
        meeting_id: phase1['id'] || phase1['meeting_id'], import_rows: DataFix::RelayResultOverwriteReconciler.staged_rows(pipeline.source_path),
        snapshot: overwrite['snapshot'], correction_enabled:, purge_enabled:
      )
      check_relay_overwrite_references(plan)
      relay_overwrite_warnings(overwrite, plan)
    rescue ArgumentError => e
      error!(:relay_overwrite_snapshot_invalid, e.message, phase: 5)
    end

    def check_relay_overwrite_references(plan)
      referenced = Import::Committers::RelayResultReferences.counts(Array(plan['delete_ids']) + plan['merge_targets'].to_h.keys).keys.sort
      return if referenced.empty?

      error!(:relay_overwrite_deletions_referenced, Import::Committers::RelayResultReferences.error_message(referenced),
             count: referenced.size, phase: 5, details: referenced)
    end

    def relay_overwrite_warnings(overwrite, plan)
      candidates = Array(overwrite.dig('snapshot', 'candidates'))
      inactive = candidates.count { |candidate| candidate['action'] == 'delete' } - plan['delete_ids'].size - plan['merge_targets'].size
      warning!(:relay_overwrite_purge_inactive, 'relays marked for deletion are inactive because purge mode is off', count: inactive, phase: 5) if inactive.positive?
      review_rows = candidates.count { |candidate| candidate['review_required'] == true || candidate['target_state'] == 'target_conflict' }
      warning!(:relay_overwrite_review_required, 'relay reconciliation rows require manual review', count: review_rows, phase: 5) if review_rows.positive?
    end

    # Stored choices made stale, whatever their action (error, as Import::Committers::Main refuses them: the operator
    # decided on other facts, the default never replaces such a choice) and team changes without a choice (warning:
    # the default action applies at commit; the stale choices are not counted twice).
    def check_badge_team_changes
      detections = DataFix::BadgeTeamChange.for_pipeline(pipeline).values
      stale = detections.select { |detection| detection['choice_stale'] }
      if stale.any?
        error!(:badge_team_choice_stale, stale.pluck('swimmer_key').first(5).join(', '),
               count: stale.size, phase: 3, details: stale.pluck('swimmer_key'))
      end
      unconfirmed = detections.reject { |detection| detection['resolved'] || detection['choice_stale'] }
      return if unconfirmed.empty?

      warning!(:badge_team_changes_unconfirmed, 'team changes without a confirmed choice: the default action applies',
               count: unconfirmed.size, phase: 3, details: unconfirmed.pluck('swimmer_key'))
    end

    # Staged ranks out of date with the staging, the bindings or the overwrite actions (Import::Phase5Steps::ProgramRanks
    # .stale?, read-only): the commit would write ranks that do not fit the times. The Step 5 actions check the ranks
    # again by themselves; a rebuild of Step 5 always does. (Refused rather than refreshed here: the preflight writes
    # nothing, and the commit path never re-ranks.)
    def check_ranks
      return unless Import::Phase5Steps::ProgramRanks.stale?(pipeline)

      error!(:ranks_stale, 'ranks out of date with the current bindings or reconciliation actions: rebuild Step 5', phase: 5)
    end

    # The rules the staged rows and the source file were written with.
    def check_versions
      check_staging_version
      check_pdf_extraction
    end

    def check_staging_version
      return unless pipeline.staging_rules_stale?(5)

      populate = pipeline.phase_meta(5)['populate']
      version = populate.is_a?(Hash) ? populate['binding_version'].to_i : 0
      error!(:staging_outdated, "individual results staged with binding rules v#{version}, current v#{Import::Phase5Populator::BINDING_VERSION}: " \
                                'rebuild phase 5', phase: 5)
    end

    # A result PDF extracted before the writer stored the printed outcome markers ('status' of each row): without them
    # a retired swimmer cannot be told from a no-show, and Import::ResultOutcome would store both as not disqualified.
    def check_pdf_extraction
      meta = pipeline.source_json['_meta']
      return unless PdfResults::Lt4Writer.outdated?(meta)

      error!(:pdf_extraction_outdated, "result PDF extracted by writer v#{meta['writer_version'].to_i}, " \
                                       "current v#{PdfResults::Lt4Writer::WRITER_VERSION}: extract the PDF again", phase: 5)
    end

    def check_team_scores
      team_keys = Array(phase2['teams']).to_set { |team| team['key'] }
      orphans = Array(phase2['team_scores']).reject { |score| team_keys.include?(score['team_key']) }
      warning!(:team_score_without_team, orphans.pluck('team_key').first(5).join(', '), count: orphans.size, phase: 2) if orphans.any?
    end
  end
end

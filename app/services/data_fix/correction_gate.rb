# frozen_string_literal: true

module DataFix
  #
  # = DataFix::CorrectionGate
  #
  # Read-only check of a re-import from a result PDF over a meeting already in the DB, before the operator commits it:
  # it compares the plan of the commit (the Phase 5 staging rows, the overwrite reconciler's plan, the Phase 2-3
  # entities) with the independent report of PdfResults::DbComparison (the PDF against the DB), so that the commit
  # does what the report expects and nothing else: an unexpected create is a duplicate, an unexpected delete is lost
  # data.
  #
  # == Checks (CHECKS, in this order; each one Problem.check with its offending rows)
  # - 'meeting': the Phase 1 meeting is the meeting checked, and the LT4 looks like that meeting (report check);
  # - 'verdict': the Phase 5 verdict is not blocked (nor failed, stale or unbuilt: the staging must be current);
  # - 'overwrite_plan': the reconcilers' commit plans (individual and relay) are readable (a stale or outdated snapshot
  #   is refused by the commit);
  # - 'individual_*' / 'relay_*': RowChecks (targets, creates, untouched, moves, teams) for each kind; the relays read
  #   their plan through RelayPlan (bound by id, corrected in place by the relay reconciler, or created);
  # - 'new_teams', 'badge_moves', 'new_swimmers': EntityChecks.
  #
  # == Not applicable (Result#status 'not_applicable', reason in NOT_APPLICABLE)
  # A source that is not a PDF extraction ('_meta.source' != 'pdf_profile'), a result-free source, a source without
  # its five phase files, a new meeting (no Phase 1 meeting id) and a meeting with no result in the DB.
  #
  # == Read-only
  # Nothing is written: the verdict comes from DataFix::Pipeline#verdict (its ops cache, before anything else), then
  # every read runs inside ActiveRecord::Base.while_preventing_writes. .cached stores the Result in an ops snapshot
  # (Cache), keyed by the inputs' fingerprint. An error makes a failed gate (Result.error), never an exception.
  #
  # == Usage
  #   result = DataFix::CorrectionGate.new(pipeline:).call          # meeting: the Phase 1 one
  #   result = DataFix::CorrectionGate.new(pipeline:, meeting_id: 20147).call
  #   result = DataFix::CorrectionGate.cached(pipeline:)            # the commit summary card and the Commit click
  #   result.pass?; result.failed_checks; result.outcome
  #
  class CorrectionGate
    NOT_APPLICABLE = %w[not_pdf_source result_free not_prepared new_meeting no_results].freeze
    FAILING_VERDICTS = %w[blocked failed stale unbuilt].freeze
    # Issue levels of a verdict named by a failed 'verdict' check.
    FAILING_LEVELS = %w[blocked stale].freeze
    KIND_CHECKS = %w[targets creates untouched moves teams].freeze
    CHECKS = (%w[meeting verdict overwrite_plan] + %w[individual relay].product(KIND_CHECKS).map { |kind, check| "#{kind}_#{check}" } +
              %w[new_teams badge_moves new_swimmers]).freeze
    # Version of the rules (part of the cache fingerprint).
    VERSION = 1

    attr_reader :pipeline, :meeting_id

    # The Result of +pipeline+, from the ops cache when its inputs did not change (not applicable: never cached).
    def self.cached(pipeline:, meeting_id: nil, refresh: false)
      gate = new(pipeline:, meeting_id:)
      reason = gate.not_applicable_reason
      return Result.not_applicable(reason, meeting_id: gate.meeting_id) if reason

      Cache.new(gate).fetch(refresh:) { gate.call }
    end

    # +meeting_id+: the meeting to check (default: the Phase 1 meeting); +comparison+: the report builder (specs).
    def initialize(pipeline:, meeting_id: nil, comparison: PdfResults::DbComparison)
      @pipeline = pipeline
      phase1 = pipeline.phase_data(1)
      @phase1_meeting_id = (phase1['id'] || phase1['meeting_id']).to_i.nonzero?
      @meeting_id = (meeting_id.presence || @phase1_meeting_id)&.to_i
      @comparison = comparison
    end

    def call
      reason = not_applicable_reason
      return Result.not_applicable(reason, meeting_id:) if reason

      verdict = pipeline.verdict(5)
      ActiveRecord::Base.while_preventing_writes { evaluate(verdict) }
    rescue StandardError => e
      Rails.logger.error("[DataFix::CorrectionGate] #{pipeline.source_path}: #{e.class}: #{e.message}")
      Result.error("#{e.class}: #{e.message}", meeting_id:)
    end

    # One of NOT_APPLICABLE, or nil when the gate applies.
    def not_applicable_reason
      return 'not_pdf_source' unless pipeline.source_json.dig('_meta', 'source') == 'pdf_profile'
      return 'result_free' if pipeline.result_free?
      return 'not_prepared' unless (1..5).all? { |phase| pipeline.phase_exists?(phase) }
      return 'new_meeting' unless meeting_id.to_i.positive?

      'no_results' unless db.results?
    end

    def db
      @db ||= DbIndex.new(meeting_id)
    end

    private

    def evaluate(verdict)
      report = @comparison.call(lt4_path: pipeline.source_path, meeting_id:)
      staged = Staged.new(pipeline.source_path)
      individual = RowChecks.new(kind: 'individual', report:, plan: individual_plan(staged), db: db.individuals)
      relays = RowChecks.new(kind: 'relay', report:, plan: relay_plan(staged), db: db.relays)
      entities = EntityChecks.new(pipeline:, allowed_keys: pdf_only_swimmer_keys(individual, staged), staged_keys: staged_swimmer_keys(staged))
      checks = head_checks(report, verdict, [individual.plan, relays.plan]) + individual.call + relays.call + entities.call
      Result.build(checks:, outcome: Outcome.build(individual:, relays:, staged:, entities:, lap_lengths: db.lap_lengths), meeting_id:)
    end

    def individual_plan(staged)
      IndividualPlan.new(staged.individuals, overwrite: pipeline.phase_meta(5)['individual_result_overwrite'], meeting_id: @phase1_meeting_id || meeting_id,
                                             import_rows: GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: pipeline.source_path).to_a)
    end

    def relay_plan(staged)
      RelayPlan.new(staged.relays, overwrite: pipeline.phase_meta(5)[DataFix::OverwriteMetadata::RELAY_META_KEY], meeting_id: @phase1_meeting_id || meeting_id,
                                   import_rows: DataFix::RelayResultOverwriteReconciler.staged_rows(pipeline.source_path))
    end

    def head_checks(report, verdict, plans)
      refused = plans.filter_map { |plan| Problem.row(:overwrite_plan_refused, detail: plan.error) if plan.error }
      [Problem.check('meeting', meeting_problems(report)), Problem.check('verdict', verdict_problems(verdict)),
       Problem.check('overwrite_plan', refused)]
    end

    def meeting_problems(report)
      list = []
      list << Problem.row(:meeting_mismatch, id: @phase1_meeting_id, detail: meeting_id.to_s) if @phase1_meeting_id != meeting_id
      check = report.meeting
      list << Problem.row(:lt4_mismatch, id: meeting_id, detail: [check[:lt4_fin_id], check[:lt4_date]].compact.join(' / ')) if check[:check] == 'mismatch'
      list
    end

    def verdict_problems(verdict)
      return [] unless FAILING_VERDICTS.include?(verdict.status)

      codes = verdict.issues.select { |issue| FAILING_LEVELS.include?(issue['level']) }.pluck('code').uniq
      [Problem.row(:"verdict_#{verdict.status}", detail: (codes.presence || [verdict.message]).compact.join(', '))]
    end

    # The swimmer keys whose every staged individual row is a created row only in the PDF (CreateMatch#matched), or
    # that appear only in created relay legs.
    def pdf_only_swimmer_keys(individual, staged)
      matched = individual.creates.matched.to_set { |row, _pdf| row[:import_key] }
      by_key = staged.individuals.group_by { |row| row[:swimmer_key] }
      staged_swimmer_keys(staged).select { |key| by_key.fetch(key, []).all? { |row| matched.include?(row[:import_key]) } }
    end

    def staged_swimmer_keys(staged)
      (staged.individuals.pluck(:swimmer_key) + staged.relay_legs_added.pluck(:swimmer_key)).compact.uniq
    end
  end
end

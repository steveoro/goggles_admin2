# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::Scoring
  #
  # Compares a candidate LT4 hash (e.g. extracted from a PDF) against a truth LT4 hash (e.g. a crawler file). No parsing
  # of any kind happens here.
  #
  # - Events are matched by event code alone ('100SL', '4X50MI'): the gender bucket of an event is no part of the key
  #   (the FICR crawler files every event as 'X', an extraction splits a mixed event by the gender of its swimmers).
  # - Individual results pair by swimmer name prefix + year of birth (Scoring::Comparer), relays by team; gender
  #   agreement is measured on its own.
  #
  # The report is a plain Hash: +:measures+ (name => { matched:, total:, no_truth:, pct:, status: }), +:missing+, +:extra+ and
  # +:mismatches+ (the first +limit+ of each; nil keeps them all; a mismatch names its +:measure+). A measure whose
  # truth side has no data has status +:not_scored+ (pct nil). For +:extra_results+ and +:relay_extra+ the 'matched'
  # count is the number of extra results and 'total' the candidate results (0% is good). A measure's +:no_truth+ counts
  # the pairs whose truth side has no value where the candidate has one (not compared: a crawl without ranks).
  #
  # Measures: result recall, extra results, final time, category, rank, gender, swimmer name (prefix, exact), team
  # (case and whitespace ignored), laps (cumulative times printed on both sides), laps recall (truth laps the candidate
  # has at all), DSQ flag (agreement), DSQ recall (truth disqualifications flagged), relay recall, extra relays, relay
  # time. The DSQ measures count relays too; the other non-relay measures count individual results only.
  #
  module Scoring
    SAMPLE_LIMIT = 20
    MEASURES = %i[
      result_recall extra_results final_time category rank gender name_prefix name_exact team laps laps_recall dsq dsq_recall
      relay_recall relay_extra relay_time
    ].freeze
    LABELS = {
      result_recall: 'Result recall', extra_results: 'Extra results', final_time: 'Final time exact', category: 'Category',
      rank: 'Rank', gender: 'Gender', name_prefix: 'Swimmer name (prefix)', name_exact: 'Swimmer name (exact)',
      team: 'Team (any case)', laps: 'Laps (cumulative)', laps_recall: 'Laps recall', dsq: 'DSQ flag', dsq_recall: 'DSQ recall',
      relay_recall: 'Relay recall', relay_extra: 'Extra relays', relay_time: 'Relay time exact'
    }.freeze
    # The targets of the plan against crawler truth (percent; docs/plans/pdf-geometry-extraction-plan.md, Verification).
    THRESHOLDS = {
      result_recall: 99.0, final_time: 99.5, category: 99.0, rank: 99.0, name_prefix: 99.0, name_exact: 90.0, team: 97.0,
      laps: 99.0, dsq_recall: 100.0
    }.freeze

    module_function

    # Scores +candidate+ against +truth+ (both parsed LT4 hashes with string keys). Returns the report Hash.
    # +limit+: how many missing / extra / mismatch samples to keep (nil: all).
    def call(candidate, truth, limit: SAMPLE_LIMIT)
      report = { measures: MEASURES.index_with { { matched: 0, total: 0, no_truth: 0 } }, missing: [], extra: [], mismatches: [] }
      cand_events = Entries.by_code(candidate)
      truth_events = Entries.by_code(truth)
      (truth_events.keys | cand_events.keys).each do |code|
        Comparer.new(report, code, limit:).call(cand_events.fetch(code, []), truth_events.fetch(code, []))
      end
      finish(report)
    end

    # A compact table string for +report+ (with the plan's target of each measure that has one).
    def format(report)
      lines = ["#{'Measure'.ljust(24)} #{'Matched'.rjust(9)} #{'Total'.rjust(9)} #{'%'.rjust(8)} #{'Target'.rjust(8)}"]
      report[:measures].each { |name, stat| lines << measure_line(name, stat) }
      append_samples(lines, 'Missing', report[:missing])
      append_samples(lines, 'Extra', report[:extra])
      append_samples(lines, 'Mismatches', report[:mismatches].map { |mm| mismatch_text(mm) })
      lines.join("\n")
    end

    def measure_line(name, stat)
      pct = stat[:status] == :not_scored ? 'n/s' : Kernel.format('%<pct>.2f', pct: stat[:pct])
      target = THRESHOLDS[name]
      flag = target && stat[:pct] && stat[:pct] < target ? ' below' : ''
      "#{LABELS.fetch(name, name.to_s).ljust(24)} #{stat[:matched].to_s.rjust(9)} #{stat[:total].to_s.rjust(9)} #{pct.rjust(8)} " \
        "#{(target ? ">= #{target}" : '').rjust(8)}#{flag}"
    end

    def mismatch_text(mism)
      "#{mism[:who]} #{mism[:field]}: truth=#{mism[:truth].inspect} candidate=#{mism[:candidate].inspect}"
    end

    def append_samples(lines, title, items)
      return if items.empty?

      lines << '' << "#{title} (first #{items.size}):"
      items.each { |item| lines << "  #{item}" }
    end

    def finish(report)
      report[:measures].each_value do |stat|
        scored = stat[:total].positive?
        stat[:status] = scored ? :scored : :not_scored
        stat[:pct] = scored ? (stat[:matched] * 100.0 / stat[:total]).round(2) : nil
      end
      report
    end

    private_class_method :measure_line, :mismatch_text, :append_samples, :finish
  end
end

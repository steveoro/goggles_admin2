# frozen_string_literal: true

module PdfResults
  module Scoring
    #
    # = PdfResults::Scoring::Comparer
    #
    # Scores the results of one event code (Entries) into a Scoring report:
    #
    # - individual results pair by swimmer: name prefix (either side may be truncated: FICR cuts names at 20 characters)
    #   and year of birth when both sides print one, whatever the gender bucket of their events; among several fits the
    #   same full name, then the same timing win. Gender agreement is a measure of its own (+:gender+);
    # - relays pair by relay name (the team when none is printed) or by team, prefix either way (a relay name may be
    #   truncated; FICR prints "CLUB L'AQUILA NUOTO 2" on the relay row, "CLUB L 'AQUILA NUOTO" as its team), the same
    #   timing winning among several fits; the relay category is no part of the key (the crawler files every relay of a
    #   FICR event under one category when its category filter fails) and is not scored;
    # - the DSQ measures count relays too; every other measure counts individual results only.
    #
    class Comparer
      Pairing = Data.define(:pairs, :extras, :missing)

      def initialize(report, code, limit:)
        @report = report
        @code = code
        @limit = limit
      end

      # +candidates+, +truths+: the entries of the code on each side.
      def call(candidates, truths)
        individual(candidates.reject { |entry| entry[:relay] }, truths.reject { |entry| entry[:relay] })
        relays(candidates.select { |entry| entry[:relay] }, truths.select { |entry| entry[:relay] })
      end

      private

      def individual(candidates, truths)
        pairing = pair_up(candidates, truths) { |cand, truth| same_swimmer?(cand, truth) }
        outcome(%i[result_recall extra_results], pairing, candidates, truths)
        pairing.pairs.each { |cand, truth| score_swimmer(cand, truth) }
      end

      def relays(candidates, truths)
        pairing = pair_up(candidates, truths, first: ->(cand, truth) { cand[:category] == truth[:category] }) { |cand, truth| same_relay?(cand, truth) }
        outcome(%i[relay_recall relay_extra], pairing, candidates, truths)
        pairing.pairs.each do |cand, truth|
          @who = "#{@code} #{truth[:label]}"
          compare(:relay_time, 'timing', truth[:time], cand[:time])
          score_dsq(cand, truth)
        end
      end

      # Tallies the recall and extra measures (+measures+: [recall, extra]) of +pairing+ and samples its misses.
      def outcome(measures, pairing, candidates, truths)
        recall, extra = measures
        tally(recall, pairing.pairs.size, truths.size)
        tally(extra, pairing.extras.size, candidates.size)
        sample(:missing, pairing.missing)
        sample(:extra, pairing.extras)
      end

      # Greedy pairing in candidate order; the block tells whether two entries are the same competitor. Among several
      # fits: the same name, then the same timing. With +first+ (a lambda of two entries), the pairs it also accepts are
      # made in a pass before the others (a relay of the same category before another relay of its team: GoAndSwim
      # prints a no-show relay the crawl leaves out).
      def pair_up(candidates, truths, first: nil, &same)
        remaining = truths.dup
        pairs = []
        rest = first ? candidates.reject { |cand| pick(cand, remaining, pairs) { |one, other| yield(one, other) && first.call(one, other) } } : candidates
        extras = rest.reject { |cand| pick(cand, remaining, pairs, &same) }
        Pairing.new(pairs:, extras:, missing: remaining)
      end

      # Pairs +cand+ with the best remaining truth the block accepts (moved from +remaining+ to +pairs+); => the pair or nil.
      def pick(cand, remaining, pairs)
        truth = remaining.select { |other| yield(cand, other) }.min_by { |other| [other[:name] == cand[:name] ? 0 : 1, other[:time] == cand[:time] ? 0 : 1] }
        truth && (pairs << [cand, remaining.delete(truth)]).last
      end

      def same_relay?(cand, truth) = prefix?(cand[:relay_key], truth[:relay_key]) || prefix?(cand[:team], truth[:team])

      def same_swimmer?(cand, truth)
        return false if cand[:year] && truth[:year] && cand[:year] != truth[:year]

        prefix?(cand[:name], truth[:name])
      end

      def prefix?(one, other)
        return false if one.empty? || other.empty?

        one.start_with?(other) || other.start_with?(one)
      end

      def score_swimmer(cand, truth)
        @who = "#{@code} #{truth[:label]}"
        { final_time: [:time, 'timing'], category: [:category, 'category'], rank: [:rank, 'rank'], team: [:team, 'team'],
          gender: [:gender, 'gender'] }.each do |measure, (key, field)|
          compare(measure, field, truth[key].presence, cand[key])
        end
        score_dsq(cand, truth)
        compare(:name_prefix, 'name', truth[:name], cand[:name], pass: prefix?(cand[:name], truth[:name]))
        compare(:name_exact, 'name', truth[:name], cand[:name])
        score_laps(cand, truth)
      end

      def score_dsq(cand, truth)
        compare(:dsq, 'disqualified', truth[:dsq], cand[:dsq])
        compare(:dsq_recall, 'disqualified', true, cand[:dsq]) if truth[:dsq]
      end

      # :laps compares the laps printed on both sides; :laps_recall counts the truth laps the candidate has at all; a
      # lap only the candidate has counts as +:no_truth+ of :laps (not compared).
      def score_laps(cand, truth)
        truth[:laps].each do |length, timing|
          present = cand[:laps].key?(length)
          compare(:laps_recall, "lap #{length}", timing, cand[:laps][length], pass: present)
          compare(:laps, "lap #{length}", timing, cand[:laps][length]) if present
        end
        cand[:laps].except(*truth[:laps].keys).each_value { |timing| no_truth(@report[:measures][:laps], timing) }
      end

      def tally(measure, matched, total)
        stat = @report[:measures][measure]
        stat[:matched] += matched
        stat[:total] += total
      end

      def sample(list, entries)
        entries.each { |entry| @report[list] << "#{@code}#{"|#{entry[:bucket]}" if entry[:bucket].present?} #{entry[:label]}" if room?(list) }
      end

      def room?(list) = @limit.nil? || @report[list].size < @limit

      # Scores one measure of the pair being scored (+@who+ names it) unless the truth side has no value (nil: counted as
      # +:no_truth+ when the candidate has one); +pass+ overrides equality.
      def compare(measure, field, truth_value, cand_value, pass: nil)
        stat = @report[:measures][measure]
        return no_truth(stat, cand_value) if truth_value.nil?

        stat[:total] += 1
        return stat[:matched] += 1 if pass.nil? ? truth_value == cand_value : pass

        @report[:mismatches] << { measure:, who: @who, field:, truth: truth_value, candidate: cand_value } if room?(:mismatches)
      end

      def no_truth(stat, cand_value)
        stat[:no_truth] += 1 unless cand_value.nil? || cand_value == ''
      end
    end
  end
end

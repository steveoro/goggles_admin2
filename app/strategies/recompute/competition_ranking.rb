# frozen_string_literal: true

module Recompute
  #
  # = Recompute::CompetitionRanking
  #
  # The one rank rule of the results of a meeting program, individual and relay alike:
  # - a result is valid for ranking when it is not disqualified, not out of race and has a time > 0 (the engine's
  #   +valid_for_ranking?+);
  # - the valid results are ranked by time: equal times share a rank and the next rank is skipped (1, 1, 3:
  #   "competition ranking");
  # - every other result (disqualified with or without a time, no time, out of race) has rank 0.
  #
  # A pure function, the rule in Ruby: used by Phase 5 (Import::Phase5Steps::RankAssigner,
  # Import::Phase5Steps::ProgramRanks: staged rows). The stored rows are checked and fixed with the same rule in SQL
  # (Recompute::WrongRanks: the Data health check 'results.ranks' and Recompute::Ranks, which builds the
  # 'ranks.recompute' script); spec/strategies/recompute/wrong_ranks_spec.rb keeps the two equal.
  #
  # == Usage
  #   Recompute::CompetitionRanking.call([[:a, 3010, true], [:b, 3010, true], [:c, 3100, true], [:d, 2900, false]])
  #   # => { a: 1, b: 1, c: 3, d: 0 }
  #
  #   Recompute::CompetitionRanking.for_rows(rows)   # => { row => rank } (rows with minutes, seconds, hundredths,
  #                                                  #    disqualified and, when present, out_of_race)
  #
  module CompetitionRanking
    module_function

    # == Params
    # - entries: Enumerable of [key, time in hundredths, valid flag] (a time <= 0 is never valid).
    # Returns { key => rank } (a key given twice keeps its last entry).
    def call(entries)
      normalized = entries.map { |key, time, valid| [key, time.to_i, valid ? time.to_i.positive? : false] }
      times = normalized.filter_map { |_key, time, valid| time if valid }.sort
      normalized.to_h { |key, time, valid| [key, valid ? times.bsearch_index { |other| other >= time } + 1 : 0] }
    end

    # { key => rank } of result-like rows; the key of a row is the row itself, or what the block returns for it.
    def for_rows(rows)
      call(rows.map { |row| entry_for(row, block_given? ? yield(row) : row) })
    end

    # [key, time in hundredths, valid flag] of a result-like row.
    def entry_for(row, key = row)
      time = hundredths_of(row)
      [key, time, valid_row?(row, time)]
    end

    # True for a row valid for ranking: not disqualified, not out of race (when the row knows it), time > 0.
    def valid_row?(row, time = hundredths_of(row))
      out_of_race = row.respond_to?(:out_of_race) && row.out_of_race
      !row.disqualified && !out_of_race && time.positive?
    end

    # Total time of a result-like row, in hundredths (nil parts count as 0).
    def hundredths_of(row)
      (row.minutes.to_i * 6000) + (row.seconds.to_i * 100) + row.hundredths.to_i
    end
  end
end

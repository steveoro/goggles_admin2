# frozen_string_literal: true

module PdfResults
  class Validation
    #
    # = PdfResults::Validation::RankScope
    #
    # What the printed ranks of a Records::Event count:
    #
    # - :category  the rank within category + gender (what Data-Fix stores): a "riepilogo" split by category
    #              (Lazio), or any listing of a single category;
    # - :heat      the position in the heat (FIN heat sheets without a summary listing);
    # - :event     the position within the whole event, across categories (and genders, in a "Master Mixed" event):
    #              a FIN summary listing without category sections (Calvino, Campania, Sardinia).
    #
    # Each scope partitions the ranked results (a readable rank and timing, no status): by category code + gender
    # (printed for the row, its category text or the event title; nil when unknown), by heat, or as a single part.
    # The score of a scope is the share of the ranked results that continue the ranking of their part: sorted by rank,
    # the first one is 1, each next one repeats the previous rank with the same time (a tie) or is the next number or
    # its position (competition "1 1 3" and dense "1 1 2" numbering both pass) with a time not better than the
    # previous one. Only the parts with a known key can agree (category code and gender; heat). The best score wins,
    # ties in the order above (a single-category, single-heat event stays :category); :event when nothing agrees (the
    # ranks are then recomputed); an event without ranked results is :category. Each result is judged against its
    # neighbour only: a misread time or a missing row costs one or two results, never the scope (the 'rank_order'
    # check then finds the misread time within the scope).
    #
    # The LT4 writer leaves out the printed rank of a :heat / :event event (marked "ranks": "heat" | "event"; a heat
    # position goes to 'heat_position') and Import::Phase5Populator ranks its staged rows by timing.
    #
    module RankScope
      SCOPES = %i[category heat event].freeze

      module_function

      # The scope (Symbol) of +event+ (a Records::Event); +entries+: its #ranked_entries, when already at hand.
      def call(event, entries: ranked_entries(event))
        return :category if entries.empty?

        scores = SCOPES.index_with { |scope| score(partition(entries, scope), scope) }
        best = SCOPES.max_by { |scope| [scores[scope], -SCOPES.index(scope)] }
        scores[best].positive? ? best : :event
      end

      # [{ rank:, time:, heat:, group:, result: }, ...] of the results with a readable rank and timing and no status.
      def ranked_entries(event)
        relay = event.relay == true || Lt4Writer::Values.event_info(event)&.dig(:relay) || false
        event_gender = Lt4Writer::Values.gender(event.gender, relay:)
        Array(event.results).filter_map do |result|
          rank = Tokens.rank(result.rank)
          time = Tokens.timing_hundredths(result.timing)
          next unless rank && time && Lt4Writer::Values.status(result).nil?

          { rank:, time:, heat: Lt4Writer::Values.text(result.heat), group: group_of(result, relay, event_gender), result: }
        end
      end

      # [category code, gender] of a result (both nil when unknown).
      def group_of(result, relay, event_gender)
        code, category_gender = Tokens.category_and_gender(result.category.to_s, relay:)
        gender = Lt4Writer::Values.gender(result.gender, relay:) || Lt4Writer::Values.gender(category_gender, relay:) || event_gender
        [code || Lt4Writer::Values.text(result.category), gender]
      end

      # The parts of +entries+ in +scope+ (Arrays of entries).
      def partition(entries, scope)
        case scope
        when :category then entries.group_by { |entry| entry[:group] }.values
        when :heat then entries.group_by { |entry| entry[:heat] }.values
        else [entries]
        end
      end

      # Share of the entries that continue the numbering of their part (0.0..1.0). A part
      # whose key is unknown never agrees: in the :category scope a category code or gender (printed category ranks
      # cannot be told from it, and Data-Fix needs the rank within category + gender), in the :heat scope a heat.
      def score(parts, scope = nil)
        total = parts.sum(&:size)
        parts.sum { |part| unknown_key?(part.first, scope) ? 0 : agreeing(part) }.fdiv(total)
      end

      def unknown_key?(entry, scope)
        case scope
        when :category then entry[:group].any?(&:nil?)
        when :heat then entry[:heat].nil?
        else false
        end
      end

      # Number of entries of +part+ that continue its numbering (see the module notes).
      def agreeing(part)
        sorted = part.sort_by { |entry| [entry[:rank], entry[:time]] }
        sorted.each_with_index.count do |entry, index|
          previous = sorted[index - 1] if index.positive?
          if previous.nil?
            entry[:rank] == 1
          elsif entry[:rank] == previous[:rank]
            entry[:time] == previous[:time]
          else
            [previous[:rank] + 1, index + 1].include?(entry[:rank]) && entry[:time] >= previous[:time]
          end
        end
      end
    end
  end
end

# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::ReportPairs
    #
    # The paired rows of a Report (plain data, symbol keys), one entry per Pairing::Pair, individual results first:
    #
    # - the PDF row: +:type+ ('individual' | 'relay'), +:event+, +:category+, +:gender+ (as printed, nil when the PDF
    #   prints none), +:name+ / +:year+ / +:swimmer_key+ (the LT4 swimmer key) or +:relay_name+, +:team+, +:time+
    #   (formatted, nil without a time), +:dsq+;
    # - the DB row it is paired with: +:mir_id+ | +:mrr_id+, +:program_id+ and +:db+ ({ category:, gender:,
    #   session_order:, time:, team: } of the DB row and its program);
    # - +:paired_by+: 'identity' (the names match exactly), 'prefix' (a name cut by the PDF, or longer in the PDF) or
    #   'time' (the final time, see Pairing);
    # - +:differences+: the fields of Tally::FIELDS whose difference is a real one, +:notes+ (only when present): the
    #   fields with a lower-severity note (e.g. a DSQ label, an unverified team).
    #
    module ReportPairs
      module_function

      # +pairs+: Pairing::Pair list; +differences+: Tally#differences (each one names its pair by +:mir_id+ / +:mrr_id+).
      def call(pairs, differences)
        index = differences.group_by { |diff| diff[:mrr_id] ? [:relay, diff[:mrr_id]] : [:individual, diff[:mir_id]] }
        pairs.map do |pair|
          diffs = index.fetch([pair.db[:relay] ? :relay : :individual, pair.db[:id]], [])
          entry(pair).merge(fields(diffs))
        end
      end

      def entry(pair)
        pdf = pair.pdf
        db = pair.db
        relay = db[:relay]
        head = { type: relay ? 'relay' : 'individual', event: db[:event], category: pdf[:category], gender: pdf[:gender] }
        who = relay ? { relay_name: pdf[:relay_name] } : { name: pdf[:name], year: pdf[:year], swimmer_key: pdf[:swimmer_key] }
        outcome = { team: pdf[:team], time: time(pdf[:time]), dsq: pdf[:dsq] }
        ids = { (relay ? :mrr_id : :mir_id) => db[:id], program_id: db[:program_id], db: db_side(db), paired_by: paired_by(pair) }
        head.merge(who, outcome, ids)
      end

      def db_side(db)
        { category: db[:category], gender: db[:gender], session_order: db[:session_order], time: time(db[:time]), team: db[:team] }
      end

      def paired_by(pair)
        return 'time' if pair.by == :time

        pair.name_match == :prefix ? 'prefix' : 'identity'
      end

      # { differences: [field, ...], notes: [field, ...] (only when some) } of the differences of one pair.
      def fields(diffs)
        notes, real = diffs.partition { |diff| diff[:kind] == 'note' }
        result = { differences: real.map { |diff| diff[:field].to_s }.uniq }
        result[:notes] = notes.map { |diff| diff[:field].to_s }.uniq if notes.any?
        result
      end

      def time(hundredths) = Lt4Writer::Laps.format_hundredths(hundredths)
    end
  end
end

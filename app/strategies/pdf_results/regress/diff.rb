# frozen_string_literal: true

module PdfResults
  module Regress
    #
    # = PdfResults::Regress::Diff
    #
    # A baseline summary of one PDF against the current one (Regress::Summary hashes; either may be nil: a PDF new or
    # gone). The order of the rows never matters:
    #
    # 1. equal rows cancel out, as multisets (a row read three times before and once now leaves two removed);
    # 2. the rest pair one-to-one, in order of appearance, by [event, gender, name, year], then by [event, year,
    #    timing] (both known: a name read differently), then by [event, name];
    # 3. a pair's changed fields are the Summary::ROW_KEYS whose values differ; pairs are grouped by the list of their
    #    changed fields, sorted ("rank, team"); what stays unpaired is removed or added.
    #
    # Also compared: the top-level values (HEADER_KEYS), the report counts (a count missing on one side is nil) and the
    # flags (a code missing on one side counts 0); only the ones that differ are kept, as [before, after].
    #
    module Diff
      HEADER_KEYS = %w[status profile profile_version message].freeze
      PAIR_KEYS = [
        ->(row) { [row['event'], row['gender'], row['name'], row['year']] },
        ->(row) { [row['event'], row['year'], row['timing']] if row['year'] && row['timing'] },
        ->(row) { [row['event'], row['name']] }
      ].freeze

      # - kind: :unchanged, :changed, :new (no baseline entry) or :gone (no current one);
      # - header, counts, flags: { key => [before, after] }, only the values that differ;
      # - changed: { "field, field" => [[before_row, after_row], ...] }; removed, added: rows.
      Result = Data.define(:kind, :header, :counts, :flags, :changed, :removed, :added)

      module_function

      def call(before, after)
        old = before || {}
        new = after || {}
        removed, added = cancel_equal(Array(old['rows']), Array(new['rows']))
        changed = pair!(removed, added)
        parts = { header: changes(old, new, HEADER_KEYS), counts: changes(old['counts'] || {}, new['counts'] || {}),
                  flags: flag_changes(old['flags'] || {}, new['flags'] || {}), changed:, removed:, added: }
        Result.new(kind: kind_of(before, after, parts), **parts)
      end

      def kind_of(before, after, parts)
        return :new if before.nil?
        return :gone if after.nil?

        parts.values.all?(&:empty?) ? :unchanged : :changed
      end

      # => [before rows left, after rows left] once every row present on both sides is taken out as many times as
      # it appears on both.
      def cancel_equal(before_rows, after_rows)
        common = before_rows.tally.to_h { |row, count| [row, [count, after_rows.count(row)].min] }
        [drop_counted(before_rows, common.dup), drop_counted(after_rows, common.dup)]
      end

      def drop_counted(rows, counts)
        rows.reject do |row|
          next false unless counts[row].to_i.positive?

          counts[row] -= 1
          true
        end
      end

      # Pairs +removed+ with +added+ (both changed in place: the paired rows leave them). => changed groups
      def pair!(removed, added)
        pairs = PAIR_KEYS.flat_map { |key| pair_by!(removed, added, key) }
        pairs.group_by { |old_row, new_row| changed_fields(old_row, new_row).sort.join(', ') }
      end

      def pair_by!(removed, added, key)
        index = Hash.new { |hash, k| hash[k] = [] }
        added.each { |row| (k = key.call(row)) && (index[k] << row) }
        pairs = removed.filter_map do |row|
          k = key.call(row)
          next unless k && index[k].any?

          [row, index[k].shift]
        end
        pairs.each do |old_row, new_row|
          removed.delete_at(removed.index { |row| row.equal?(old_row) })
          added.delete_at(added.index { |row| row.equal?(new_row) })
        end
        pairs
      end

      def changed_fields(old_row, new_row) = Summary::ROW_KEYS.reject { |field| old_row[field] == new_row[field] }

      def changes(old, new, keys = (old.keys | new.keys))
        keys.each_with_object({}) { |key, out| out[key] = [old[key], new[key]] unless old[key] == new[key] }
      end

      def flag_changes(old, new)
        (old.keys | new.keys).sort.each_with_object({}) do |code, out|
          out[code] = [old[code].to_i, new[code].to_i] unless old[code].to_i == new[code].to_i
        end
      end
    end
  end
end

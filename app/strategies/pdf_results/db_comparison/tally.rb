# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::Tally
    #
    # The counters and the differences of a comparison.
    #
    # - #fields: { field => { compared:, equal:, different:, not_compared: } } for every field of FIELDS (counted once
    #   per paired result; :laps, :relay_swimmers and :relay_legs once per result too, a result being "different"
    #   when any of its laps, members or legs differs);
    # - #details: per-lap, per-member and per-leg counts ({ compared:, equal:, different:, only_pdf:, only_db: });
    # - #differences: one Hash per difference: the pair context (see Checks#context) + +:field+, +:kind+
    #   ('difference', or 'note' for the lower-severity ones), +:pdf+, +:db+, an optional +:hint+ (a known convention
    #   that explains it) and, for laps / members / legs, +:details+ (the differing items).
    #
    class Tally
      FIELDS = %i[identity category gender rank timing disqualified dsq_notes out_of_race standard_points team laps
                  relay_swimmers relay_legs].freeze
      DETAILS = %i[laps relay_swimmers relay_legs].freeze

      attr_reader :fields, :details, :differences

      def initialize
        @fields = FIELDS.index_with { { compared: 0, equal: 0, different: 0, not_compared: 0 } }
        @details = DETAILS.index_with { { compared: 0, equal: 0, different: 0, only_pdf: 0, only_db: 0 } }
        @differences = []
      end

      def skip(field)
        @fields.fetch(field)[:not_compared] += 1
        nil
      end

      # Counts one comparison of +field+ and records a difference when the values are not equal.
      # +options+: +:equal+ (default: pdf == db), +:kind+ (default 'difference'), +:hint+ and any extra key of the
      # difference (e.g. +:details+, +:db_team_id+).
      def compare(field, context, pdf:, db:, **options)
        stat = @fields.fetch(field)
        stat[:compared] += 1
        return stat[:equal] += 1 if options.fetch(:equal) { pdf == db }

        stat[:different] += 1
        extra = options.except(:equal, :kind).compact
        @differences << context.compact.merge(field:, kind: options[:kind] || 'difference', pdf:, db:).merge(extra)
      end

      # Counts one result whose items (laps, members, legs) were compared; +issues+ are the differing ones.
      # +options+: +:pdf+, +:db+ (the item counts of each side), +:hint+.
      def compare_items(field, context, issues, **options)
        compare(field, context, pdf: options[:pdf], db: options[:db], equal: issues.empty?, hint: options[:hint], details: issues)
      end

      # Counts one item (lap, member, leg) of +group+: :equal, :different, :only_pdf or :only_db.
      def item(group, outcome)
        stat = @details.fetch(group)
        stat[:compared] += 1 if %i[equal different].include?(outcome)
        stat[outcome] += 1
      end
    end
  end
end

# frozen_string_literal: true

module Health
  module ResultChecks
    #
    # = Health::ResultChecks::Base
    #
    # Parent of the read-only result checks of the 'results' group that work on a whole season (or on a single meeting,
    # for Health::Checks::Results and DataFix::PostCommitChecks alike): one or two grouped SELECTs, no per-row loops.
    # A check returns one Row per meeting with something to report; the callers turn the rows into Health::Finding
    # objects (Health::Checks::Results) or into the commit report entries (DataFix::PostCommitChecks). The severity
    # of a row is decided here, by the check (see each class).
    #
    # == Subclass interface
    # - #rows => Array of Health::ResultChecks::Row (ordered by meeting id).
    #
    class Base
      # How many groups / ids a payload carries.
      MAX_ITEMS_IN_PAYLOAD = 20

      # One meeting with findings: +count+ (the number shown in the finding title), +severity+ ('error', 'warning' or
      # 'info'), +payload+ (String keys, JSON-able), +extra_args+ (more interpolation values of the finding title),
      # +title_key+ (the title text under 'health.checks.<key>', default 'finding').
      Row = Data.define(:meeting_id, :description, :count, :severity, :payload, :extra_args, :title_key) do
        def initialize(meeting_id:, description:, count:, severity:, payload:, extra_args: {}, title_key: 'finding')
          super
        end
      end

      # Joins from a result alias +r+ (+results_table+ with a meeting_program_id) up to its meeting +m+.
      PROGRAM_JOINS = <<~SQL.squish.freeze
        INNER JOIN meeting_programs mp ON mp.id = r.meeting_program_id
        INNER JOIN meeting_events me ON me.id = mp.meeting_event_id
        INNER JOIN meeting_sessions ms ON ms.id = me.meeting_session_id
        INNER JOIN meetings m ON m.id = ms.meeting_id
      SQL

      attr_reader :season_id, :meeting_id

      # == Params:
      # - season_id: the season to check;
      # - meeting_id: when given, only this meeting (of that season) is checked.
      def initialize(season_id:, meeting_id: nil)
        @season_id = season_id
        @meeting_id = meeting_id
      end

      def rows
        raise NotImplementedError, "#{self.class.name}#rows"
      end

      protected

      # Array of Hashes (String keys) of the SELECT; +binds+ replace the '?' of +sql+.
      def select_all(sql, *binds)
        connection = GogglesDb::Meeting.connection
        connection.select_all(GogglesDb::Meeting.sanitize_sql_array([sql, *binds])).to_a
      end

      # SQL condition (alias +m+ of the meetings table) limiting the check to the season, or to one meeting of it.
      def meeting_condition
        condition = GogglesDb::Meeting.sanitize_sql_array(['m.season_id = ?', season_id])
        meeting_id ? "#{condition} AND m.id = #{meeting_id.to_i}" : condition
      end

      # { meeting_id => description }
      def descriptions_of(ids)
        GogglesDb::Meeting.unscoped.where(id: ids).pluck(:id, :description).to_h
      end

      # SQL expression: total time of a result alias +r+ in hundredths.
      def total_sql = '(r.minutes * 6000 + r.seconds * 100 + r.hundredths)'

      # 'mm:ss.hh' of a time in hundredths.
      def timing_label(total)
        total = total.to_i
        format('%<m>d:%<s>02d.%<h>02d', m: total / 6000, s: (total % 6000) / 100, h: total % 100)
      end
    end
  end
end

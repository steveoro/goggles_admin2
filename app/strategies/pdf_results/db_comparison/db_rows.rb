# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::DbRows
    #
    # The committed results of one meeting as comparison entries (Hashes with symbol keys, see PdfRows for the
    # common keys), read with plain SELECTs (+unscoped+ + +pluck+: no model is instantiated, no default scope runs)
    # inside <tt>ActiveRecord::Base.while_preventing_writes</tt>: any write raises ActiveRecord::ReadOnlyError.
    #
    # - programs: event code (a relay code without its 'S' / 'M' prefix: 'M4X50SL' => '4X50SL', so that it matches
    #   the LT4 code), category code, gender code and session order of each meeting program (every entry carries
    #   them: +:event+, +:category+, +:gender+, +:session_order+);
    # - individual entries (+:id+ = MIR id): +:program_id+, +:swimmer_id+, +:name+ ("LAST FIRST"), +:names+ (the
    #   complete name, "last first" and "first last", for Names.match), +:year+, +:team_id+, +:team_names+, +:laps+
    #   ({ metres => { id:, cum: } }; the cumulative time from start, else the sum of the deltas);
    # - relay entries (+:id+ = MRR id): the same team keys, +:relay_code+ and +:legs+ ([{ order:, id: (MRS), swimmer_id:,
    #   name:, names:, year:, delta:, cum: }] by relay order). Relay sub-laps (relay_laps) are not read: an LT4 of a
    #   PDF carries one row per leg.
    #
    # A time of 0 is read as no time (nil), standard points of 0 as none.
    #
    class DbRows
      PROGRAM_JOINS = <<~SQL.squish
        JOIN meeting_events ON meeting_events.id = meeting_programs.meeting_event_id
        JOIN meeting_sessions ON meeting_sessions.id = meeting_events.meeting_session_id
        JOIN event_types ON event_types.id = meeting_events.event_type_id
        JOIN category_types ON category_types.id = meeting_programs.category_type_id
        JOIN gender_types ON gender_types.id = meeting_programs.gender_type_id
      SQL
      RESULT_COLUMNS = %i[id meeting_program_id team_id rank minutes seconds hundredths disqualified disqualification_notes
                          out_of_race standard_points].freeze
      LAP_COLUMNS = %i[id meeting_individual_result_id length_in_meters minutes seconds hundredths minutes_from_start
                       seconds_from_start hundredths_from_start].freeze
      LEG_COLUMNS = %i[id meeting_relay_result_id relay_order swimmer_id minutes seconds hundredths minutes_from_start
                       seconds_from_start hundredths_from_start].freeze
      NO_SWIMMER = { name: nil, names: [], year: nil }.freeze

      attr_reader :meeting, :individuals, :relays

      # Raises DbComparison::Error when the meeting does not exist.
      def initialize(meeting_id)
        ActiveRecord::Base.while_preventing_writes do
          @meeting = load_meeting(meeting_id.to_i)
          load_results
        end
      end

      # Hundredths from minutes, seconds, hundredths (nil when all zero).
      def self.hundredths(minutes, seconds, hundredths)
        total = (((minutes.to_i * 60) + seconds.to_i) * 100) + hundredths.to_i
        total.positive? ? total : nil
      end

      private

      def load_meeting(meeting_id)
        row = GogglesDb::Meeting.unscoped.where(id: meeting_id).pick(:id, :description, :header_date, :season_id)
        raise Error, "meeting #{meeting_id} not found" unless row

        id, description, date, season_id = row
        { id:, description:, date: date&.to_s, season_id:,
          results_code: GogglesDb::Calendar.unscoped.where(meeting_id: id).pick(:results_code).presence }
      end

      def load_results
        @programs = load_programs
        mirs = rows(GogglesDb::MeetingIndividualResult, RESULT_COLUMNS + [:swimmer_id], meeting_program_id: @programs.keys)
        mrrs = rows(GogglesDb::MeetingRelayResult, RESULT_COLUMNS + [:relay_code], meeting_program_id: @programs.keys)
        legs = load_legs(mrrs.pluck(:id))
        @swimmers = load_swimmers(mirs.pluck(:swimmer_id) | legs.values.flatten.pluck(:swimmer_id))
        @teams = load_teams(mirs.pluck(:team_id) | mrrs.pluck(:team_id))
        @individuals = individual_entries(mirs)
        @relays = mrrs.map { |mrr| relay(mrr, legs.fetch(mrr[:id], [])) }
      end

      def individual_entries(mirs)
        laps = load_laps(mirs.pluck(:id))
        mirs.map { |mir| individual(mir, laps.fetch(mir[:id], {})) }
      end

      # { MRR id => [MRS row, ...] }
      def load_legs(mrr_ids)
        rows(GogglesDb::MeetingRelaySwimmer, LEG_COLUMNS, meeting_relay_result_id: mrr_ids).group_by { |leg| leg[:meeting_relay_result_id] }
      end

      # { program id => { event:, relay:, category:, gender:, session_order: } }
      def load_programs
        GogglesDb::MeetingProgram.unscoped.joins(PROGRAM_JOINS).where(meeting_sessions: { meeting_id: @meeting[:id] })
                                 .pluck('meeting_programs.id', 'event_types.code', 'event_types.relay', 'category_types.code', 'gender_types.code',
                                        'meeting_sessions.session_order')
                                 .to_h { |values| program_entry(values) }
      end

      def program_entry(values)
        id, code, relay, category, gender, session_order = values
        [id, { event: code.to_s.sub(/\A[SM](?=\d+X)/, ''), relay: ActiveModel::Type::Boolean.new.cast(relay) == true,
               category: category.to_s.upcase, gender: gender.to_s.upcase, session_order: session_order&.to_i }]
      end

      # Plucked rows of +model+ as Hashes (ordered by id).
      def rows(model, columns, **conditions)
        return [] if conditions.values.first.blank?

        model.unscoped.where(**conditions).order(:id).pluck(*columns).map { |values| columns.zip(values).to_h }
      end

      def load_swimmers(ids)
        GogglesDb::Swimmer.unscoped.where(id: ids.compact).pluck(:id, :last_name, :first_name, :complete_name, :year_of_birth)
                          .to_h do |id, last, first, complete, year|
          [id, { name: "#{last} #{first}".squish, names: [complete, "#{last} #{first}", "#{first} #{last}"].compact_blank, year: }]
        end
      end

      def load_teams(ids)
        GogglesDb::Team.unscoped.where(id: ids.compact).pluck(:id, :name, :editable_name)
                       .to_h { |id, name, editable| [id, { team: name, team_names: [name, editable].compact_blank.uniq }] }
      end

      # { MIR id => { metres => { id:, cum: } } }
      def load_laps(mir_ids)
        rows(GogglesDb::Lap, LAP_COLUMNS, meeting_individual_result_id: mir_ids)
          .group_by { |lap| lap[:meeting_individual_result_id] }
          .transform_values { |laps| cumulative_laps(laps) }
      end

      def cumulative_laps(laps)
        previous = 0
        laps.sort_by { |lap| lap[:length_in_meters].to_i }.each_with_object({}) do |lap, memo|
          cum = from_start(lap) || (previous && delta(lap) && (previous + delta(lap)))
          memo[lap[:length_in_meters].to_i] = { id: lap[:id], cum: }
          previous = cum
        end
      end

      def from_start(row) = self.class.hundredths(row[:minutes_from_start], row[:seconds_from_start], row[:hundredths_from_start])

      def delta(row) = self.class.hundredths(row[:minutes], row[:seconds], row[:hundredths])

      # The keys common to a MIR and an MRR (+ the program's event, category and gender, + the team names).
      def outcome(row)
        program = @programs.fetch(row[:meeting_program_id])
        points = row[:standard_points].to_f
        {
          side: :db, uid: "db-#{program[:relay] ? 'mrr' : 'mir'}-#{row[:id]}", id: row[:id], program_id: row[:meeting_program_id],
          **program.slice(:event, :category, :gender, :session_order), team_id: row[:team_id], time: delta(row), rank: row[:rank].to_i,
          dsq: row[:disqualified] == true, notes: row[:disqualification_notes].to_s.squish.presence, out_of_race: row[:out_of_race] == true,
          points: (points if points.positive?)
        }.merge(@teams.fetch(row[:team_id], {}))
      end

      def individual(mir, laps)
        swimmer = @swimmers.fetch(mir[:swimmer_id], NO_SWIMMER)
        outcome(mir).merge(relay: false, swimmer_id: mir[:swimmer_id], **swimmer.slice(:name, :names, :year), laps:)
      end

      def relay(mrr, legs)
        outcome(mrr).merge(relay: true, relay_code: mrr[:relay_code].presence, legs: legs.sort_by { |leg| leg[:relay_order].to_i }.map { |leg| leg(leg) })
      end

      def leg(row)
        swimmer = @swimmers.fetch(row[:swimmer_id], NO_SWIMMER)
        { order: row[:relay_order].to_i, id: row[:id], swimmer_id: row[:swimmer_id], **swimmer.slice(:name, :names, :year), delta: delta(row),
          cum: from_start(row) }
      end
    end
  end
end

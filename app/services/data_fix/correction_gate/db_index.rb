# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::DbIndex
    #
    # The results committed in the DB for one meeting, read with plain SELECTs (+unscoped+ + +pluck+):
    # #individuals and #relays are { MIR / MRR id => { program_id:, event:, category:, gender:, session_order:,
    # team_id:, rank:, time:, dsq:, notes:, out_of_race:, points: } } (event, category and gender as in
    # PdfResults::DbComparison::DbRows: a relay event code without its 'S' / 'M' prefix); #lap_lengths the lengths of
    # the laps of each individual result.
    #
    class DbIndex
      COLUMNS = ['meeting_programs.id', 'event_types.code', 'category_types.code', 'gender_types.code', 'meeting_sessions.session_order'].freeze
      RESULT_COLUMNS = %w[id team_id rank minutes seconds hundredths disqualified disqualification_notes out_of_race standard_points].freeze

      attr_reader :meeting_id

      def initialize(meeting_id)
        @meeting_id = meeting_id.to_i
      end

      def individuals
        @individuals ||= load(GogglesDb::MeetingIndividualResult)
      end

      def relays
        @relays ||= load(GogglesDb::MeetingRelayResult)
      end

      # True when the meeting holds at least one individual or relay result.
      def results?
        individuals.any? || relays.any?
      end

      # { MIR id => Set of the lap lengths it holds } (individual results of the meeting with laps).
      def lap_lengths
        @lap_lengths ||= GogglesDb::Lap.unscoped.where(meeting_individual_result_id: individuals.keys)
                                       .pluck(:meeting_individual_result_id, :length_in_meters)
                                       .each_with_object(Hash.new { |hash, key| hash[key] = Set.new }) { |(id, length), map| map[id] << length.to_i }
      end

      private

      def load(model)
        table = model.table_name
        model.unscoped.joins("JOIN meeting_programs ON meeting_programs.id = #{table}.meeting_program_id")
             .joins(PdfResults::DbComparison::DbRows::PROGRAM_JOINS)
             .where(meeting_sessions: { meeting_id: })
             .pluck(*COLUMNS, *RESULT_COLUMNS.map { |column| "#{table}.#{column}" })
             .to_h { |values| entry(values) }
      end

      def entry(values)
        program_id, event, category, gender, session_order, id, team_id, rank, minutes, seconds, hundredths, dsq, notes, out_of_race, points = values
        [id, { program_id:, event: event.to_s.upcase.sub(/\A[SM](?=\d+X)/, ''), category: category.to_s.upcase, gender: gender.to_s.upcase,
               session_order: session_order&.to_i, team_id:, rank: rank.to_i, time: Staged.hundredths(minutes, seconds, hundredths),
               dsq: truthy?(dsq), notes: notes.to_s.squish.presence, out_of_race: truthy?(out_of_race),
               points: (points.to_f if points.to_f.positive?) }]
      end

      def truthy?(value) = ActiveModel::Type::Boolean.new.cast(value) == true
    end
  end
end

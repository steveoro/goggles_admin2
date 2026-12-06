# frozen_string_literal: true

module Import
  module Solvers
    #
    # = Import::Solvers::MeetingRoster
    #
    # The swimmers a Phase 3 row can only be, looked up by Import::Solvers::SwimmerSolver before its fuzzy search, so
    # that a re-import binds each printed swimmer to the swimmer the meeting already has, also when the source prints
    # the name cut (FICR result PDFs cut "LAST FIRST" at a fixed printed width: "MONDINELLI ALESSAND" for MONDINELLI
    # ALESSANDRO) or prints no gender.
    #
    # Two nets; the first one with a hit answers:
    # 1. :meeting, the swimmers with results (individual results or relay legs) in the DB meeting of the import (the
    #    Phase 1 meeting id), each with the team(s) of those results;
    # 2. :team, the swimmers with a badge of the row's team (Phase 2 team id) in the import season or the previous one
    #    (the teammate badge set of the solver), for first imports and swimmers new to the meeting.
    #
    # A candidate is a hit when it has the same year of birth and its complete name or "LAST FIRST" matches the printed
    # name by PdfResults::DbComparison::Names.match_one (the rule of the read-only "PDF against DB" report):
    # - :exact (accents, case and punctuation ignored);
    # - :prefix, only when the printed name is the stored one cut short (.shortened?) and either at least CUT_LENGTH
    #   characters long (a width cut; the FICR cuts of the 2026 PDFs measure 18 to 29) or, shorter, a word-boundary
    #   prefix ("CERIZZI PAOLO" / "CERIZZI PAOLO EROS") of the only swimmer of that year of the row's team in the
    #   meeting. A short prefix cut in the middle of a word ("ROSSI MARIA" / "ROSSI MARIANGELA") is never a hit.
    # With a resolved team the meeting net keeps only the swimmers of that team. Exact hits win over prefix hits.
    #
    # #resolve answers a Result: :bound (exactly one hit whose DB gender is the printed one, when printed), :ambiguous
    # (several hits, or one hit of the other gender: the row goes to review with the hits listed first) or :none (the
    # fuzzy search decides, as before).
    #
    class MeetingRoster
      Names = PdfResults::DbComparison::Names
      # Minimum length (normalised) of a printed name accepted as cut anywhere, also in the middle of a word.
      CUT_LENGTH = Names::CUT_LENGTH
      PROGRAM_JOINS = <<~SQL.squish
        JOIN meeting_events ON meeting_events.id = meeting_programs.meeting_event_id
        JOIN meeting_sessions ON meeting_sessions.id = meeting_events.meeting_session_id
      SQL
      SWIMMER_COLUMNS = %i[id last_name first_name complete_name year_of_birth gender_type_id].freeze

      Candidate = Data.define(:id, :last_name, :first_name, :complete_name, :year_of_birth, :gender_code, :team_ids)
      Hit = Data.define(:candidate, :name_match)

      #
      # = MeetingRoster::Result
      #
      # +status+ (:bound | :ambiguous | :none), +net+ (:meeting | :team), +hits+ (Hit list), +conflict+ (:several |
      # :gender, for :ambiguous).
      #
      Result = Data.define(:status, :net, :hits, :conflict) do
        def bound? = status == :bound

        def ambiguous? = status == :ambiguous

        # The Candidate of a bound result.
        def candidate = (hits.first&.candidate if bound?)

        # True when the bound swimmer's name is printed cut short.
        def name_cut? = bound? && hits.first.name_match == :prefix
      end
      NONE = Result.new(status: :none, net: nil, hits: [], conflict: nil)

      # True when +source+ is +stored+ cut short: once normalised (Names.norm) strictly shorter and the start of it,
      # spaces ignored or not ("MONDINELLI ALESSAND" / "MONDINELLI ALESSANDRO"). Also the never-shorten test of
      # Import::Committers::Swimmer.
      def self.shortened?(source, stored)
        short = Names.norm(source)
        long = Names.norm(stored)
        return false if short.empty? || short.length >= long.length

        long.start_with?(short) || long.delete(' ').start_with?(short.delete(' '))
      end

      # +meeting_id+: the DB meeting of the import (nil or 0 for a meeting still to create);
      # +team_badges+: callable, team id => badges of the team (with their swimmer), for the second net.
      def initialize(meeting_id:, team_badges:)
        @meeting_id = meeting_id.to_i
        @team_badges = team_badges
        @team_candidates = {}
      end

      # The Result for the printed +name+ ("LAST FIRST"), +year_of_birth+, +gender_code+ ('M' / 'F' / nil) and the
      # row's resolved +team_id+ (nil when the team is new or unknown).
      def resolve(name:, year_of_birth:, gender_code: nil, team_id: nil)
        year = year_of_birth.to_i
        return NONE if year <= 0 || Names.norm(name).empty?

        team_id = team_id.to_i.positive? ? team_id.to_i : nil
        hits = meeting_hits(name, year, team_id)
        return outcome(hits, :meeting, gender_code) if hits.any? || team_id.nil?

        outcome(hits_among(team_candidates(team_id).fetch(year, []), name, allow_short: false), :team, gender_code)
      end

      private

      def meeting_hits(name, year, team_id)
        pool = meeting_candidates.fetch(year, [])
        return hits_among(pool, name, allow_short: false) unless team_id

        pool = pool.select { |candidate| candidate.team_ids.include?(team_id) }
        hits_among(pool, name, allow_short: pool.one?)
      end

      # Hits of +name+ among +candidates+ (one per swimmer); the exact ones only when there are any.
      def hits_among(candidates, name, allow_short:)
        hits = candidates.filter_map { |candidate| hit_for(candidate, name, allow_short) }.uniq { |hit| hit.candidate.id }
        exact = hits.select { |hit| hit.name_match == :exact }
        exact.any? ? exact : hits
      end

      def hit_for(candidate, name, allow_short)
        kinds = [candidate.complete_name, "#{candidate.last_name} #{candidate.first_name}"].map do |stored|
          name_match(name, stored, allow_short)
        end
        return Hit.new(candidate:, name_match: :exact) if kinds.include?(:exact)

        Hit.new(candidate:, name_match: :prefix) if kinds.include?(:prefix)
      end

      # :exact, :prefix (accepted cut, see the class notes) or nil.
      def name_match(name, stored, allow_short)
        match = Names.match_one(name, stored)
        return match unless match == :prefix
        return unless self.class.shortened?(name, stored)

        :prefix if allow_short || Names.norm(name).length >= CUT_LENGTH
      end

      def outcome(hits, net, gender_code)
        return NONE if hits.empty?
        return Result.new(status: :ambiguous, net:, hits:, conflict: :several) unless hits.one?

        return Result.new(status: :ambiguous, net:, hits:, conflict: :gender) if gender_conflict?(hits.first.candidate, gender_code)

        Result.new(status: :bound, net:, hits:, conflict: nil)
      end

      # True when the source prints a gender and the DB swimmer has the other one.
      def gender_conflict?(candidate, gender_code)
        gender_code.present? && candidate.gender_code.present? && gender_code != candidate.gender_code
      end

      # == Nets

      # { year => [Candidate] } of the swimmers with results in the meeting (loaded once).
      def meeting_candidates
        @meeting_candidates ||= @meeting_id.positive? ? load_meeting_candidates : {}
      end

      def load_meeting_candidates
        program_ids = GogglesDb::MeetingProgram.unscoped.joins(PROGRAM_JOINS)
                                               .where(meeting_sessions: { meeting_id: @meeting_id }).pluck('meeting_programs.id')
        return {} if program_ids.empty?

        teams = meeting_team_ids(program_ids)
        swimmer_rows(teams.keys).map { |row| candidate(row, teams[row.first].to_a) }.group_by(&:year_of_birth)
      end

      # { swimmer id => Set of team ids } of the individual results and relay legs of the programs.
      def meeting_team_ids(program_ids)
        teams = Hash.new { |hash, key| hash[key] = Set.new }
        GogglesDb::MeetingIndividualResult.unscoped.where(meeting_program_id: program_ids)
                                          .pluck(:swimmer_id, :team_id).each { |swimmer_id, team_id| teams[swimmer_id] << team_id }
        relay_teams = GogglesDb::MeetingRelayResult.unscoped.where(meeting_program_id: program_ids).pluck(:id, :team_id).to_h
        GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: relay_teams.keys)
                                      .pluck(:swimmer_id, :meeting_relay_result_id)
                                      .each { |swimmer_id, relay_id| teams[swimmer_id] << relay_teams[relay_id] }
        teams.except(nil)
      end

      def swimmer_rows(ids)
        return [] if ids.empty?

        GogglesDb::Swimmer.unscoped.where(id: ids).pluck(*SWIMMER_COLUMNS)
      end

      # { year => [Candidate] } of the swimmers with a badge of the team (memoized per team).
      def team_candidates(team_id)
        @team_candidates[team_id] ||= Array(@team_badges&.call(team_id)).filter_map(&:swimmer).uniq(&:id).map do |swimmer|
          candidate(SWIMMER_COLUMNS.map { |column| swimmer.public_send(column) }, [team_id])
        end.group_by(&:year_of_birth)
      end

      def candidate(row, team_ids)
        id, last_name, first_name, complete_name, year_of_birth, gender_type_id = row
        Candidate.new(id:, last_name:, first_name:, complete_name:, year_of_birth:, gender_code: gender_codes[gender_type_id], team_ids:)
      end

      def gender_codes
        @gender_codes ||= GogglesDb::GenderType.pluck(:id, :code).to_h
      end
    end
  end
end

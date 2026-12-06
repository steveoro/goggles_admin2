# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::Scorers
    #
    # The identity tests of Pairing: each answers nil (not the same competitor) or <tt>[score, name_match]</tt>.
    #
    # - #individual: the birth years must not differ (when the PDF prints one) and the names must match (Names.match
    #   against the DB complete name, "last first" and "first last"; a prefix either way). The score then prefers the
    #   exact name, the same final time, the same team, the same category, the same gender and the same DSQ flag:
    #   it only orders the candidates of a PDF row (two "ROSSI MARIO 1980" in one event pair by time, team and
    #   category).
    # - Relay (#call): the team must match by name (the PDF team or relay name against the DB team names) or through
    #   the TeamMap; the score prefers the same final time, gender, category and members.
    #
    module Scorers
      # Bonus points of a candidate pair for each value present on the PDF side and equal on the DB side.
      INDIVIDUAL_BONUS = { time: 4, category: 2, gender: 1 }.freeze
      RELAY_BONUS = { time: 4, gender: 3, category: 2 }.freeze

      module_function

      def individual(pdf, db)
        return if pdf[:year] && db[:year] && pdf[:year] != db[:year]

        name_match = Names.match(pdf[:name], db[:names])
        return unless name_match

        score = (name_match == :exact ? 8 : 4) + bonus(INDIVIDUAL_BONUS, pdf, db)
        score += 2 if Names.team_match?(pdf[:team], db[:team_names])
        score += 1 if pdf[:dsq] == db[:dsq]
        [score, name_match]
      end

      # The sum of the +weights+ ({ key => points }) of the keys whose PDF value is present and equal to the DB one.
      def bonus(weights, pdf, db)
        weights.sum { |key, points| !pdf[key].nil? && pdf[key] == db[key] ? points : 0 }
      end

      #
      # = Scorers::Relay
      #
      class Relay
        def initialize(team_map)
          @team_map = team_map
        end

        def call(pdf, db)
          return unless same_team?(pdf, db)

          [4 + Scorers.bonus(RELAY_BONUS, pdf, db) + members_in_common(pdf, db), nil]
        end

        def same_team?(pdf, db)
          Names.team_match?(pdf[:team], db[:team_names]) || Names.team_match?(pdf[:relay_name], db[:team_names]) ||
            (db[:team_id] && @team_map.team_id_for(pdf[:team]) == db[:team_id])
        end

        private

        def members_in_common(pdf, db)
          pdf[:legs].count { |leg| db[:legs].any? { |other| Names.match(leg[:name], other[:names]) } }
        end
      end
    end
  end
end

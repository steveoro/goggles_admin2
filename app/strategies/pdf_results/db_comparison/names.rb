# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::Names
    #
    # Normalisation and matching of swimmer and team names between a PDF extraction and the DB. Pure functions.
    #
    # - #norm: accents dropped, lower case, every run of non-alphanumerics as one space ("D'ANGELO" => "d angelo");
    # - #match: :exact when the normalised names are equal (or equal once their spaces are removed: "DANGELO" /
    #   "D'ANGELO"), :prefix when one is the start of the other, nil otherwise. A prefix must end on a word boundary
    #   of the longer name ("ROSSI MARIO" / "ROSSI MARIO GIUSEPPE"), unless the shorter name is at least CUT_LENGTH
    #   characters long: FICR cuts names at 20-25 characters, often in the middle of a word ("ARMELLONI MARIA GLOR").
    #   So "ROSSI MARIA" never matches "ROSSI MARIANGELA";
    # - #team_match?: the same rule for team names (a relay name is often a cut team name: "SPORT CLUB 12 SD - ISP").
    #
    module Names
      # Minimum length (normalised, with spaces) of a name cut in the middle of a word.
      CUT_LENGTH = 15

      module_function

      def norm(text)
        text.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').downcase.gsub(/[^a-z0-9]+/, ' ').strip
      end

      # The best match (:exact, :prefix or nil) of +name+ against any of +candidates+.
      def match(name, candidates)
        results = Array(candidates).map { |candidate| match_one(name, candidate) }
        return :exact if results.include?(:exact)

        results.include?(:prefix) ? :prefix : nil
      end

      def match_one(one, other)
        first = norm(one)
        second = norm(other)
        return if first.empty? || second.empty?
        return :exact if first == second || first.delete(' ') == second.delete(' ')

        :prefix if prefix?(first, second)
      end

      # True when +team+ matches one of +candidates+ (see #match).
      def team_match?(team, candidates)
        !match(team, candidates).nil?
      end

      def prefix?(first, second)
        short, long = [first, second].minmax_by(&:length)
        return true if long.start_with?(short) && (long[short.length] == ' ' || short.length >= CUT_LENGTH)

        short_compact, long_compact = [short.delete(' '), long.delete(' ')].minmax_by(&:length)
        short.length >= CUT_LENGTH && long_compact.start_with?(short_compact)
      end
    end
  end
end

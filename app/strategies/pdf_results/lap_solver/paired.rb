# frozen_string_literal: true

module PdfResults
  class LapSolver
    #
    # = PdfResults::LapSolver::Paired
    #
    # The LapSolver for deltas printed each with its own lap (DBMEETING packed tokens, '-50m00.35.21(35,21)'): a delta
    # checks its own lap only and is never given to another lap by value (Matcher +paired+), so a delta that does not
    # add up stays as printed, unsolved and flagged (:lap_mismatch). The cumulative times are never changed. Same
    # arguments as LapSolver.call.
    #
    class Paired < LapSolver
      private

      def matcher = Matcher.new(flag: method(:flag), paired: true)
    end
  end
end

# frozen_string_literal: true

module Health
  #
  # = Health::ResultChecks
  #
  # The read-only SQL checks of the 'results' group that work on a season or on one meeting: check key => class
  # (each class answers #rows, see Health::ResultChecks::Base). Used by Health::Checks::Results (one finding per
  # row) and by DataFix::PostCommitChecks (the commit report, scoped to the committed meeting).
  #
  module ResultChecks
    # Check key => class name, in catalogue order.
    CLASS_NAMES = {
      'results.cross_program_duplicates' => 'Health::ResultChecks::CrossProgramDuplicates',
      'results.relays_without_swimmers' => 'Health::ResultChecks::RelaysWithoutSwimmers',
      'results.empty_programs' => 'Health::ResultChecks::EmptyPrograms',
      'results.ranks' => 'Health::ResultChecks::Ranks'
    }.freeze

    # Check key => class.
    def self.classes = CLASS_NAMES.transform_values(&:constantize)
  end
end

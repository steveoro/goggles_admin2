# frozen_string_literal: true

module Recompute
  #
  # = Recompute::International
  #
  # The seasons of the worldwide federations (FINA, World Aquatics included, and LEN): their meetings hold only the
  # Italian swimmers' results, so their ranks are the official places among every nation and are not contiguous by
  # design (operator's ruling of 2026-12-21, backlog O7). Nothing renumbers them on its own: Data-Fix Step 5 keeps the
  # printed ranks (Import::Phase5Steps::ProgramRanks, RankAssigner), the 'results.ranks' check reports their gaps as
  # info, and the manual 'ranks.recompute' asks for a typed confirmation. Rank 0 for a disqualified, out-of-race or
  # timeless result stays the rule.
  #
  # == Usage
  #   Recompute::International.federation_code(season)   # => 'FINA' | 'LEN' | nil
  #   Recompute::International.season?(244)               # => true
  #   Recompute::International::NATIONS                   # the nations whose swimmers are imported
  #
  module International
    FEDERATION_CODES = %w[FINA LEN].freeze
    # The nations (as the results print them) whose swimmers are imported: Italy, and San Marino, whose clubs belong to FIN.
    NATIONS = %w[ITA SMR].freeze

    module_function

    # The federation code of +season+ (a GogglesDb::Season, an id or nil) when it is FINA or LEN, else nil.
    def federation_code(season)
      season = GogglesDb::Season.unscoped.find_by(id: season.to_i) unless season.nil? || season.is_a?(GogglesDb::Season)
      return nil if season.nil?

      code = season.season_type&.federation_type&.code
      FEDERATION_CODES.include?(code) ? code : nil
    end

    # True for a FINA or LEN season.
    def season?(season) = federation_code(season).present?
  end
end

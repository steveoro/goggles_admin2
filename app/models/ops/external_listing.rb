# frozen_string_literal: true

module Ops
  #
  # = Ops::ExternalListing
  #
  # One event of the FICR or Go&Swim lists (ops DB, table 'external_listings'; 0.20.32), stored by ExternalWatch::Run:
  # what the site says (title, dates, town, results URL) and how it matched the FIN rows of the season
  # (ExternalWatch::Matcher: verdict, fin_event_id, candidates). Status:
  # - 'new': re-scored at every run (a FIN row that appears later, or whose dates change, is found then);
  # - 'confirmed' (the operator chose the row) / 'dismissed' (not a FIN meeting, or not this one): never re-scored;
  # - 'crawled': its crawl ended done (never re-scored either).
  #
  class ExternalListing < ApplicationRecord
    self.table_name = 'external_listings'

    SITES = Sources::CrawlKinds::PROVIDER_KINDS
    VERDICTS = %w[sure probable ambiguous unmatched].freeze
    STATUSES = %w[new confirmed dismissed crawled].freeze

    validates :site, inclusion: { in: SITES }
    validates :external_id, :title, :url, :first_date, :last_date, :first_seen_at, :last_seen_at, :season_id, presence: true
    validates :external_id, uniqueness: { scope: :site }
    validates :verdict, inclusion: { in: VERDICTS }
    validates :status, inclusion: { in: STATUSES }

    scope :for_season, ->(season_id) { where(season_id: season_id.to_i) }
    scope :undecided, -> { where(status: 'new') }
    # Matched with a board row (0.20.33): sure and undecided, or confirmed by the operator, or crawled.
    scope :matched, -> { where.not(fin_event_id: nil).merge(where(status: %w[confirmed crawled]).or(where(status: 'new', verdict: 'sure'))) }
    # Waiting for the operator (0.20.33): probable or ambiguous, undecided.
    scope :doubtful, -> { undecided.where(verdict: %w[probable ambiguous]) }

    def undecided? = status == 'new'

    def undecided_sure? = undecided? && verdict == 'sure'

    # Holds its row for its site (ExternalWatch::Run#demote_twins!): sure and undecided, or confirmed or crawled.
    def holds_row? = fin_event_id.present? && (undecided_sure? || %w[confirmed crawled].include?(status))

    def candidate_ids = Array(candidates).map(&:to_s)
  end
end

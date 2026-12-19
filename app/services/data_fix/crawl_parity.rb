# frozen_string_literal: true

module DataFix
  #
  # = DataFix::CrawlParity
  #
  # The results providers whose crawl passed the parity measure against the result PDFs of the same meetings
  # (backlog K5: `rake pdf_results:compare_crawl imported=1`, no row on one side only, every other difference
  # explained). Only a passed provider's crawl may stand in for a result PDF that cannot be read (the fallback rule
  # of docs/plans/ficr-crawl-fallback-design.md, delivery D5). The measures are in docs/crawler/ (ficr_parity.md).
  #
  module CrawlParity
    # The Sources::CrawlKinds provider kinds that passed: FICR in 0.20.28 (five meetings of season 262).
    PASSED_PROVIDERS = %w[ficr].freeze

    module_function

    def passed?(provider) = PASSED_PROVIDERS.include?(provider.to_s)

    # True when the crawl of +url+ (a crawl LT4's meetingURL) comes from a passed provider.
    def passed_url?(url) = url.present? && passed?(Sources::CrawlKinds.provider_of(url))
  end
end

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
    # The Sources::CrawlKinds provider kinds that passed, with the kinds of result each passed for (:individual,
    # :relay): FICR in 0.20.28 (five meetings of season 262) for individual results only, its relays come without a
    # category (the site no longer answers per category) and Data-Fix cannot stage them.
    PASSED = { 'ficr' => %i[individual] }.freeze
    # The providers that passed for at least one kind of result.
    PASSED_PROVIDERS = PASSED.keys.freeze

    module_function

    def passed?(provider, kind: :individual) = Array(PASSED[provider.to_s]).include?(kind.to_sym)

    # True when the crawl of +url+ (a crawl LT4's meetingURL) comes from a provider that passed for +kind+.
    def passed_url?(url, kind: :individual) = url.present? && passed?(Sources::CrawlKinds.provider_of(url), kind:)
  end
end

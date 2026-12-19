# frozen_string_literal: true

module Sources
  #
  # = Sources::CrawlLinksController
  #
  # POST /sources/crawl_links (0.20.30): links a provider crawl (FICR, Go&Swim) of results.new/<season> to the board row
  # the operator confirmed on the crawler tab (Sources::CrawlLink#link!: '_meta.fin_event_id' in the LT4).
  #
  class CrawlLinksController < BaseController
    # POST /sources/crawl_links
    def create
      outcome = Sources::CrawlLink.new(season_id:, data_root:).link!(path: params[:path].to_s, fin_event_id: params[:fin_event_id],
                                                                     user_id: current_user&.id)
      flash[:notice] = I18n.t('sources.crawl_link.linked', file: File.basename(outcome.path), fin_event_id: outcome.fin_event_id)
    rescue Sources::CrawlLink::Refused, Sources::FileGuard::Refused => e
      flash[:alert] = I18n.t('sources.crawl_link.refused.title', reason: e.message)
    ensure
      redirect_to(sources_crawler_path(season_id:), status: :see_other)
    end
  end
end

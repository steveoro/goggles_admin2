# frozen_string_literal: true

module Sources
  #
  # = Sources::CrawlKinds
  #
  # The manual crawl kinds of the Sources crawler tab (SourceCrawlJob), with the base URLs and the URL checks that
  # used to live in the Pull page controller:
  #
  # - calendar:         the FIN calendar of a season (simulated click on a FIN sub-menu item) => calendar.new/<season>;
  # - calendar_results: every meeting of a calendar CSV in calendar.new/<season> (or a '-sel-' subset of it), with
  #                     the legacy result layouts 1 (seasons before 182) and 2;
  # - fin_meeting:      one FIN results page (layout 2, LT2 output);
  # - microplus, ficr, goandswim: one meeting of those timing sites (LT4 output). Microplus has two sites: the old
  #   pages (*.microplustiming.com) and the new results app (*.microplustimingservices.com, microplus_services?).
  #
  # The URL kinds are checked against the host (and path shape) of their site: a placeholder or a URL of another
  # site is refused before anything is queued.
  #
  module CrawlKinds
    FIN_CALENDAR_BASE_URL = 'https://www.federnuoto.it/home/master.html'
    FIN_RESULTS_BASE_URL = 'https://www.federnuoto.it/home/master/circuito-supermaster/eventi-circuito-supermaster.html#/risultati/'
    MICROPLUS_RESULTS_BASE_URL = 'https://fin2025.microplustiming.com/'
    FICR_RESULTS_BASE_URL = 'https://nuoto.ficr.it/'
    GOANDSWIM_RESULTS_BASE_URL = 'https://risultati.goandswim.it/'

    # Sub-menu items of the FIN calendar page (the actual labels clicked by the crawler: left non-localized).
    CALENDAR_SUB_MENUS = ['Eventi', 'Riepilogo Eventi', 'Archivio 2012-'].freeze

    KINDS = %w[calendar calendar_results fin_meeting microplus ficr goandswim].freeze
    # Kinds taking a meeting URL (one free-form form each on the crawler tab).
    URL_KINDS = %w[fin_meeting microplus ficr goandswim].freeze
    # The timing providers whose crawl may be linked to a board row (0.20.30, `_meta.fin_event_id`).
    PROVIDER_KINDS = %w[ficr goandswim].freeze
    # Kinds crawling the (slow, throttled) FIN server: the job pauses after them.
    FIN_KINDS = %w[calendar calendar_results fin_meeting].freeze

    # The pool lengths (metres) of a crawl that must be told (Sources::CrawlRequest#pool_length).
    POOL_LENGTHS = %w[25 50].freeze

    # Hard timeout of one meeting crawl (the FIN server is slow and throttles: large championships take that long)
    # and of a whole run (a calendar CSV crawl: one timeout per meeting, capped).
    TIMEOUT_PER_MEETING = 30.minutes
    MAX_TIMEOUT = 12.hours

    # Example URL per URL kind (form placeholder).
    EXAMPLES = {
      'fin_meeting' => "#{FIN_RESULTS_BASE_URL}150091:distanze-speciali-campania-2026.html",
      'microplus' => "#{MICROPLUS_RESULTS_BASE_URL}MA_2025_06_24-29_Riccione.php",
      'ficr' => "#{FICR_RESULTS_BASE_URL}#/NUO/tempi/...",
      'goandswim' => "#{GOANDSWIM_RESULTS_BASE_URL}evento/5ce2d74fd05d4a659b511251caec6132"
    }.freeze

    # Site home pages linked below the URL forms.
    SITE_LINKS = {
      'fin_meeting' => FIN_CALENDAR_BASE_URL, 'microplus' => 'https://microplus.it/events/',
      'ficr' => FICR_RESULTS_BASE_URL, 'goandswim' => GOANDSWIM_RESULTS_BASE_URL
    }.freeze

    module_function

    # True when +url+ is a meeting URL of the +kind+ site (never raises).
    def valid_url?(kind, url) # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity
      text = url.to_s.strip
      return false if text.empty? || text.match?(/\s|[<>]/) # (a '(+<LINK>)' placeholder or a pasted text)

      case kind.to_s
      when 'fin_meeting' then text.start_with?(FIN_RESULTS_BASE_URL) && text.length > FIN_RESULTS_BASE_URL.length
      when 'microplus' then site_url?(text, PROVIDER_HOSTS['microplus']) { |uri| uri.path.to_s.length > 1 }
      when 'ficr' then site_url?(text, PROVIDER_HOSTS['ficr']) { |uri| uri.fragment.to_s.length > 1 || uri.path.to_s.length > 1 }
      when 'goandswim' then site_url?(text, PROVIDER_HOSTS['goandswim']) { |uri| uri.path.to_s.match?(%r{\A/evento/\w+}) }
      else false
      end
    end

    # The new results app of Microplus: every nation's rows, no pool length (see Sources::CrawlRequest).
    MICROPLUS_SERVICES_HOST = /\A[\w-]+\.microplustimingservices\.com\z/i

    # Hosts of the provider sites (provider_of).
    PROVIDER_HOSTS = {
      'microplus' => /\A[\w-]+\.microplustiming(?:services)?\.com\z/i, 'ficr' => /\Anuoto\.ficr\.it\z/i, 'goandswim' => /\Arisultati\.goandswim\.it\z/i
    }.freeze

    # The URL kind whose site +url+ belongs to ('fin_meeting', 'microplus', 'ficr', 'goandswim'), nil for any other
    # URL: names the provider of a crawl file from its `meetingURL`, by its start (FIN) or its host alone, so a stored
    # URL the forms would refuse (a raw space) still names its site.
    def provider_of(url)
      text = url.to_s.strip
      return 'fin_meeting' if text.start_with?(FIN_RESULTS_BASE_URL) && text.length > FIN_RESULTS_BASE_URL.length

      host = text[%r{\Ahttps?://([^/?#:\s]+)}i, 1]
      host && PROVIDER_HOSTS.find { |_kind, pattern| host.match?(pattern) }&.first
    end

    # True for a page of the new results app of Microplus (never raises).
    def microplus_services?(url)
      site_url?(url.to_s.strip, MICROPLUS_SERVICES_HOST) { true }
    end

    # Result-page layout of a season for the calendar CSV crawls (layouts 2 and 3 are the same for result pages,
    # so the seasons from 182 on use layout 2; the older ones layout 1).
    def result_layout_for(season_id)
      season_id.to_i < 182 ? 1 : 2
    end

    # FIN calendar season text ('2025/2026') of a Season.
    def year_text_for(season)
      season ? "#{season.begin_date.year}/#{season.end_date.year}" : nil
    end

    def site_url?(text, host_regexp)
      uri = URI.parse(text)
      %w[http https].include?(uri.scheme&.downcase) && uri.host.to_s.match?(host_regexp) && yield(uri)
    rescue URI::InvalidURIError
      false
    end
    private_class_method :site_url?
  end
end

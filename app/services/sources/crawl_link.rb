# frozen_string_literal: true

module Sources
  #
  # = Sources::CrawlLink
  #
  # 0.20.30: links a provider crawl (FICR, Go&Swim) of 'results.new/<season>' to its Season board row, so that the board
  # shows the crawl on that row and Data-Fix reads its FIN event id (FINEventId.of_source): '_meta.fin_event_id', first
  # in the LT4, with the operator's '_meta.fin_event_link' ({ at, user_id }). A crawl started from the crawler tab with a
  # board row picked is written linked by the crawler itself; this class lists the unlinked ones with a proposed row and
  # writes the link the operator confirms.
  #
  # - #proposals: one Proposal per unlinked provider crawl ('*-lt4.json' of the season folder whose 'meetingURL' is on
  #   the FICR or Go&Swim site and which carries no FIN event id), with the board row whose dates contain the crawl's
  #   first date and whose name shares the most distinctive words with the crawl's (one more point for the same place);
  #   no row when two rows tie or none shares anything. The rows are those of the stored board summary
  #   (SeasonBoard::Snapshot.read), unless given.
  # - #link!(path:, fin_event_id:, user_id:): writes the link (atomically) and leaves the steps reading it stale (1: the
  #   meeting and calendar of the FIN event; 3: the swimmers bound to that meeting's roster), rebasing the other built
  #   steps on the new file (DataFix::SourceResolver#rebase_unaffected_phases!; 4 and 5 follow step 1); invalidates the
  #   board snapshot, pings the board and records the event 'sources.crawl_linked'. Raises Refused (i18n message) for a
  #   file that is not a provider crawl LT4 of the season folder (a '*-lt4.json': no phase file), an id that is not a
  #   FIN event id, a source something works on (Sources::Cleanup::Safety#busy_base_refusal, as Archive / Move back: a
  #   lease, a pending prepare or commit run, a commit in progress, or the ops DB unreadable) or a file it cannot read;
  #   Sources::FileGuard::Refused for a path outside the data root.
  #
  class CrawlLink
    class Refused < StandardError; end

    # path: real path (String); relative_path: from the data root; date: first day (Date or nil); provider: 'ficr' or
    # 'goandswim'; row: the proposed board row (nil when none).
    Proposal = Data.define(:path, :relative_path, :meeting_name, :date, :provider, :row)
    Outcome = Data.define(:path, :fin_event_id)

    PROVIDERS = CrawlKinds::PROVIDER_KINDS
    EVENT_KIND = 'sources.crawl_linked'
    # Words too common in meeting names to tell two meetings apart (after transliteration, lower case).
    STOP_WORDS = %w[trofeo trofei master masters meeting nuoto citta memorial coppa tappa fin della delle degli dei del
                    dal dalla con per the and].freeze

    def initialize(season_id:, data_root: Sources.data_root, rows: nil)
      @season_id = season_id.to_i
      @data_root = Pathname.new(data_root)
      @guard = FileGuard.new(root: @data_root)
      @rows = rows
    end

    # Path relative to the data root (for the forms).
    delegate :relative, to: :@guard

    # The Proposals of the unlinked provider crawls of the season folder, by file name.
    def proposals
      unlinked_crawls.map { |path| proposal_for(path) }
    end

    # Links the crawl at +path+ (relative to the data root) to the board row of +fin_event_id+. Returns an Outcome.
    def link!(path:, fin_event_id:, user_id:)
      real = @guard.resolve!(path)
      id = FINEventId.digits(fin_event_id)
      refuse!(:not_fin_event_id) unless id
      refuse!(:not_provider_crawl) unless crawl_lt4?(real) && PROVIDERS.include?(probe(real)[:provider])
      busy = busy_refusal(real)
      refuse!(busy == :ops_unavailable ? :ops_unavailable : :busy) if busy

      atomic_write(real, JSON.pretty_generate(linked(read_crawl(real), id, user_id)))
      DataFix::SourceResolver.new.rebase_unaffected_phases!(real.to_s, targets: [1, 3])
      announce!(real, id, user_id)
      Outcome.new(path: real.to_s, fin_event_id: id)
    end

    private

    def refuse!(reason)
      raise Refused, I18n.t("sources.crawl_link.refused.#{reason}")
    end

    def probe(path) = SeasonBoard::SourceProbe.new.call(path.to_s, full: false)

    def season_folder = @data_root.join('results.new', @season_id.to_s)

    def season_file?(real)
      real.dirname == (season_folder.exist? ? season_folder.realpath : season_folder)
    end

    # A crawl LT4 of the season folder (as #unlinked_crawls lists them).
    def crawl_lt4?(real) = season_file?(real) && real.basename.to_s.end_with?('-lt4.json')

    def read_crawl(real)
      data = JSON.parse(File.read(real))
      data.is_a?(Hash) ? data : refuse!(:unreadable)
    rescue JSON::ParserError, SystemCallError
      refuse!(:unreadable)
    end

    def unlinked_crawls
      Dir.glob(season_folder.join('*-lt4.json').to_s).select do |path|
        facts = probe(path)
        PROVIDERS.include?(facts[:provider]) && facts[:fin_event_id].nil?
      end
    end

    def proposal_for(path)
      data = JSON.parse(File.read(path))
      date = first_date(data['dates'], File.basename(path))
      Proposal.new(path:, relative_path: relative(path), meeting_name: data['meetingName'].to_s, date:,
                   provider: Sources::CrawlKinds.provider_of(data['meetingURL']), row: best_row(data['meetingName'], data['place'], date))
    rescue JSON::ParserError
      Proposal.new(path:, relative_path: relative(path), meeting_name: File.basename(path), date: nil, provider: nil, row: nil)
    end

    # The first ISO day of the crawl's 'dates', else of its file name ('YYYY-MM-DD-...'), or nil.
    def first_date(dates, file_name)
      text = dates.to_s[/\d{4}-\d{2}-\d{2}/] || file_name[/\A\d{4}-\d{2}-\d{2}/]
      text && Date.iso8601(text)
    rescue Date::Error
      nil
    end

    def best_row(name, place, date)
      return nil unless date

      scored = rows_on(date).map { |row| [row, score(row, name, place)] }.select { |_row, points| points.positive? }
      top = scored.map(&:last).max
      best = scored.select { |_row, points| points == top }
      best.one? ? best.first.first : nil
    end

    def rows_on(date)
      board_rows.select do |row|
        row.fin_event_id.present? && row.first_date && row.first_date <= date && (row.last_date || row.first_date) >= date
      end
    end

    def board_rows
      @board_rows ||= @rows || SeasonBoard::Snapshot.read(@season_id)&.rows || []
    end

    def score(row, name, place)
      same_place = place.present? && SeasonBoard::CalendarIndex.normalize_place(place) == SeasonBoard::CalendarIndex.normalize_place(row.place)
      (words(row.name) & words(name)).size + (same_place ? 1 : 0)
    end

    # The distinctive words of a meeting name: letters only, 3 or more, no Roman numeral, no STOP_WORDS.
    def words(text)
      ActiveSupport::Inflector.transliterate(text.to_s).downcase.scan(/[a-z]+/)
                              .reject { |word| word.size < 3 || word.match?(/\A[ivxlc]+\z/) }.uniq - STOP_WORDS
    end

    # The Cleanup::Safety#busy_base_refusal reason of the source at +real+, or nil (0.20.46: :ops_unavailable has a text
    # of its own, the others are "being built").
    def busy_refusal(real)
      Cleanup::Safety.new(season_id: @season_id, data_root: @data_root).busy_base_refusal(Ops::PipelineSource.base_for(real.to_s))
    end

    # +data+ with the link first in its '_meta' (the other '_meta' keys kept).
    def linked(data, id, user_id)
      meta = data['_meta'].is_a?(Hash) ? data['_meta'] : {}
      link = { 'fin_event_id' => id, 'fin_event_link' => { 'at' => Time.current.iso8601, 'user_id' => user_id } }
      { '_meta' => meta.merge(link) }.merge(data.except('_meta'))
    end

    def atomic_write(path, text)
      temp = path.dirname.join(".#{path.basename}.#{SecureRandom.hex(4)}.tmp")
      File.write(temp, text)
      File.rename(temp, path)
    ensure
      FileUtils.rm_f(temp) if temp && File.exist?(temp)
    end

    def announce!(real, id, user_id)
      SeasonBoard::Snapshot.invalidate!(@season_id)
      SeasonBoard::Notifier.ping
      Ops.record_event!(kind: EVENT_KIND, actor: 'operator', season_id: @season_id, subject_type: 'fin_event', subject_key: id,
                        data: { 'file' => relative(real), 'user_id' => user_id }, link_path: "/sources/crawler?season_id=#{@season_id}")
    end
  end
end

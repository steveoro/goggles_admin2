# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::SourceLink
  #
  # Finds the FIN link data of a result PDF 'pdfs/<season>/<base>-res.pdf', for the header of the LT4 written from it
  # (PdfResults::Lt4Writer): read-only, every path resolved through Sources::FileGuard (never outside +data_root+).
  #
  # Sources, the first value found wins:
  # 1. the crawler's download ledger 'pdfs/<season>/downloads.json'
  #    (<tt>{ "version": 1, "files": { "<file>.pdf": { "sha256", "url", "meetingURL", "meetingName", "downloadedAt",
  #    "aliases": [] } } }</tt>), matched by file name or alias: 'url' is the 'resultsPdfURL';
  # 2. the crawled meeting JSON of the same base name ('<base>.json', the PDF name without '-res.pdf'; also the base
  #    names of the ledger entry and of its aliases) in 'results.new/<season>', 'results.done/<season>', then in the
  #    newest 'results.backup/<season>/cleanup-*' holding it. Layout 2 keys ('name', 'dateDay1'.., 'venue1',
  #    'address1') and layout 4 keys ('meetingName', 'dates', 'place', ...) are both read.
  #
  # == Returns
  # A Hash with string keys, only those found: 'meetingName', 'meetingURL', 'manifestURL', 'resultsPdfURL', 'dates'
  # ("YYYY-MM-DD[,YYYY-MM-DD]"), 'place', 'venueName', 'venueAddress', 'poolLength'. +{}+ when nothing is found or the
  # PDF does not resolve inside +data_root+. Never raises on unreadable files.
  #
  module SourceLink
    LEDGER = 'downloads.json'
    RESULT_FOLDERS = %w[results.new results.done].freeze
    BACKUP_FOLDER = 'results.backup'
    MONTHS = Parser::SessionDate::MONTH_NAMES

    module_function

    def call(pdf_path:, data_root:)
      guard = Sources::FileGuard.new(root: data_root)
      pdf = guard.resolve!(pdf_path)
      main, entry = ledger_entry(guard, pdf)
      link = from_ledger(entry)
      names = [pdf.basename.to_s, main, *Array(entry&.dig('aliases'))].compact
      crawled = crawled_json(guard, pdf.dirname.basename.to_s, base_names(names))
      from_crawled(crawled).each { |key, value| link[key] ||= value }
      link
    rescue Sources::FileGuard::Refused => e
      Rails.logger.info("[PdfResults::SourceLink] #{e.message}")
      {}
    end

    # => [main file name, entry] of the ledger entry of +pdf+ (by name, then by alias), or [nil, nil].
    def ledger_entry(guard, pdf)
      files = read_json(guard, pdf.dirname.join(LEDGER))&.dig('files')
      return [nil, nil] unless files.is_a?(Hash)

      name = pdf.basename.to_s
      return [name, files[name]] if files[name].is_a?(Hash)

      files.find { |_main, entry| entry.is_a?(Hash) && Array(entry['aliases']).include?(name) } || [nil, nil]
    end

    def from_ledger(entry)
      return {} unless entry.is_a?(Hash)

      clean('resultsPdfURL' => entry['url'], 'meetingURL' => entry['meetingURL'], 'meetingName' => entry['meetingName'])
    end

    # "2026-11-01-17°_Memorial_F._Calvino-res.pdf" => "2026-11-01-17°_Memorial_F._Calvino"
    def base_names(names)
      names.map { |name| name.sub(/-res\.pdf\z/i, '').sub(/\.pdf\z/i, '') }.uniq
    end

    # The first readable crawled JSON (Hash) for one of +bases+, or nil.
    def crawled_json(guard, season, bases)
      folders = RESULT_FOLDERS.map { |folder| guard.root.join(folder, season) } + backup_folders(guard, season)
      bases.each do |base|
        folders.each do |folder|
          data = read_json(guard, folder.join("#{base}.json"))
          return data if data.is_a?(Hash)
        end
      end
      nil
    end

    # 'results.backup/<season>/cleanup-<timestamp>' folders, newest first.
    def backup_folders(guard, season)
      root = guard.root.join(BACKUP_FOLDER, season)
      return [] unless root.directory?

      root.children.select { |child| child.directory? && child.basename.to_s.start_with?('cleanup-') }.sort.reverse
    end

    def from_crawled(data)
      return {} unless data.is_a?(Hash)

      clean(
        'meetingName' => data['name'] || data['meetingName'], 'meetingURL' => data['meetingURL'],
        'manifestURL' => data['manifestURL'], 'resultsPdfURL' => data['resultsPdfURL'],
        'dates' => lt2_dates(data) || data['dates'], 'place' => data['venue1'].presence || data['address1'] || data['place'],
        'venueName' => data['venue1'] || data['venueName'], 'venueAddress' => data['address1'] || data['venueAddress'],
        'poolLength' => data['poolLength']
      )
    end

    # "YYYY-MM-DD[,YYYY-MM-DD]" from the LT2 'dateDay1' / 'dateMonth1' (name or number) / 'dateYear1' (and 2) fields.
    def lt2_dates(data)
      dates = [1, 2].filter_map { |idx| iso_date(data["dateDay#{idx}"], data["dateMonth#{idx}"], data["dateYear#{idx}"]) }
      dates.uniq.join(',').presence
    end

    def iso_date(day, month, year)
      return if day.blank? || month.blank? || year.blank?

      month_num = month.to_s.match?(/\A\d{1,2}\z/) ? month.to_i : month_index(month)
      year_num = year.to_i < 100 ? year.to_i + 2000 : year.to_i
      return unless month_num && Date.valid_date?(year_num, month_num, day.to_i)

      format('%<y>04d-%<m>02d-%<d>02d', y: year_num, m: month_num, d: day.to_i)
    end

    def month_index(month)
      key = month.to_s.strip.downcase[0, 3]
      idx = MONTHS.index(Titles::MONTH_ALIASES.fetch(key, key))
      idx && (idx + 1)
    end

    # Parsed JSON of +path+ when it resolves to a file inside the root, else nil.
    def read_json(guard, path)
      JSON.parse(guard.resolve!(path).read)
    rescue Sources::FileGuard::Refused, JSON::ParserError, SystemCallError
      nil
    end

    def clean(hash)
      hash.transform_values { |value| value.to_s.gsub(/\s+/, ' ').strip.presence }.compact
    end
  end
end

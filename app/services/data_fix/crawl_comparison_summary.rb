# frozen_string_literal: true

module DataFix
  #
  # = DataFix::CrawlComparisonSummary
  #
  # The PDF against the crawl of the same meeting (0.20.34, backlog W7), for the Step 1 source card
  # (DataFix::SourceChoiceComponent): PdfResults::CrawlComparison of the PDF LT4 and the crawl LT4 as written (the
  # same report as `rake pdf_results:compare_crawl`), summed up as
  # - rows: the results (individual + relays) of each side: { pdf:, crawl:, paired:, only_pdf:, only_crawl: };
  # - different: the fields with differences among the paired results ({ 'time' => 2 }, only the non-zero ones);
  # - text: the full text report (PdfResults::CrawlComparison::Formatter, the first 30 differences).
  # Cached (Rails.cache) per version of the two files (path, mtime, size) and of the report
  # (PdfResults::CrawlComparison::REPORT_VERSION): a page render compares them once.
  # Returns nil when a file is missing or unreadable, or the comparison fails (never raises; 0.20.40: a failing pair is
  # remembered as nil for the same file versions, the stepper renders the card on every step page).
  #
  class CrawlComparisonSummary
    Summary = Data.define(:rows, :different, :text)

    ROW_KEYS = %i[pdf crawl paired only_pdf only_crawl].freeze
    CACHE_VERSION = 1

    # - pdf_lt4_path / crawl_path: the two LT4 files; cache: an ActiveSupport::Cache store.
    def self.call(pdf_lt4_path:, crawl_path:, cache: Rails.cache)
      key = cache_key(pdf_lt4_path, crawl_path)
      return unless key

      cache.fetch(key) { compare_or_nil(pdf_lt4_path, crawl_path) }
    rescue StandardError => e
      Rails.logger.warn("[DataFix::CrawlComparisonSummary] #{e.class}: #{e.message}")
      nil
    end

    def self.cache_key(*paths)
      stats = paths.map do |path|
        stat = File.stat(path.to_s)
        [File.expand_path(path.to_s), stat.mtime.to_f, stat.size]
      end
      ['data_fix/crawl_comparison_summary', CACHE_VERSION, PdfResults::CrawlComparison::REPORT_VERSION,
       Digest::SHA1.hexdigest(stats.to_json)].join('/')
    rescue SystemCallError
      nil
    end
    private_class_method :cache_key

    def self.compare_or_nil(pdf_lt4_path, crawl_path)
      compare(pdf_lt4_path, crawl_path)
    rescue StandardError => e
      Rails.logger.warn("[DataFix::CrawlComparisonSummary] #{e.class}: #{e.message}")
      nil
    end
    private_class_method :compare_or_nil

    def self.compare(pdf_lt4_path, crawl_path)
      report = PdfResults::CrawlComparison.call(JSON.parse(File.read(pdf_lt4_path)), JSON.parse(File.read(crawl_path)))
      rows = ROW_KEYS.index_with { |key| report.rows.values.sum { |row| row.fetch(key, 0) } }
      different = report.fields.transform_values { |stat| stat[:different] }.select { |_field, count| count.positive? }
      Summary.new(rows:, different:, text: PdfResults::CrawlComparison::Formatter.call(report, limit: 30))
    end
    private_class_method :compare
  end
end

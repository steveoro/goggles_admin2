# frozen_string_literal: true

require 'digest'

module PdfResults
  #
  # = PdfResults::Extraction
  #
  # The one entry point of the coordinate-based extraction of a result PDF ('pdfs/<season>/<base>.pdf') into a native
  # layoutType-4 source ('results.new/<season>/<base>-lt4.json', e.g. '...Calvino-res-lt4.json') for Data-Fix, used by
  # 'rake pdf_results:extract' (and by the job of P6). Deterministic: no LLM; never raises (the result says what went
  # wrong); writes one file at most, never outside +data_root+ unless the caller gives +output_dir+.
  #
  # == Steps
  # season from the 'pdfs/<season>/' path (the PDF resolved through Sources::FileGuard) -> SHA-256 of the PDF ->
  # Geometry::WordSource (optional page range) -> profile (+profile+ id, forced on every page; else :no_profile unless
  # ProfileRegistry detects one on some page, and the reader detects each page) -> RecordReader -> SourceLink ->
  # Validation -> Lt4Writer -> atomic write (temp file + rename).
  #
  # Meeting date: from the link (crawled FIN data), else printed in the PDF, else from the file name
  # ('YYYY-MM-DD-...'): the age reference of the categories and of the year check.
  #
  # == Existing output
  # - absent: written;
  # - present, no +force+: :exists (nothing touched);
  # - present, +force+, written by this extraction ('_meta.source' == 'pdf_profile'): copied to
  #   '<base>-lt4.orig[-N].json' first (DataFix::SourceResolver#next_backup_path_for, the convention of
  #   PdfManifests::Extractor; SeasonBoard::DiskIndex, hence the Sources Results tab and the board, skip the '.orig'
  #   names), then replaced. Its phase files stay: the pipeline sees them as stale (an edited one blocks the source);
  # - present and NOT a 'pdf_profile' output (a crawled or manifest LT4, unreadable JSON): never touched, even with
  #   +force+ (:exists).
  #
  # == Usage
  #   result = PdfResults::Extraction.call(pdf_path: 'crawler/data/pdfs/262/2026-11-01-17°_Memorial_F._Calvino-res.pdf')
  #   result.status     # => :ok | :no_profile | :exists | :failed
  #   result.message    # => 'extracted: 33 events, 545 results (0 errors, 0 warnings)' (the report's counts)
  #   result.lt4_path   # => '.../results.new/262/2026-11-01-17°_Memorial_F._Calvino-res-lt4.json' (also for :exists)
  #   result.report     # => Validation report + 'profile', 'pdf_sha256', 'lt4_path' (nil before the reader ran)
  #
  class Extraction
    STATUSES = %i[ok no_profile exists failed].freeze
    OUTPUT_FOLDER = 'results.new'
    PDF_FOLDER = 'pdfs'
    # The longest failure message kept (see #failed).
    MESSAGE_LIMIT = 2_000
    FILE_DATE_RE = /\A(?<date>\d{4}-\d{2}-\d{2})-/

    # (backup_path: the copy of the output a forced run replaced, nil otherwise; read by DataFix::PdfRebuild)
    Result = Data.define(:status, :message, :lt4_path, :profile_id, :report, :backup_path) do
      def initialize(status:, message:, lt4_path:, profile_id:, report:, backup_path: nil) = super # rubocop:disable Metrics/ParameterLists

      def ok? = status == :ok
    end

    # - pdf_path: the result PDF, inside 'pdfs/<season>/' of +data_root+;
    # - profile: a profile id (default: detected); pages: "3-5", 3..5, [3, 5] or 4 (default: every page);
    # - force: replace a previous output of this extraction (backed up first);
    # - output_dir: write there instead of 'results.new/<season>' (dry runs, specs; used as given, no data-root check).
    def self.call(pdf_path:, data_root: Rails.root.join('crawler/data'), profile: nil, pages: nil, force: false, output_dir: nil, season_id: nil) # rubocop:disable Metrics/ParameterLists
      new(pdf_path:, data_root:, profile:, pages:, force:, output_dir:, season_id:).call
    end

    # - season_id: the season of a PDF outside 'pdfs/<season>/' (an archived 'pdfs.done/<season>/' one, read by
    #   pdf_results:regress and compare_db with an +output_dir+; ExtractionPaths.pdf_season_id); default: from the path.
    #   Refused without +output_dir+ (failed result, nothing written).
    def initialize(pdf_path:, data_root: Rails.root.join('crawler/data'), profile: nil, pages: nil, force: false, output_dir: nil, season_id: nil) # rubocop:disable Metrics/ParameterLists
      @pdf_path = pdf_path
      @data_root = data_root
      @profile_id = profile.presence&.to_s
      @pages = pages
      @force = force
      @output_dir = output_dir
      @season_id = season_id
    end

    def call
      return failed("season_id: needs output_dir: (an archived PDF is never extracted into #{OUTPUT_FOLDER}): #{@pdf_path}") if @season_id && @output_dir.blank?

      pdf = guard.resolve!(@pdf_path)
      season_id = @season_id&.to_i || season_of(pdf)
      return failed("cannot detect the season from the path (expected '#{PDF_FOLDER}/<season>/'): #{@pdf_path}") unless season_id

      @lt4_path = output_path(pdf, season_id)
      refusal = existing_output_refusal
      return result(:exists, refusal) if refusal

      extract(pdf, season_id)
    rescue Sources::FileGuard::Refused => e
      failed("PDF refused (#{e.reason}): #{@pdf_path}")
    rescue Geometry::WordSource::Error, Profile::Invalid, ArgumentError => e
      failed(e.message)
    rescue StandardError => e
      Rails.logger.error("[PdfResults::Extraction] #{@pdf_path}: #{e.class}: #{e.message}")
      failed("#{e.class}: #{e.message}")
    end

    # P11b: the id of the layout profile #call would detect (the first page ProfileRegistry recognises, every page read,
    # as #call does without +profile+), or nil when none matches. Read-only: one pdftotext run, nothing written
    # (SeasonBoard::PdfExtractPlanner asks it before an automatic extraction). Raises Geometry::WordSource::Error when
    # the PDF or pdftotext is missing. Usage: PdfResults::Extraction.new(pdf_path:).detected_profile_id
    def detected_profile_id = choose_profile(Geometry::WordSource.call(@pdf_path.to_s))&.id

    private

    def guard = @guard ||= Sources::FileGuard.new(root: @data_root)

    def extract(pdf, season_id)
      first, last = page_range
      pages = Geometry::WordSource.call(pdf.to_s, first_page: first, last_page: last)
      profile = choose_profile(pages)
      return result(:no_profile, 'no layout profile matches this PDF (profile=<id> forces one)') unless profile

      # (a forced profile reads every page; else the reader detects each page, keeping the previous page's profile)
      document = RecordReader.call(pages, profile: (profile if @profile_id))
      profile_id = document.profile_id || profile.id
      report, backup = validate_and_write!(document, pdf, season_id)
      @report = report.merge('profile' => profile_id, 'pdf_sha256' => @sha256, 'lt4_path' => @lt4_path.to_s)
      result(:ok, ok_message(report, backup), profile_id:, backup_path: backup&.to_s)
    end

    # Validation report and LT4 file (meeting date: link, else printed, else the file name). => [report, backup path]
    def validate_and_write!(document, pdf, season_id)
      @sha256 = Digest::SHA256.file(pdf).hexdigest
      link = SourceLink.call(pdf_path: pdf.to_s, data_root: @data_root)
      file_date = pdf.basename.to_s[FILE_DATE_RE, :date]
      report = Validation.call(document, meeting_date: link['dates'].to_s[0, 10].presence || file_date)
      lt4 = Lt4Writer.call(document, season_id:, link:, pdf_sha256: @sha256, fallback_date: file_date)
      [report, write!(lt4)]
    end

    # 'pdfs/<season>/<file>.pdf' => season id (Integer), nil when the parent folder is not a season.
    def season_of(pdf) = ExtractionPaths.season_folder(pdf, PDF_FOLDER)&.to_i

    # '<base>.pdf' => '<output folder>/<base>-lt4.json' (PdfResults::ExtractionPaths)
    def output_path(pdf, season_id)
      folder = @output_dir.present? ? Pathname.new(@output_dir).expand_path : guard.root.join(OUTPUT_FOLDER, season_id.to_s)
      folder.join("#{pdf.basename('.*')}#{ExtractionPaths::LT4_SUFFIX}")
    end

    # nil when the output can be written, else the reason (see the class notes).
    def existing_output_refusal
      return unless File.exist?(@lt4_path)
      return "output already exists (force=1 to replace it): #{@lt4_path}" unless @force

      source = begin
        JSON.parse(File.read(@lt4_path)).then { |data| data.is_a?(Hash) ? data.dig('_meta', 'source') : nil }
      rescue JSON::ParserError, SystemCallError
        nil
      end
      return if source == Lt4Writer::SOURCE

      "output exists and was not written by this extraction (_meta.source: #{source.inspect}): never replaced: #{@lt4_path}"
    end

    # The forced profile, else the one of the first page that ProfileRegistry detects.
    def choose_profile(pages)
      return ProfileRegistry.find(@profile_id) || raise(ArgumentError, "unknown profile '#{@profile_id}'") if @profile_id

      pages.each do |words|
        profile = ProfileRegistry.detect(Geometry::LineBuilder.call(words))
        return profile if profile
      end
      nil
    end

    # [first, last] page numbers (nil, nil: every page).
    def page_range
      case @pages
      when nil, '' then [nil, nil]
      when Range then [@pages.begin&.to_i, @pages.end&.to_i]
      when Array, Integer then [Array(@pages).first.to_i, Array(@pages).last.to_i]
      else parse_page_range(@pages.to_s)
      end
    end

    # "3-5" => [3, 5], "4" => [4, 4]
    def parse_page_range(text)
      match = text.strip.match(/\A(?<from>\d+)(?:\s*-\s*(?<to>\d+))?\z/)
      raise ArgumentError, "invalid page range '#{text}' (expected <from>-<to>)" unless match

      [match[:from].to_i, (match[:to] || match[:from]).to_i]
    end

    # Backs up a replaced output, then writes the new one atomically (temp file in the same folder + rename).
    # Returns the backup path (nil when nothing was replaced).
    def write!(lt4)
      FileUtils.mkdir_p(@lt4_path.dirname)
      backup = backup_existing!
      temp = @lt4_path.dirname.join(".#{@lt4_path.basename}.#{Process.pid}.tmp")
      File.write(temp, JSON.pretty_generate(lt4))
      File.rename(temp, @lt4_path)
      backup
    ensure
      FileUtils.rm_f(temp) if temp && File.exist?(temp)
    end

    def backup_existing!
      return unless File.exist?(@lt4_path)

      DataFix::SourceResolver.new.next_backup_path_for(@lt4_path.to_s).tap { |path| FileUtils.cp(@lt4_path, path) }
    end

    def ok_message(report, backup)
      text = "extracted: #{report['events']} events, #{report['results']} results " \
             "(#{report['errors']} errors, #{report['warnings']} warnings)"
      backup ? "#{text}; previous output backed up as #{File.basename(backup)}" : text
    end

    # (0.20.45) The message is kept whole up to MESSAGE_LIMIT: each reader cuts it to its own length (ScanState 500,
    # the events 200), and pdf_results:regress cuts it only once the PDF folder is out of it (Regress::Summary).
    def failed(message) = result(:failed, message.to_s.truncate(MESSAGE_LIMIT))

    def result(status, message, profile_id: nil, backup_path: nil)
      Result.new(status:, message:, lt4_path: @lt4_path&.to_s, profile_id:, report: @report, backup_path:)
    end
  end
end

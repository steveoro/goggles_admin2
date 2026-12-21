# frozen_string_literal: true

require 'open3'
require 'tmpdir'

#
# = Result PDF tasks (geometry extraction)
#
#   Tools for developing and checking the coordinate-based result PDF extraction.
#
#-- ---------------------------------------------------------------------------
#++
namespace :pdf_results do # rubocop:disable Metrics/BlockLength
  desc <<~DESC
    Extracts a result PDF by word coordinates and a layout profile into a native LT4 source for Data-Fix
    (PdfResults::Extraction; no LLM). The PDF must lie in crawler/data/pdfs/<season>/; the output is
    crawler/data/results.new/<season>/<pdf base>-lt4.json.
    Args: pdf=<path> [profile=<id>] [pages=<from>-<to>] [force=1] [out=<dir>]
      - profile: force a layout profile (default: detected);
      - pages: read only these pages (e.g. 3-5);
      - force=1: replace a previous output of this extraction (backed up as '<base>-lt4.orig[-N].json' first;
        a file not written by this extraction is never replaced);
      - out: write into this folder instead (dry runs).
    Prints the validation report (profile, pages, events, results, relays, coverage, flags, first flagged rows) and
    the output path; exits with 1 when the status is 'failed' or 'no_profile'.
  DESC
  task extract: :environment do
    pdf = ENV.fetch('pdf', nil)
    if pdf.blank?
      warn 'Usage: pdf_results:extract pdf=<path> [profile=<id>] [pages=<from>-<to>] [force=1] [out=<dir>]'
      exit 1
    end

    result = PdfResults::Extraction.call(
      pdf_path: File.expand_path(pdf), profile: ENV.fetch('profile', nil).presence, pages: ENV.fetch('pages', nil).presence,
      force: ENV.fetch('force', nil).to_s == '1', output_dir: ENV.fetch('out', nil).presence
    )
    puts "Status:   #{result.status} - #{result.message}"
    report = result.report
    if report
      coverage = report['coverage'] || {}
      worst = coverage['worst_page']
      puts "Profile:  #{result.profile_id}"
      puts "Pages:    #{report['pages']}"
      puts "Events:   #{report['events']} (printed ranks: #{report['rank_scopes'].map { |scope, count| "#{scope} #{count}" }.join(', ')})"
      puts "Results:  #{report['results']} (relays: #{report['relays']}, relay swimmers: #{report['relay_swimmers']})"
      puts "Coverage: #{coverage['overall'] ? format('%.2f%%', coverage['overall'] * 100) : '-'}" \
           "#{" (worst: page #{worst['page']}, #{format('%.2f%%', worst['ratio'] * 100)})" if worst}"
      puts "Flags:    #{report['errors']} errors, #{report['warnings']} warnings" \
           "#{" - #{report['flags'].map { |code, count| "#{code} #{count}" }.join(', ')}" if report['flags'].present?}"
      Array(report['flagged']).first(20).each do |row|
        puts "  p.#{row['page'] || '-'} #{row['severity'].ljust(5)} #{row['code']}: " \
             "#{[row['event'], row['name']].compact.join(' / ')} - #{row['message']}"
      end
    end
    puts "Output:   #{result.lt4_path}" if result.lt4_path
    exit 1 if %i[failed no_profile].include?(result.status)
  end

  desc <<~DESC
    Scores an extracted LT4 file against a truth LT4 file (result recall, times, names, laps, relays, ...), each
    measure next to the plan's target (PdfResults::Scoring).
    Args: candidate=<lt4.json> truth=<lt4.json> [limit=<n>|all]
      - limit: how many missing / extra / mismatch samples to print (default 20; 'all' prints every one).
    Prints the report; exits with 1 when a file is missing.
  DESC
  task score: :environment do
    candidate = ENV.fetch('candidate', nil)
    truth = ENV.fetch('truth', nil)
    [candidate, truth].each do |path|
      next if path.present? && File.file?(path)

      warn "File not found: #{path.inspect} (usage: pdf_results:score candidate=<lt4.json> truth=<lt4.json>)"
      exit 1
    end

    limit = ENV.fetch('limit', nil).to_s
    limit = limit == 'all' ? nil : (limit.to_i.nonzero? || PdfResults::Scoring::SAMPLE_LIMIT)
    report = PdfResults::Scoring.call(JSON.parse(File.read(candidate)), JSON.parse(File.read(truth)), limit:)
    puts PdfResults::Scoring.format(report)
  end

  desc <<~DESC
    Read-only report "PDF against DB": compares the results of a PDF extraction with the results committed in the
    DB for one meeting (PdfResults::DbComparison: category, rank, time, DSQ, notes, out of race, points, team, laps,
    relay swimmers and legs; rows only in the PDF / only in the DB). Writes nothing to the DB.
    Args: (lt4=<lt4.json> | pdf=<result PDF>) meeting_id=<id> [limit=<n>|all] [out=<file.json>]
      - lt4: an LT4 file written by pdf_results:extract;
      - pdf: a result PDF in crawler/data/pdfs/<season>/ or archived in crawler/data/pdfs.done/<season>/,
        extracted first into a temporary folder (never into crawler/data/results.new);
      - limit: how many rows of each list to print (default 30; 'all' prints every one);
      - out: also write the full report as JSON to this file.
    Prints the summary tables, the differences grouped by field and the rows on one side only; exits with 1 when
    the input is missing or unreadable, the meeting does not exist or the extraction fails.
  DESC
  task compare_db: :environment do
    lt4 = ENV.fetch('lt4', nil).presence
    pdf = ENV.fetch('pdf', nil).presence
    meeting_id = ENV.fetch('meeting_id', nil).to_i
    usage = 'Usage: pdf_results:compare_db (lt4=<lt4.json> | pdf=<result PDF>) meeting_id=<id> [limit=<n>|all] [out=<file.json>]'
    if (lt4.nil? == pdf.nil?) || meeting_id <= 0
      warn usage
      exit 1
    end

    begin
      limit = PdfResults::RakeArgs.limit(ENV.fetch('limit', nil), default: 30)
      out = PdfResults::RakeArgs.out_path(ENV.fetch('out', nil))
    rescue ArgumentError => e
      warn "#{usage}\n  #{e.message}"
      exit 1
    end
    compare = lambda do |lt4_path|
      report = PdfResults::DbComparison.call(lt4_path:, meeting_id:)
      puts PdfResults::DbComparison::Formatter.call(report, limit:)
      if out
        File.write(out, JSON.pretty_generate(report.to_h))
        puts '', "Full report written to #{out}"
      end
    end

    if lt4
      compare.call(File.expand_path(lt4))
    else
      Dir.mktmpdir('pdf_compare_db') do |dir|
        path = File.expand_path(pdf)
        result = PdfResults::Extraction.call(pdf_path: path, output_dir: dir, season_id: PdfResults::ExtractionPaths.pdf_season_id(path))
        puts "Extraction: #{result.status} - #{result.message}#{" (profile #{result.profile_id})" if result.profile_id}", ''
        unless result.ok?
          warn "Extraction failed: #{result.message}"
          exit 1
        end
        compare.call(result.lt4_path)
      end
    end
  rescue PdfResults::DbComparison::Error => e
    warn "Comparison refused: #{e.message}"
    exit 1
  end

  desc <<~DESC
    Read-only report "PDF against crawl": compares the results of a PDF extraction with a crawl LT4 of the same meeting
    (PdfResults::CrawlComparison on PdfResults::Scoring: results paired by swimmer name and year, relays by name or
    team; time, category, rank, gender, team, name, DSQ, laps; rows only in the PDF / only in the crawl; event genders).
    Args: pdf=<result PDF | PDF LT4> crawl=<crawl LT4> [imported=1 [season=<id>]] [limit=<n>|all] [out=<file.json>]
      - pdf: a result PDF in crawler/data/pdfs/<season>/ or archived in crawler/data/pdfs.done/<season>/, extracted
        first into a temporary folder (never into crawler/data/results.new), or an LT4 file written from one;
      - crawl: the LT4 file of the crawl (results.new/<season>/ or results.done/<season>/), with results (a manifest
        LT4 or an LT2 file is refused);
      - imported=1: compare the crawl as Data-Fix would store it (PdfResults::CrawlComparison::Imported: categories
        by Data-Fix's rule, e.g. a FICR crawl's from the year of birth; individual ranks per event, category and
        gender); season: the crawl's season (default: the name of the crawl's folder);
      - limit: how many rows of each list to print (default 30; 'all' prints every one);
      - out: also write the full report as JSON to this file.
  DESC
  task compare_crawl: :environment do # rubocop:disable Metrics/BlockLength
    pdf = ENV.fetch('pdf', nil).presence
    crawl = ENV.fetch('crawl', nil).presence
    extract = pdf.to_s.downcase.end_with?('.pdf')
    usage = 'Usage: pdf_results:compare_crawl pdf=<result PDF | PDF LT4> crawl=<crawl LT4> [imported=1 [season=<id>]] ' \
            '[limit=<n>|all] [out=<file.json>] (the LT4 files must exist)'
    unless pdf && crawl && File.file?(crawl) && (extract || File.file?(pdf))
      warn usage
      exit 1
    end

    begin
      limit = PdfResults::RakeArgs.limit(ENV.fetch('limit', nil), default: 30)
      out = PdfResults::RakeArgs.out_path(ENV.fetch('out', nil))
    rescue ArgumentError => e
      warn "#{usage}\n  #{e.message}"
      exit 1
    end
    crawl_lt4 = JSON.parse(File.read(crawl))
    unless PdfResults::CrawlComparison.results?(crawl_lt4)
      warn "#{usage}\n  crawl=#{crawl} holds no results (a manifest LT4, an LT2 file?): nothing to compare"
      exit 1
    end
    season = PdfResults::CrawlComparison::Imported.season_for(crawl, ENV.fetch('season', nil)) if ENV['imported'] == '1'
    abort 'imported=1 needs the season: season=<id>, or the crawl in a <season id> folder' if ENV['imported'] == '1' && !season
    if season
      categories = { recomputed: 'categories by its rule', no_rule: 'categories by its rule',
                     no_meeting_date: 'categories as crawled (no meeting date)', no_swimmers: 'categories as crawled (no swimmers)' }
                   .fetch(PdfResults::CrawlComparison::Imported.categories_rule(crawl_lt4, season))
      crawl_lt4 = PdfResults::CrawlComparison::Imported.call(crawl_lt4, season:)
    end
    compare = lambda do |pdf_lt4|
      report = PdfResults::CrawlComparison.call(JSON.parse(File.read(pdf_lt4)), crawl_lt4)
      puts "PDF LT4: #{pdf_lt4}", "Crawl:   #{File.expand_path(crawl)}"
      puts "Crawl side: as Data-Fix would store it (season #{season.id}: #{categories}, ranks per program)" if season
      puts PdfResults::CrawlComparison::Formatter.call(report, limit:)
      if out
        File.write(out, JSON.pretty_generate(report.to_h))
        puts '', "Full report written to #{out}"
      end
    end

    if extract
      Dir.mktmpdir('pdf_compare_crawl') do |dir|
        path = File.expand_path(pdf)
        result = PdfResults::Extraction.call(pdf_path: path, output_dir: dir, season_id: PdfResults::ExtractionPaths.pdf_season_id(path))
        puts "Extraction: #{result.status} - #{result.message}#{" (profile #{result.profile_id})" if result.profile_id}", ''
        unless result.ok?
          warn "Extraction failed: #{result.message}"
          exit 1
        end
        compare.call(result.lt4_path)
      end
    else
      compare.call(File.expand_path(pdf))
    end
  end

  desc <<~DESC
    Checks a prepared re-import from a result PDF against the meeting in the DB before its commit
    (DataFix::CorrectionGate): every DB row the PDF pairs targeted by exactly one staged row, creates only for the
    rows only in the PDF, no deletion without purge mode, moves only where the category or gender differs, no team
    change, no new team, new swimmers only among the rows only in the PDF, Phase 5 verdict not blocked.
    Writes nothing to the DB nor to any file but out=.
    Args: lt4=<lt4.json> meeting_id=<id> [out=<file.json>]
      - lt4: the LT4 source of a Data-Fix run prepared up to Phase 5 (its phase files next to it, rows staged);
      - meeting_id: the meeting to check (must be the Phase 1 meeting);
      - out: also write the gate result as JSON to this file.
    Prints the expected outcome and each check with its offending rows; exits with 1 when the gate fails or the
    input is missing (no phase files), with 0 when it passes or does not apply (not a PDF source, no results).
  DESC
  task gate: :environment do
    lt4 = ENV.fetch('lt4', nil).presence
    meeting_id = ENV.fetch('meeting_id', nil).to_i
    if lt4.nil? || meeting_id <= 0
      warn 'Usage: pdf_results:gate lt4=<lt4.json> meeting_id=<id> [out=<file.json>]'
      exit 1
    end

    pipeline = DataFix::Pipeline.for(File.expand_path(lt4))
    missing = (1..5).reject { |phase| pipeline.phase_exists?(phase) }
    unless File.file?(pipeline.source_path) && missing.empty?
      what = missing.map { |phase| "phase #{phase}" }.join(', ').presence || 'the LT4 file'
      warn "Gate refused: #{pipeline.source_path} is not a prepared source (missing: #{what})"
      exit 1
    end

    result = DataFix::CorrectionGate.new(pipeline:, meeting_id:).call
    puts DataFix::CorrectionGate::Formatter.call(result)
    out = ENV.fetch('out', nil).presence
    if out
      File.write(out, JSON.pretty_generate(result.to_h))
      puts '', "Gate result written to #{out}"
    end
    exit 1 if result.fail?
  end

  desc <<~DESC
    Regression check of the result PDF reader (PdfResults::Regress): reads every result PDF of
    crawler/data/pdfs/<season>/ and pdfs.done/<season>/ with the current code and compares each with the stored
    baseline (tmp/pdf_regress/<season>.json): flag counts, report counts, and the result rows paired by event,
    swimmer, year and time, grouped by the fields that changed, plus the rows removed or added. Read-only: each PDF
    is extracted into a temporary folder, never into results.new. About 10 minutes for three seasons.
    Run it before committing any change to the reader, the profiles or the tokens.
    Args: seasons=<id,id> [save=1] [only=<text>] [limit=<n>|all]
      - save=1: read every PDF and write the baseline of each season (refused with only=);
      - only: read only the PDFs whose file name contains this text (compares only those);
      - limit: rows printed per list (default 10; 'all' prints every one).
    Exits with 1 on a usage error or when a season has no readable baseline to compare with (nothing read), and
    after a save=1 that found no PDF for a season (its baseline is kept).
  DESC
  task regress: :environment do # rubocop:disable Metrics/BlockLength
    seasons = ENV.fetch('seasons', '').split(',').map(&:strip).reject(&:empty?).map(&:to_i)
    save = ENV.fetch('save', nil).to_s == '1'
    only = ENV.fetch('only', nil).presence
    usage = 'Usage: pdf_results:regress seasons=<id,id> [save=1] [only=<text>] [limit=<n>|all] (save=1 refuses only=)'
    if seasons.empty? || (save && only)
      warn usage
      exit 1
    end

    begin
      limit = PdfResults::RakeArgs.limit(ENV.fetch('limit', nil), default: 10)
    rescue ArgumentError => e
      warn "#{usage}\n  #{e.message}"
      exit 1
    end
    baseline = PdfResults::Regress::Baseline.new
    # Every baseline parsed before the first PDF is read: a missing or corrupt one stops the run at once.
    stored_pdfs = {}
    unless save
      missing = seasons.reject { |season| baseline.exist?(season) }
      missing.each { |season| warn "No baseline for season #{season}: #{baseline.path(season)} (run with save=1 first)" }
      exit 1 if missing.any?

      seasons.each do |season|
        pdfs = baseline.read(season).fetch('pdfs')
        raise TypeError, "'pdfs' is a #{pdfs.class}" unless pdfs.is_a?(Hash)

        stored_pdfs[season] = pdfs
      rescue JSON::ParserError, KeyError, TypeError, NoMethodError => e
        warn "Baseline of season #{season} unreadable: #{baseline.path(season)} (#{e.class}; run with save=1 again)"
        exit 1
      end
    end

    formatter = PdfResults::Regress::Formatter
    runner = PdfResults::Regress::Runner.new(seasons:, only:)
    not_saved = []
    reports = seasons.map do |season|
      total = runner.pdfs(season).size
      index = 0
      current = runner.summaries(season) { |name, summary| puts formatter.progress_line(index += 1, total, name, summary) }
      if save && current.empty?
        not_saved << season
        kept = baseline.exist?(season) ? "#{baseline.path(season)} kept" : 'no baseline file for it'
        warn "Baseline not written: no PDF found for season #{season} in pdfs/ or pdfs.done/ (#{kept})"
        next "Season #{season}: no PDF, baseline not written"
      end
      next "Baseline written: #{baseline.write(season, current)}" if save

      stored = stored_pdfs.fetch(season)
      stored = stored.select { |name, _summary| name.include?(only) } if only
      results = (stored.keys | current.keys).sort.index_with { |name| PdfResults::Regress::Diff.call(stored[name], current[name], data_root: runner.data_root) }
      blocks = results.reject { |_name, result| result.kind == :unchanged }.map { |name, result| formatter.pdf_block(name, result, limit:) }
      [formatter.season_line(season, results, current), *blocks].join("\n\n")
    end
    puts '', reports.join("\n\n")
    puts '', 'Notes:', *runner.notes.map { |note| "  #{note}" } if runner.notes.any?
    exit 1 if not_saved.any?
  end

  desc <<~DESC
    Writes the TSV word boxes of one PDF page (pdftotext -tsv) as a spec fixture.
    Args: pdf=<path> page=<n> out=<path under spec/fixtures/pdf_results/>
  DESC
  task fixture: :environment do
    pdf = ENV.fetch('pdf', nil)
    page = ENV.fetch('page', nil).to_i
    out = ENV.fetch('out', nil)
    if pdf.blank? || !File.file?(pdf) || page < 1 || out.blank?
      warn 'Usage: pdf_results:fixture pdf=<path> page=<n> out=<path under spec/fixtures/pdf_results/> (pdf must exist)'
      exit 1
    end

    root = Rails.root.join('spec/fixtures/pdf_results').to_s
    target = File.expand_path(out, Rails.root)
    unless target.start_with?("#{root}/")
      warn "Refusing to write outside spec/fixtures/pdf_results/: #{out}"
      exit 1
    end

    stdout, stderr, status = Open3.capture3('pdftotext', '-tsv', '-f', page.to_s, '-l', page.to_s, pdf, '-')
    unless status.success?
      warn "pdftotext failed: #{stderr}"
      exit 1
    end

    FileUtils.mkdir_p(File.dirname(target))
    File.write(target, stdout)
    puts "Written #{target} (#{stdout.lines.size} lines)"
  end
end

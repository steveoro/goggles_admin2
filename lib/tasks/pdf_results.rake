# frozen_string_literal: true

require 'open3'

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

# frozen_string_literal: true

require 'open3'

#
# = Result PDF tasks (geometry extraction)
#
#   Tools for developing and checking the coordinate-based result PDF extraction.
#
#-- ---------------------------------------------------------------------------
#++
namespace :pdf_results do
  desc <<~DESC
    Scores an extracted LT4 file against a truth LT4 file (result recall, times, names, laps, ...).
    Args: candidate=<lt4.json> truth=<lt4.json>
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

    report = PdfResults::Scoring.call(JSON.parse(File.read(candidate)), JSON.parse(File.read(truth)))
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

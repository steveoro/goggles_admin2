# frozen_string_literal: true

namespace :external_watch do
  desc <<~DESC
    Checks the FICR and Go&Swim event lists against the Season board season now (ExternalWatchJob, origin 'operator':
    one request per FICR year and one to Go&Swim, or the answer of a check younger than 10 minutes), then prints each
    site's counts and the season's matches (sure, probable, ambiguous; 0.20.32). Writes only the ops table
    'external_listings' and an 'external_watch.checked' event.
  DESC
  task check: :environment do
    summary = ExternalWatchJob.perform_now(origin: 'operator')
    abort('No Season board season.') if summary.nil?

    puts("Check failed: #{summary.error}") if summary.error
    summary.sites.each do |site|
      line = site.error ? "failed: #{site.error}" : "#{site.listings} listings, #{site.sure} sure, #{site.probable} probable, #{site.ambiguous} ambiguous"
      line += ' (answer reused)' if site.reused
      line += ' (exactly 100 events: the list may be capped)' if site.cap_hint
      puts("#{site.site}: #{line}")
    end
    matches = Ops::ExternalListing.for_season(summary.season_id).where(verdict: %w[sure probable ambiguous]).order(:first_date, :site)
    puts("\n#{matches.size} matches:") if matches.any?
    matches.each do |listing|
      rows = listing.fin_event_id || listing.candidate_ids.join('/')
      puts(format('  %<verdict>-9s %<site>-9s %<date>s %<status>-9s %<rows>-14s %<title>s',
                  verdict: listing.verdict, site: listing.site, date: listing.first_date, status: listing.status, rows:, title: listing.title))
    end
  end
end

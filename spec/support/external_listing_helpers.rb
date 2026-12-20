# frozen_string_literal: true

# Ops::ExternalListing rows for the external watcher specs (0.20.33). +overrides+: any column (external_id, site,
# fin_event_id, verdict, status, candidates, first_date, season_id, title, ...).
module ExternalListingHelpers
  def external_listing!(**overrides)
    attrs = { external_id: "2026/22/#{SecureRandom.random_number(100_000)}", site: 'ficr', fin_event_id: '150645', verdict: 'sure', status: 'new',
              first_date: Date.new(2026, 11, 22), season_id: 262, title: 'Campionato indoor open nuoto master', town: 'Noci',
              first_seen_at: Time.zone.local(2026, 12, 19, 8), last_seen_at: Time.zone.local(2026, 12, 19, 8) }.merge(overrides)
    attrs[:candidates] ||= [attrs[:fin_event_id]].compact
    attrs[:last_date] ||= attrs[:first_date]
    attrs[:url] ||= if attrs[:site] == 'ficr'
                      "https://nuoto.ficr.it/#/NUO/programma/x/#{attrs[:external_id]}"
                    else
                      "https://risultati.goandswim.it/evento/#{attrs[:external_id].delete('/')}"
                    end
    Ops::ExternalListing.create!(**attrs)
  end
end

RSpec.configure { |config| config.include(ExternalListingHelpers) }

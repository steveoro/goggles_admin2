# frozen_string_literal: true

require 'rails_helper'
require 'rake'

# 'external_watch:check' (0.20.32): the operator check of the FICR and Go&Swim lists from the console (ExternalWatchJob,
# origin 'operator'), then the matches of the season. No request leaves the spec (the job is stubbed).
RSpec.describe 'external_watch:check' do # rubocop:disable RSpec/DescribeClass
  let(:task) { Rake::Task['external_watch:check'] }
  let(:season) { Struct.new(:id, :begin_date, :end_date).new(262, Date.new(2026, 9, 1), Date.new(2027, 8, 31)) }
  let(:site) { ExternalWatch::Run::SiteSummary.new(site: 'ficr', listings: 17, sure: 1, probable: 1, ambiguous: 0, error: nil, reused: false, cap_hint: false) }
  let(:failed) { ExternalWatch::Run::SiteSummary.new(site: 'goandswim', listings: 0, sure: 0, probable: 0, ambiguous: 0, error: 'Go&Swim: HTTP 500', reused: false, cap_hint: false) }

  def run_task
    task.reenable
    capture = StringIO.new
    original = $stdout
    $stdout = capture
    task.invoke
    capture.string
  ensure
    $stdout = original
  end

  def listing!(external_id, verdict, fin_event_id, title, status: 'new')
    Ops::ExternalListing.create!(site: 'ficr', external_id:, season_id: 262, title:, first_date: Date.new(2026, 11, 22), last_date: Date.new(2026, 11, 22),
                                 url: "https://nuoto.ficr.it/#/NUO/programma/x/#{external_id}", verdict:, fin_event_id:, candidates: [fin_event_id].compact,
                                 status:, first_seen_at: Time.current, last_seen_at: Time.current)
  end

  before(:each) do
    Rails.application.load_tasks unless Rake::Task.task_defined?('external_watch:check')
    allow(SeasonBoard::Builder).to receive(:latest_season).and_return(season)
    allow(ExternalWatchJob).to receive(:perform_now).and_return(ExternalWatch::Run::Summary.new(season_id: 262, sites: [site, failed], error: nil))
  end

  it "runs the operator's check and prints each site's counts, then the season's matches but the unmatched ones" do
    listing!('2026/22/2000', 'sure', '150645', 'Campionato indoor open nuoto master')
    listing!('2026/67/10639', 'probable', '150121', 'Swim Mi Cup X-Master 2026')
    listing!('2026/39/1', 'unmatched', nil, 'Campionati Reg Invernali Lifesaving')

    output = run_task

    expect(ExternalWatchJob).to have_received(:perform_now).with(origin: 'operator')
    expect(output).to include('ficr: 17 listings, 1 sure, 1 probable, 0 ambiguous', 'goandswim: failed: Go&Swim: HTTP 500')
    expect(output).to include('sure', '150645', 'Campionato indoor open nuoto master', 'probable', '150121')
    expect(output).not_to include('Lifesaving')
  end

  it 'prints the summary error and the matches it has (none) when the check could not run' do
    allow(ExternalWatchJob).to receive(:perform_now).and_return(ExternalWatch::Run::Summary.new(season_id: 262, sites: [], error: 'ops DB not available'))

    expect(run_task).to include('ops DB not available')
  end
end

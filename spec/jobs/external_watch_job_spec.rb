# frozen_string_literal: true

require 'rails_helper'
require 'fugit'

RSpec.describe ExternalWatchJob do
  let(:season) { Struct.new(:id, :begin_date, :end_date).new(262, Date.new(2026, 9, 1), Date.new(2027, 8, 31)) }
  let(:site) { ExternalWatch::Run::SiteSummary.new(site: 'ficr', listings: 17, sure: 11, probable: 1, ambiguous: 0, error: nil, reused: false, cap_hint: false) }
  let(:summary) { ExternalWatch::Run::Summary.new(season_id: 262, sites: [site], error: nil) }

  before(:each) do
    allow(SeasonBoard::Builder).to receive(:latest_season).and_return(season)
    allow(ExternalWatch::Run).to receive(:call).and_return(summary)
    allow(SeasonBoard::Notifier).to receive(:ping)
  end

  it 'refuses an automatic run while the opt-in switch auto_external_watch is off (the default): no request at all' do
    expect(described_class.perform_now(origin: 'auto')).to eq(:refused)
    expect(ExternalWatch::Run).not_to have_received(:call)
  end

  it 'runs an automatic check with the switch on, without reusing a stored answer, and logs it' do
    DataFix::Automation.store!(:auto_external_watch, true)

    expect(described_class.perform_now(origin: 'auto')).to eq(summary)
    expect(ExternalWatch::Run).to have_received(:call).with(season:, reuse_within: nil)
    expect(Ops::Event.order(:id).last).to have_attributes(kind: 'external_watch.checked', actor: 'system', season_id: 262,
                                                          data: include('ficr' => include('listings' => 17, 'sure' => 11)))
    expect(SeasonBoard::Notifier).to have_received(:ping) # (0.20.33: the open boards reload their rows and flags)
  end

  it 'refuses an automatic run with the master switch off, even with auto_external_watch on' do
    DataFix::Automation.store!(:auto_external_watch, true)
    DataFix::Automation.store!(:enabled, false)

    expect(described_class.perform_now(origin: 'auto')).to eq(:refused)
  end

  it "runs the operator's check whatever the switches, reusing an answer younger than 10 minutes" do
    expect(described_class.perform_now(origin: 'operator')).to eq(summary)
    expect(ExternalWatch::Run).to have_received(:call).with(season:, reuse_within: 10.minutes)
    expect(Ops::Event.order(:id).last).to have_attributes(kind: 'external_watch.checked', actor: 'operator')
  end

  it 'logs a failed site as a warning' do
    failed = site.with(error: 'FICR 2027: HTTP 503', listings: 0, sure: 0, probable: 0)
    allow(ExternalWatch::Run).to receive(:call).and_return(summary.with(sites: [failed]))

    described_class.perform_now(origin: 'operator')

    expect(Ops::Event.order(:id).last).to have_attributes(kind: 'external_watch.checked', level: 'warning')
  end

  it 'takes a run without an origin for an automatic one (refused with the switch off)' do
    expect(described_class.perform_now).to eq(:refused)
  end

  it 'runs once a day from config/recurring.yml, without arguments (so as an automatic run)' do
    task = ActiveSupport::ConfigurationFile.parse(Rails.root.join('config/recurring.yml')).dig('production', 'external_watch')
    expect(task).to include('class' => described_class.name, 'queue' => 'default')
    expect(task).not_to have_key('args')
    expect(Fugit.parse(task['schedule'])).to be_a(Fugit::Cron)
  end

  it 'does nothing without a board season' do
    allow(SeasonBoard::Builder).to receive(:latest_season).and_return(nil)

    expect(described_class.perform_now(origin: 'operator')).to be_nil
    expect(ExternalWatch::Run).not_to have_received(:call)
  end
end

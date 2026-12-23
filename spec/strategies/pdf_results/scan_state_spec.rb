# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::ScanState do
  include ActiveSupport::Testing::TimeHelpers

  around(:each) { |example| I18n.with_locale(:en) { example.run } }

  let(:pdf) { "/tmp/scan-state-spec/pdfs/242/#{SecureRandom.hex(4)}.pdf" }
  let(:extraction) do
    PdfResults::Extraction::Result.new(status: :ok, message: 'extracted', lt4_path: '/x-lt4.json', profile_id: 'fin', report: { 'profile' => 'fin', 'results' => 5 })
  end

  def read = described_class.read(pdf)

  it 'treats a state without an engine key as a legacy scan' do
    state = described_class.new({ 'status' => 'done', 'result_format_type' => '3-finlazio', 'page_count' => 2, 'last_index' => 2 })
    expect(state).to have_attributes(engine: 'legacy', legacy?: true, extraction?: false, full_parse?: true, outcome: nil, report: nil, lt4_written?: false)
    expect(state.label).to eq(I18n.t('sources.pdfs.scan.states.parsed', family: '3-finlazio', count: 2))
    expect(state.short_label).to eq(I18n.t('sources.pdfs.scan.badges.parsed'))
  end

  it 'queues a legacy scan by default and an extraction on request; both are pending (the shared refusal) until stale' do
    described_class.queue!(pdf)
    expect(read).to have_attributes(engine: 'legacy', pending?: true)
    described_class.queue!(pdf, { force: true }, engine: 'profile')
    expect(read).to have_attributes(engine: 'profile', pending?: true, label: I18n.t('sources.pdfs.extract.states.queued'), tone: 'info')
    travel_to(4.hours.from_now) { expect(read).to have_attributes(pending?: false, stale?: true, label: I18n.t('sources.pdfs.scan.states.stale')) }
  end

  it 'keeps the engine of the queued state when the job starts' do
    described_class.queue!(pdf, {}, engine: 'profile')
    described_class.start!(pdf, {})
    expect(read).to have_attributes(engine: 'profile', running?: true)
  end

  it 'stores an extraction outcome without touching the legacy readers' do
    described_class.queue!(pdf, {}, engine: 'profile')
    described_class.finish_extraction!(pdf, extraction)
    expect(read).to have_attributes(status: 'done', extraction?: true, outcome: 'ok', profile: 'fin', lt4_path: '/x-lt4.json', lt4_written?: true,
                                    full_parse?: false, result_format_type: nil, tone: 'success', short_label: 'extracted',
                                    label: 'extracted with fin', report: { 'profile' => 'fin', 'results' => 5 })
  end

  it 'labels no_profile, exists and failed' do
    { no_profile: ['warning', 'needs a profile'], exists: %w[success extracted], failed: ['danger', 'extraction failed'] }.each do |status, (tone, badge)|
      described_class.finish_extraction!(pdf, extraction.with(status:, message: 'why'))
      expect(read).to have_attributes(tone:, short_label: badge)
    end
    expect(read.label).to eq('extraction failed: why')
    expect(read).to have_attributes(status: 'failed', error: 'why')
  end

  describe 'the layout profile chosen by the operator (0.20.57)' do
    it 'is kept by every later run, a legacy scan included, until another choice or the automatic one', :aggregate_failures do
      described_class.queue!(pdf, {}, engine: 'profile', forced_profile: 'niagara')
      expect(read.forced_profile).to eq('niagara')
      described_class.start!(pdf, {}, engine: 'profile')
      described_class.finish_extraction!(pdf, extraction)
      expect(read).to have_attributes(outcome: 'ok', profile: 'fin', forced_profile: 'niagara')
      described_class.queue!(pdf, {}, engine: 'profile', origin: 'auto')
      expect(read.forced_profile).to eq('niagara')
      described_class.queue!(pdf)
      expect(read).to have_attributes(engine: 'legacy', forced_profile: 'niagara')
      described_class.queue!(pdf, {}, engine: 'profile', forced_profile: 'ficr')
      expect(read.forced_profile).to eq('ficr')
      described_class.queue!(pdf, {}, engine: 'profile', forced_profile: nil)
      expect(read.forced_profile).to be_nil
    end
  end

  it 'drops an extraction when a legacy scan is queued' do
    described_class.finish_extraction!(pdf, extraction)
    described_class.queue!(pdf)
    expect(read).to have_attributes(engine: 'legacy', outcome: nil, report: nil, lt4_path: nil)
  end
end

# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::Automation do
  it 'is on by default (no stored setting), but for the opt-in automatic result-PDF extraction' do
    expect(described_class::SWITCHES.map { |switch| described_class.enabled?(switch) }).to eq([true, true, true, true, false, false, false])
    expect(described_class::OPT_IN).to eq(%i[auto_pdf_extract auto_crawl_fallback auto_external_watch])
    expect(described_class).not_to be_paused
  end

  it 'stores a switch and records an automation.switched event' do
    expect(described_class.store!(:auto_extract, '0', user_id: 7)).to be false
    expect(described_class.enabled?(:auto_extract)).to be false
    expect(described_class.enabled?(:auto_prepare)).to be true
    event = Ops::Event.order(:id).last
    expect(event).to have_attributes(kind: 'automation.switched', subject_key: 'automation.auto_extract', actor: 'operator')
    expect(event.data).to include('switch' => 'auto_extract', 'value' => false, 'user_id' => 7)
    expect(described_class).to be_paused
  end

  it 'turns every sub-switch off with the master switch (their stored values kept)' do
    described_class.store!(:enabled, false)
    expect(described_class.switches.map(&:state)).to eq(%w[off paused paused paused off off off])
    expect(described_class.stored(:auto_prepare)).to be true
  end

  %w[0 false off].each do |value|
    it "forces everything off with ADMIN2_AUTOMATION=#{value}" do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with('ADMIN2_AUTOMATION', '').and_return(value)
      described_class.store!(:auto_pdf_extract, true)
      expect(described_class).to be_env_off
      expect(described_class::SWITCHES.map { |switch| described_class.enabled?(switch) }).to eq([false, false, false, false, false, false, false])
    end
  end

  it 'keeps the master switch on but turns extraction, preparation, the calendar crawl and the PDF extraction off without the ops DB' do
    allow(Ops).to receive(:available?).and_return(false)
    expect(described_class.enabled?).to be true
    expect(described_class.enabled?(:auto_extract)).to be false
    expect(described_class.enabled?(:auto_prepare)).to be false
    expect(described_class.enabled?(:auto_calendar)).to be false
    expect(described_class.enabled?(:auto_pdf_extract)).to be false
    expect(described_class.stored(:auto_pdf_extract)).to be false
  end

  it 'has the auto_calendar switch (0.10.103), on by default, stored under automation.auto_calendar' do
    expect(described_class::KEYS[:auto_calendar]).to eq('automation.auto_calendar')
    expect(described_class.enabled?(:auto_calendar)).to be true
    described_class.store!(:auto_calendar, false)
    expect(described_class.enabled?(:auto_calendar)).to be false
    expect(described_class.enabled?(:auto_prepare)).to be true
  end

  describe 'the auto_pdf_extract switch (P11b, opt-in)' do
    it 'is stored under automation.auto_pdf_extract, off while never stored' do
      expect(described_class::KEYS[:auto_pdf_extract]).to eq('automation.auto_pdf_extract')
      expect(Ops::Setting.fetch('automation.auto_pdf_extract')).to be_nil
      expect(described_class.stored(:auto_pdf_extract)).to be false
      expect(described_class.enabled?(:auto_pdf_extract)).to be false
      expect(described_class.switches.find { |switch| switch.key == :auto_pdf_extract }.state).to eq('off')
    end

    it 'is on once stored true, and off again when stored false (an automation.switched event each time)' do
      expect(described_class.store!(:auto_pdf_extract, '1', user_id: 3)).to be true
      expect(described_class.enabled?(:auto_pdf_extract)).to be true
      expect(Ops::Event.order(:id).last).to have_attributes(kind: 'automation.switched', subject_key: 'automation.auto_pdf_extract')
      described_class.store!(:auto_pdf_extract, false)
      expect(described_class.enabled?(:auto_pdf_extract)).to be false
    end

    it 'counts only a stored true as on (any other stored value is off)' do
      Ops::Setting.store!('automation.auto_pdf_extract', 'yes')
      expect(described_class.enabled?(:auto_pdf_extract)).to be false
    end

    it 'is off with the master switch off (stored on: paused)' do
      described_class.store!(:auto_pdf_extract, true)
      described_class.store!(:enabled, false)
      expect(described_class.enabled?(:auto_pdf_extract)).to be false
      expect(described_class.switches.find { |switch| switch.key == :auto_pdf_extract }.state).to eq('paused')
    end

    it 'does not make the automation look paused while left off' do
      expect(described_class).not_to be_paused
      described_class.store!(:auto_pdf_extract, true)
      expect(described_class).not_to be_paused
    end
  end

  it 'fails closed: a switch that cannot be read (e.g. a locked ops DB) is off' do
    allow(Ops::Setting).to receive(:fetch).and_raise(ActiveRecord::StatementInvalid, 'database is locked')
    expect(described_class::SWITCHES.map { |switch| described_class.enabled?(switch) }).to eq([false, false, false, false, false, false, false])
    expect(described_class.switches.map(&:state)).to eq(%w[off off off off off off off])
  end

  it 'refuses an unknown switch' do
    expect { described_class.enabled?(:commit) }.to raise_error(ArgumentError)
  end
end

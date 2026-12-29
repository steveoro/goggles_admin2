# frozen_string_literal: true

require 'rails_helper'

RSpec.describe GoggleCups::SaveGuard do
  after(:each) { Ops::Database.reset_state! }

  # A registered Outbox script in +state+ (no file on disk).
  def script(state, seq: 980_001, **attributes)
    Ops::SqlScript.create!({ seq:, rel_path: "results.new/262/#{seq}-#{state}.sql", filename: "#{seq}-#{state}.sql", folder: '262',
                             kind: 'manual', sha256: 'c' * 64, state:, applied_locally: true }.merge(attributes))
  end

  it 'allows the save with an empty Outbox' do
    expect(described_class.call).to have_attributes(blocked?: false, count: 0, items: [])
  end

  %w[pending held pushing in_doubt sent failed].each do |state|
    it "blocks the save while a script is #{state}: the server does not have its rows yet" do
      script(state)
      expect(described_class.call).to have_attributes(blocked?: true, count: 1)
    end
  end

  %w[applied executed_unreported missing_remote legacy_sent archived discarded withdrawn missing].each do |state|
    it "allows the save with a script that is #{state}" do
      script(state)
      expect(described_class.call).not_to be_blocked
    end
  end

  it 'takes no account of a script that was not applied to the local DB: it changed nothing' do
    script('held', held_reason: 'not_applied_locally', applied_locally: false)
    expect(described_class.call).not_to be_blocked
  end

  it 'blocks for a script whose local apply is unknown' do
    script('pending', applied_locally: nil)
    expect(described_class.call).to be_blocked
  end

  it 'names the scripts in push order with their state, the first ones only, and counts them all' do
    (1..7).to_a.reverse_each { |index| script(index.even? ? 'sent' : 'pending', seq: 980_000 + index) }
    result = described_class.call

    expect(result.count).to eq(7)
    expect(result.items).to eq(["980001-pending.sql (#{I18n.t('outbox.states.pending')})",
                                "980002-sent.sql (#{I18n.t('outbox.states.sent')})",
                                "980003-pending.sql (#{I18n.t('outbox.states.pending')})",
                                "980004-sent.sql (#{I18n.t('outbox.states.sent')})",
                                "980005-pending.sql (#{I18n.t('outbox.states.pending')})"])
    expect(result.more).to eq(2)
  end

  it 'allows the save when the ops DB is not available (nothing is known about the Outbox)' do
    script('pending')
    allow(Ops).to receive(:available?).and_return(false)
    expect(described_class.call).not_to be_blocked
  end

  it 'allows the save when reading the Outbox fails' do
    allow(Ops::SqlScript).to receive(:in_state).and_raise(ActiveRecord::StatementInvalid, 'no such table')
    expect(described_class.call).not_to be_blocked
  end
end

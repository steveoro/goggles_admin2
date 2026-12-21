# frozen_string_literal: true

require 'rails_helper'

# (0.20.48) The meeting a source's Phase 1 resolved: what ties a source without a FIN id to a row of a year pair.
RSpec.describe SeasonBoard::PhaseOneMeeting, type: :service do
  let(:dir) { Dir.mktmpdir('phase-one-meeting') }
  let(:source) { File.join(dir, '2031-11-09-Trofeo-lt4.json') }
  let(:phase1) { File.join(dir, '2031-11-09-Trofeo-lt4-phase1.json') }

  after(:each) { FileUtils.rm_rf(dir) }

  it 'reads the meeting id of the Phase 1 of a source' do
    File.write(phase1, JSON.generate('data' => { 'id' => 20_149, 'meeting_id' => 1 }))
    expect(described_class.id_for(source)).to eq(20_149)
  end

  it 'falls back to data.meeting_id' do
    File.write(phase1, JSON.generate('data' => { 'meeting_id' => '19876' }))
    expect(described_class.id_for(source)).to eq(19_876)
  end

  it 'gives nil for a missing, empty or broken phase1.json, or a Phase 1 without a meeting', :aggregate_failures do
    expect(described_class.id_for(source)).to be_nil
    File.write(phase1, '')
    expect(described_class.id_for(source)).to be_nil
    File.write(phase1, '{"data": {"id": ')
    expect(described_class.id_for(source)).to be_nil
    File.write(phase1, JSON.generate('data' => { 'id' => nil, 'name' => 'Trofeo' }))
    expect(described_class.id_for(source)).to be_nil
    File.write(phase1, JSON.generate('data' => [1, 2]))
    expect(described_class.id_for(source)).to be_nil
    expect(described_class.id_for(nil)).to be_nil
  end
end

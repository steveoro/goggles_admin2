# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe DataFix::RelayNamesBuilder do
  subject(:builder) { described_class.new(DataFix::SourceResolver.new) }

  let(:tmp_dir) { Dir.mktmpdir('relay_names_builder') }
  let(:path) { File.join(tmp_dir, 'source.json') }
  let(:laps_a) { %w[M|ROSSI|MARIO|1980|T1 M|BIANCHI|LUCA|1981|T1].map { |swimmer| { 'swimmer' => swimmer } } }
  let(:laps_b) { %w[F|VERDI|ANNA|1990|T1 F|NERI|SARA|1991|T1].map { |swimmer| { 'swimmer' => swimmer } } }

  after(:each) { FileUtils.remove_entry(tmp_dir) }

  def write_source(payload)
    File.write(path, JSON.generate(payload))
  end

  it 'finds the LT4 keys (S / M prefix) and the "#2" key of a second relay with the same team and time' do
    write_source('layoutType' => 4, 'events' => [{ 'relay' => true, 'distance' => '4x50', 'stroke' => 'MI', 'eventGender' => 'M',
                                                   'results' => [{ 'team' => 'T1', 'timing' => "2'53.55", 'laps' => laps_a },
                                                                 { 'team' => 'T1', 'timing' => "2'53.55", 'laps' => laps_b }] }])
    keys = Set["1-S4X50MI-120-159-M/T1-2'53.55", "1-S4X50MI-120-159-M/T1-2'53.55#2"]

    names = builder.build_from_source(path, keys)

    expect(names.keys).to match_array(keys.to_a)
    expect(names["1-S4X50MI-120-159-M/T1-2'53.55"][1]).to eq('name' => 'MARIO ROSSI', 'key' => 'ROSSI|MARIO|1980')
    expect(names["1-S4X50MI-120-159-M/T1-2'53.55#2"][2]).to eq('name' => 'SARA NERI', 'key' => 'NERI|SARA|1991')
  end

  it 'finds the staged key of a relay whose team the source prints cut short (F5, 0.20.36: the Phase 2 aliases)' do
    whole = 'ZZ Polisportiva Fantasia Acquatica'
    cut = 'ZZ Polisportiva Fantasia Acquat'
    write_source('layoutType' => 4, 'events' => [{ 'relay' => true, 'distance' => '4x50', 'stroke' => 'MI', 'eventGender' => 'M',
                                                   'results' => [{ 'team' => cut, 'timing' => "2'53.55", 'laps' => laps_a }] }])
    PhaseFileManager.new(DataFix::SourceResolver.new.default_phase_path_for(path, 2))
                    .write!(data: { 'teams' => [{ 'key' => cut }, { 'key' => whole }] }, meta: { 'generator' => 'test' })
    key = "1-S4X50MI-120-159-M/#{whole}-2'53.55"

    expect(builder.build_from_source(path, Set[key]).keys).to eq([key])
  end

  it 'still finds the LT2 keys, which have no prefix' do
    write_source('layoutType' => 2, 'sections' => [{ 'event_length' => '4X50', 'event_stroke' => 'MI', 'session_order' => 1,
                                                     'rows' => [{ 'relay' => true, 'team' => 'T1', 'timing' => "2'53.55", 'laps' => laps_a }] }])

    names = builder.build_from_source(path, Set["1-4X50MI-120-159-M/T1-2'53.55"])

    expect(names["1-4X50MI-120-159-M/T1-2'53.55"][1]['name']).to eq('MARIO ROSSI')
  end

  it 'returns an empty Hash for a missing file or no keys' do
    expect(builder.build_from_source(path, Set['x'])).to eq({})
    write_source('events' => [])
    expect(builder.build_from_source(path, Set.new)).to eq({})
  end
end

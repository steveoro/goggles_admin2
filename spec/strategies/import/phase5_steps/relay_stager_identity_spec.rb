# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# The staging identity of the relays (0.10.128): the second and later relay with the same engine key (program,
# team, time) get a "#2", "#3"... suffix in source order, a rebuild gives the same keys, and the counters count only
# the rows really created.
RSpec.describe Import::Phase5Steps::RelayStager, type: :strategy do
  let(:fixtures_dir) { Rails.root.join('spec/fixtures/import') }
  let(:tmp_dir) { Dir.mktmpdir('relay-stager-identity-') }
  let(:source_path) { File.join(tmp_dir, 'sample-relay-lt4.json') }
  let(:source) { JSON.parse(File.read(fixtures_dir.join('sample-relay-4x50sl-l4.json'))) }
  # The first relay of the fixture (Sample Team A, 4x50 SL mixed, 100-119, 1'40.50) and its engine key.
  let(:relay_a) { source['events'].first['results'].first }
  let(:key_a) { GogglesDb::DataImportMeetingRelayResult.build_import_key('1-M4X50SL-100-119-X', 'Sample Team A', "1'40.50") }

  before(:each) do
    (1..4).each { |phase| FileUtils.cp(fixtures_dir.join("sample-relay-phase#{phase}.json"), File.join(tmp_dir, "sample-relay-lt4-phase#{phase}.json")) }
  end

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def populate!(events = source['events'])
    File.write(source_path, JSON.generate(source.merge('events' => events)))
    Import::Phase5Populator.new(source_path:, progress: Import::Progress::Null.new,
                                **(1..4).to_h { |phase| [:"phase#{phase}_path", File.join(tmp_dir, "sample-relay-lt4-phase#{phase}.json")] }).populate!
  end

  def staged_keys(model = GogglesDb::DataImportMeetingRelayResult)
    model.where(phase_file_path: source_path).order(:id).pluck(:import_key)
  end

  # The first event of the fixture with the relays +results+ only.
  def first_event_with(results) = [source['events'].first.merge('results' => results)]

  def copy_of(relay, timing: relay['timing'], rank: relay['ranking']) = relay.deep_dup.merge('timing' => timing, 'ranking' => rank)

  it 'gives the second and third relay with the same key a "#2" / "#3" suffix, in source order, with their own legs and laps' do
    stats = populate!(first_event_with([relay_a, copy_of(relay_a, rank: '2'), copy_of(relay_a, rank: '3')]))

    expect(staged_keys).to eq([key_a, "#{key_a}#2", "#{key_a}#3"])
    expect(stats).to include(relay_results_created: 3, relay_swimmers_created: 12, relay_laps_created: 12, collisions: [])
    expect(staged_keys(GogglesDb::DataImportMeetingRelaySwimmer).first(5))
      .to eq((1..4).map { |order| "#{key_a}-swimmer#{order}" } + ["#{key_a}#2-swimmer1"])
    expect(GogglesDb::DataImportRelayLap.where(phase_file_path: source_path, parent_import_key: "#{key_a}#3").count).to eq(4)
    expect(stats[:parity]).to include('expected' => 3, 'staged' => 3, 'mismatched_programs' => [])
  end

  it 'keeps the plain key for relays of one team with different times' do
    populate!(first_event_with([relay_a, copy_of(relay_a, timing: "1'41.00"), copy_of(relay_a, timing: "1'42.00")]))

    expect(staged_keys).to eq([key_a, key_a.sub("1'40.50", "1'41.00"), key_a.sub("1'40.50", "1'42.00")])
    expect(staged_keys.grep(/#/)).to be_empty
  end

  it 'gives the same keys on a rebuild' do
    events = first_event_with([relay_a, copy_of(relay_a, rank: '2')]) + source['events'].drop(1)
    populate!(events)
    first_build = staged_keys + staged_keys(GogglesDb::DataImportMeetingRelaySwimmer) + staged_keys(GogglesDb::DataImportRelayLap)

    populate!(events)

    expect(staged_keys + staged_keys(GogglesDb::DataImportMeetingRelaySwimmer) + staged_keys(GogglesDb::DataImportRelayLap)).to eq(first_build)
    expect(first_build).to include("#{key_a}#2", "#{key_a}#2-swimmer4", "#{key_a}#2-lap4")
  end

  it 'counts only the rows it creates (a key staged by another source is a collision, not a created row)' do
    FactoryBot.create(:data_import_meeting_relay_swimmer, import_key: "#{key_a}-swimmer2", parent_import_key: key_a,
                                                          phase_file_path: File.join(tmp_dir, 'another-lt4.json'))

    stats = populate!(first_event_with([relay_a]))

    expect(stats).to include(relay_results_created: 1, relay_swimmers_created: 3)
    expect(stats[:collisions]).to contain_exactly(include(import_key: "#{key_a}-swimmer2"))
  end

  it 'resets the relay binding stats on every build (nothing to bind without existing programs)' do
    stats = populate!

    expect(stats).to include(binding_version: 3, relay_results_matched: 0, ambiguous_relay_bindings: [], ambiguous_relay_bindings_count: 0,
                             relay_swimmer_conflicts: [], relay_swimmer_conflicts_count: 0)
    expect(stats[:relay_bindings].values).to all(eq(0))
  end
end

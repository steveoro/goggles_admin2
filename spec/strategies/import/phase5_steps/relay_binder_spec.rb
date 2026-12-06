# frozen_string_literal: true

require 'rails_helper'

# The binding of the staged relays of an event to the existing relays of the same program and team (0.10.128):
# exact time, tied times on relays without swimmers, swimmer set, unique leftover; ambiguous groups recorded.
RSpec.describe Import::Phase5Steps::RelayBinder do
  subject(:binder) { described_class.new(stats:, db_relays:) }

  let(:stats) { {}.tap { |hash| described_class.reset_stats!(hash) } }
  let(:db_rows) { [] }
  let(:db_relays) do
    instance_double(described_class::DbRelays).tap do |reader|
      allow(reader).to receive(:of_program) { |program_id| db_rows.select { |row| row.meeting_program_id == program_id } }
      allow(reader).to receive(:of_event) { |_event_id| db_rows }
    end
  end

  # A DB relay of program 10 (team 7 unless given), +time+ in hundredths, +swimmers+ ids.
  def db_relay(id, time, swimmers: [], team_id: 7, program_id: 10)
    described_class::DbRelays::Row.new(id:, meeting_program_id: program_id, team_id:, hundredths: time, swimmer_set: swimmers.to_set)
  end

  # A staged relay of event 5 / program 10 (team 7 unless given).
  def staged(key, time, swimmers: [nil, nil, nil, nil], team_id: 7, program_id: 10)
    described_class::Entry.new(key:, program_key: '1-S4X50SL-120-159-F', meeting_event_id: 5, meeting_program_id: program_id, team_id:,
                               team_key: 'ZZ Team', hundredths: time, timing: Timing.new(hundredths: time).to_s, swimmer_ids: swimmers)
  end

  def bindings(entries) = entries.map { |entry| [entry.key, entry.mrr_id, entry.step] }

  it 'resets the binding stats (version 3, one counter per step, no ambiguous group)' do
    expect(stats).to eq(binding_version: 3, relay_bindings: { 'time' => 0, 'tied_time' => 0, 'swimmers' => 0, 'leftover' => 0 },
                        relay_results_matched: 0, ambiguous_relay_bindings: [], ambiguous_relay_bindings_count: 0)
  end

  describe 'step 1: the time' do
    it 'binds the one staged and the one DB relay of the group with that exact time' do
      db_rows.push(db_relay(101, 17_355), db_relay(102, 18_000))
      entries = [staged('a', 18_000), staged('b', 17_355)]

      binder.bind_event!(entries)

      expect(bindings(entries)).to eq([['a', 102, 'time'], ['b', 101, 'time']])
      expect(stats).to include(relay_results_matched: 2, relay_bindings: include('time' => 2))
    end

    it 'never binds by a zero time (the leftover step may still pair them)' do
      db_rows.push(db_relay(101, 0), db_relay(102, 0))
      entries = [staged('a', 0), staged('b', 0)]

      binder.bind_event!(entries)

      expect(entries.map(&:mrr_id)).to eq([nil, nil])
      expect(stats[:ambiguous_relay_bindings_count]).to eq(1)
    end

    # (the FICR imports: same team, same time, no swimmers on the DB side; any 1:1 pairing gives the same rows)
    it 'binds tied times on DB relays without swimmers in order: staged by source order, DB rows by id' do
      db_rows.push(db_relay(205, 17_355), db_relay(201, 17_355))
      entries = [staged('k', 17_355), staged('k#2', 17_355)]

      binder.bind_event!(entries)

      expect(bindings(entries)).to eq([['k', 201, 'tied_time'], ['k#2', 205, 'tied_time']])
    end

    it 'leaves the extra staged relay of a tie unbound (a create), never binding it twice' do
      db_rows.push(db_relay(201, 17_355))
      entries = [staged('k', 17_355), staged('k#2', 17_355)]

      binder.bind_event!(entries)

      expect(bindings(entries)).to eq([['k', 201, 'tied_time'], ['k#2', nil, nil]])
      expect(stats[:ambiguous_relay_bindings_count]).to eq(0)
    end

    it 'leaves a tie on DB relays with swimmers to the swimmer step' do
      db_rows.push(db_relay(201, 17_355, swimmers: [1, 2, 3, 4]), db_relay(202, 17_355, swimmers: [5, 6, 7, 8]))
      entries = [staged('k', 17_355, swimmers: [5, 6, 7, 8]), staged('k#2', 17_355, swimmers: [4, 3, 2, 1])]

      binder.bind_event!(entries)

      expect(bindings(entries)).to eq([['k', 202, 'swimmers'], ['k#2', 201, 'swimmers']])
    end
  end

  describe 'step 2: the swimmers' do
    it 'binds the same swimmer set (whatever the order) when the times differ' do
      db_rows.push(db_relay(101, 18_000, swimmers: [1, 2, 3, 4]), db_relay(102, 19_000, swimmers: [5, 6, 7, 8]))
      entries = [staged('a', 18_111, swimmers: [8, 7, 6, 5]), staged('b', 19_111, swimmers: [1, 2, 3, 4])]

      binder.bind_event!(entries)

      expect(bindings(entries)).to eq([['a', 102, 'swimmers'], ['b', 101, 'swimmers']])
    end

    it 'skips a staged relay with an unmatched member, and a set two staged relays share' do
      db_rows.push(db_relay(101, 18_000, swimmers: [1, 2, 3, 4]), db_relay(102, 19_000, swimmers: [5, 6, 7, 8]))
      entries = [staged('a', 18_111, swimmers: [1, 2, 3, nil]), staged('b', 19_111, swimmers: [5, 6, 7, 8]),
                 staged('c', 19_222, swimmers: [5, 6, 7, 8])]

      binder.bind_event!(entries)

      expect(entries.map(&:mrr_id)).to eq([nil, nil, nil])
      expect(stats[:ambiguous_relay_bindings].sole).to include(staged: contain_exactly(include(import_key: 'a'), include(import_key: 'b'),
                                                                                       include(import_key: 'c')))
    end
  end

  describe 'step 3: the leftover' do
    it 'binds the one staged and the one DB relay left in the group' do
      db_rows.push(db_relay(101, 17_000), db_relay(102, 18_000))
      entries = [staged('a', 17_000), staged('b', 18_500)]

      binder.bind_event!(entries)

      expect(bindings(entries)).to eq([['a', 101, 'time'], ['b', 102, 'leftover']])
    end
  end

  describe 'an ambiguous group' do
    let(:entries) { [staged('a', 17_100), staged('b', 17_200)] }

    before(:each) { db_rows.push(db_relay(102, 18_200), db_relay(101, 18_100)) }

    it 'binds nothing of it and records it (staged keys and times, DB ids, times and swimmer counts)' do
      binder.bind_event!(entries)

      expect(entries.map(&:mrr_id)).to eq([nil, nil])
      expect(stats[:ambiguous_relay_bindings_count]).to eq(1)
      expect(stats[:ambiguous_relay_bindings].sole).to eq(
        program_key: '1-S4X50SL-120-159-F', meeting_program_id: 10, team_id: 7, team_key: 'ZZ Team',
        staged: [{ import_key: 'a', timing: "2'51\"00" }, { import_key: 'b', timing: "2'52\"00" }],
        db: [{ id: 101, timing: "3'01\"00", swimmers: 0 }, { id: 102, timing: "3'02\"00", swimmers: 0 }]
      )
    end

    it 'keeps the first AMBIGUOUS_LIMIT groups, counting them all' do
      stub_const("#{described_class}::AMBIGUOUS_LIMIT", 1)
      db_rows.push(db_relay(103, 18_300, team_id: 8), db_relay(104, 18_400, team_id: 8))

      binder.bind_event!(entries + [staged('c', 17_300, team_id: 8), staged('d', 17_400, team_id: 8)])

      expect(stats[:ambiguous_relay_bindings_count]).to eq(2)
      expect(stats[:ambiguous_relay_bindings].size).to eq(1)
    end
  end

  it 'binds within the same program and team only, and skips the relays without program or team' do
    db_rows.push(db_relay(101, 17_000, team_id: 8), db_relay(102, 17_000, program_id: 11))
    entries = [staged('a', 17_000), staged('b', 17_000, team_id: nil), staged('c', 17_000, program_id: nil)]

    binder.bind_event!(entries)

    expect(entries.map(&:mrr_id)).to eq([nil, nil, nil])
    expect(stats[:ambiguous_relay_bindings_count]).to eq(0)
  end

  it 'claims a DB relay once for the whole source' do
    db_rows.push(db_relay(101, 17_000))
    first = [staged('a', 17_000)]
    second = [staged('b', 17_000)]

    binder.bind_event!(first)
    binder.bind_event!(second)

    expect([first.first.mrr_id, second.first.mrr_id]).to eq([101, nil])
    expect(binder.claimed_ids).to eq([101])
  end

  describe 'the seam of the reconciler across the programs of an event' do
    before(:each) do
      db_rows.push(db_relay(101, 17_000), db_relay(301, 17_500, program_id: 12))
      binder.bind_event!([staged('a', 17_000), staged('b', 17_500, program_id: 11)])
    end

    it 'lists the staged relays left unbound and the DB relays of the event nobody claims' do
      expect(binder.unbound(meeting_event_id: 5).map(&:key)).to eq(['b'])
      expect(binder.unbound(meeting_event_id: 6)).to be_empty
      expect(binder.unclaimed_db_relays(meeting_event_id: 5).map(&:id)).to eq([301])
    end

    it 'binds a pair decided later, counting it under its own step' do
      entry = binder.unbound.sole
      stats[:relay_bindings]['cross_program'] = 0

      binder.claim!(entry, 301, step: 'cross_program')

      expect([entry.mrr_id, entry.step]).to eq([301, 'cross_program'])
      expect(binder.unclaimed_db_relays(meeting_event_id: 5)).to be_empty
      expect(stats).to include(relay_results_matched: 2, relay_bindings: include('cross_program' => 1))
    end
  end

  describe Import::Phase5Steps::RelayBinder::DbRelays do
    subject(:reader) { described_class.new }

    let(:mrr) { FactoryBot.create(:meeting_relay_result, minutes: 2, seconds: 53, hundredths: 55) }
    let!(:legs) { [1, 2].map { |order| FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: mrr, relay_order: order) } }
    let!(:other) { FactoryBot.create(:meeting_relay_result, meeting_program: mrr.meeting_program, team: mrr.team, team_affiliation: mrr.team_affiliation) }

    it 'reads the relays of a program with their time and swimmer sets (empty without swimmers)' do
      rows = reader.of_program(mrr.meeting_program_id)

      expect(rows.map(&:id)).to eq([mrr.id, other.id])
      expect(rows.first).to have_attributes(team_id: mrr.team_id, hundredths: 17_355, timing: "2'53\"55", swimmer_set: legs.to_set(&:swimmer_id))
      expect(rows.last.swimmers?).to be(false)
    end

    it 'reads the relays of every program of an event' do
      expect(reader.of_event(mrr.meeting_program.meeting_event_id).map(&:id)).to include(mrr.id, other.id)
    end
  end
end

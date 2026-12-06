# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# Relay imports and re-imports end to end (0.10.128): LT4 source -> Import::Phase5Populator (relay keys, RelayBinder,
# relay swimmers by relay order) -> Import::Committers::Main#commit_all -> DB rows, counter caches and SQL log.
# One team, one 4x50 SL women program of season 242 (160-199: four members born in 1980, 45 years old in 2025).
RSpec.describe 'Relay import and re-import (staging -> commit)', type: :strategy do # rubocop:disable RSpec/DescribeClass
  let(:season) { GogglesDb::Season.find(242) }
  let(:categories_cache) { PdfResults::CategoriesCache.cached_for(season) }
  let(:category) { season.category_types.find_by!(code: '160-199', relay: true) }
  let(:badge_category) { season.category_types.where(relay: false).first }
  let(:female) { GogglesDb::GenderType.female }
  let(:meeting) { FactoryBot.create(:meeting, season:, header_date: Date.new(2025, 3, 15)) }
  let(:meeting_session) { FactoryBot.create(:meeting_session, meeting:, session_order: 1) }
  let(:event) { FactoryBot.create(:meeting_event, meeting_session:, event_type: GogglesDb::EventType.find_by!(code: 'S4X50SL')) }
  let(:program) { FactoryBot.create(:meeting_program, meeting_event: event, category_type: category, gender_type: female) }
  let(:team) { FactoryBot.create(:team) }
  let(:affiliation) { FactoryBot.create(:team_affiliation, team:, season:) }
  let(:swimmers) { Array.new(9) { FactoryBot.create(:swimmer, gender_type: female, year_of_birth: 1980) } }
  let(:badges) do
    swimmers.map { |swimmer| FactoryBot.create(:badge, swimmer:, season:, team:, team_affiliation: affiliation, category_type: badge_category) }
  end
  let(:program_key) { '1-S4X50SL-160-199-F' }

  let(:tmp_dir) { Dir.mktmpdir('relay-reimport-') }
  let(:source_path) { File.join(tmp_dir, 'relay-reimport-lt4.json') }

  before(:each) do
    badges
    program
  end

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def phase_path(phase) = File.join(tmp_dir, "relay-reimport-lt4-phase#{phase}.json")
  def swimmer_key(swimmer) = "F|#{swimmer.last_name}|#{swimmer.first_name}|1980"
  def import_key(timing) = GogglesDb::DataImportMeetingRelayResult.build_import_key(program_key, team.name, timing)

  # A source relay of the team: +members+ indexes into swimmers (one per leg, 43.00 each).
  def relay(timing, members, rank: '1')
    laps = members.each_with_index.map do |member, idx|
      { 'distance' => "#{(idx + 1) * 50}m", 'delta' => '43.00', 'swimmer' => "#{swimmer_key(swimmers[member])}|#{team.name}" }
    end
    { 'ranking' => rank, 'team' => team.name, 'timing' => timing, 'category' => '160-199', 'laps' => laps }
  end

  def write_source!(relays)
    event_hash = { 'eventCode' => '4X50SL', 'eventGender' => 'F', 'eventLength' => '4x50', 'eventStroke' => 'SL', 'relay' => true,
                   'sessionOrder' => 1, 'eventDescription' => '4x50 m Stile Libero Femmine', 'results' => relays }
    File.write(source_path, JSON.generate('layoutType' => 4, 'seasonId' => 242, 'dates' => '2025-03-15', 'events' => [event_hash]))
  end

  def write_json(phase, data) = File.write(phase_path(phase), JSON.pretty_generate('_meta' => {}, 'data' => data))

  def write_phase_files!
    write_json(1, phase1_data)
    write_json(2, phase2_data)
    write_json(3, phase3_data)
    write_json(4, 'sessions' => [{ 'session_order' => 1, 'events' => [phase4_event] }])
  end

  def phase1_data
    { 'id' => meeting.id, 'season_id' => season.id, 'name' => meeting.description, 'header_date' => '2025-03-15',
      'meeting_session' => [{ 'id' => meeting_session.id, 'session_order' => 1, 'description' => meeting_session.description,
                              'day_part_type_id' => meeting_session.day_part_type_id }] }
  end

  def phase2_data
    { 'teams' => [{ 'key' => team.name, 'name' => team.name, 'editable_name' => team.editable_name, 'team_id' => team.id }],
      'team_affiliations' => [{ 'team_key' => team.name, 'season_id' => season.id, 'team_id' => team.id,
                                'team_affiliation_id' => affiliation.id, 'name' => team.name }] }
  end

  def phase3_data
    { 'season_id' => season.id,
      'swimmers' => swimmers.map { |swimmer| { 'key' => swimmer_key(swimmer), 'swimmer_id' => swimmer.id, 'gender_type_code' => 'F' } },
      'badges' => badges.map do |badge|
        { 'swimmer_key' => swimmer_key(badge.swimmer), 'team_key' => team.name, 'season_id' => season.id, 'swimmer_id' => badge.swimmer_id,
          'team_id' => team.id, 'category_type_id' => badge_category.id, 'category_type_code' => badge_category.code, 'badge_id' => badge.id }
      end }
  end

  def phase4_event
    { 'key' => 'S4X50SL', 'id' => event.id, 'meeting_event_id' => event.id, 'session_order' => 1, 'event_type_id' => event.event_type_id,
      'event_order' => event.event_order, 'heat_type_id' => event.heat_type_id }
  end

  def populate!(relays)
    write_source!(relays)
    write_phase_files!
    Import::Phase5Populator.new(source_path:, phase1_path: phase_path(1), phase2_path: phase_path(2), phase3_path: phase_path(3),
                                phase4_path: phase_path(4), categories_cache:, progress: Import::Progress::Null.new).populate!
  end

  def committer
    @committer ||= Import::Committers::Main.new(source_path:, **(1..5).to_h { |phase| [:"phase#{phase}_path", phase_path(phase)] })
  end

  def staged = GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: source_path).order(:import_key)
  def relays_in_program = GogglesDb::MeetingRelayResult.unscoped.where(meeting_program_id: program.id).order(:id)
  def legs_of(mrr) = GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: mrr.id).order(:relay_order)
  def sql = committer.sql_log.join("\n")

  # An existing relay of the team in the program; +members+: swimmer indexes of its legs (none: a relay without swimmers).
  def existing_relay(minutes, seconds, hundredths, members: [])
    mrr = FactoryBot.create(:meeting_relay_result, meeting_program: program, team:, team_affiliation: affiliation, minutes:, seconds:, hundredths:,
                                                   rank: 1, disqualified: false, out_of_race: false)
    members.each_with_index do |member, idx|
      FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: mrr, badge: badges[member], swimmer: swimmers[member], relay_order: idx + 1,
                                                stroke_type_id: GogglesDb::StrokeType::FREESTYLE_ID, length_in_meters: (idx + 1) * 50,
                                                minutes: 0, seconds: 43, hundredths: 0)
    end
    mrr.reload
  end

  describe '(a) the Saronno shape, first import: two relays of the team with the same time' do
    it 'stages both ("#2" for the second) and creates both with their legs and counters', :aggregate_failures do
      stats = populate!([relay("2'53.55", [0, 1, 2, 3]), relay("2'53.55", [4, 5, 6, 7], rank: '2')])

      expect(staged.pluck(:import_key)).to eq([import_key("2'53.55"), "#{import_key("2'53.55")}#2"])
      expect(stats).to include(relay_results_created: 2, relay_swimmers_created: 8, relay_results_matched: 0, ambiguous_relay_bindings_count: 0)

      expect { committer.commit_all }.to change(relays_in_program, :count).by(2)

      created = relays_in_program.to_a
      expect(created.map { |mrr| legs_of(mrr).pluck(:swimmer_id) }).to eq([swimmers.first(4).map(&:id), swimmers[4, 4].map(&:id)])
      expect(created.map(&:meeting_relay_swimmers_count)).to eq([4, 4])
      expect(sql).to include('UPDATE meeting_relay_results SET meeting_relay_swimmers_count = (SELECT COUNT(*) FROM meeting_relay_swimmers ' \
                             'WHERE meeting_relay_swimmers.meeting_relay_result_id = meeting_relay_results.id) ' \
                             "WHERE id IN (#{created.map(&:id).join(', ')});")
    end
  end

  describe '(b) three relays of one team, different times' do
    it 'binds two by time and the third (time corrected) as the leftover: updated in place, nothing created', :aggregate_failures do
      existing = [existing_relay(2, 50, 0, members: [0, 1, 2, 3]), existing_relay(2, 55, 0, members: [4, 5, 6, 7]), existing_relay(3, 5, 0)]

      stats = populate!([relay("2'50.00", [0, 1, 2, 3]), relay("2'55.00", [4, 5, 6, 7], rank: '2'), relay("3'04.10", [8, 1, 2, 3], rank: '3')])

      expect(staged.pluck(:import_key, :meeting_relay_result_id)).to contain_exactly(
        [import_key("2'50.00"), existing[0].id], [import_key("2'55.00"), existing[1].id], [import_key("3'04.10"), existing[2].id]
      )
      expect(stats[:relay_bindings]).to include('time' => 2, 'leftover' => 1)

      expect { committer.commit_all }.not_to(change(relays_in_program, :count))
      expect([existing[2].reload.seconds, existing[2].hundredths]).to eq([4, 10])
      expect(legs_of(existing[2]).pluck(:swimmer_id)).to eq([8, 1, 2, 3].map { |idx| swimmers[idx].id })
      expect(existing[2].meeting_relay_swimmers_count).to eq(4)
    end
  end

  describe '(c) re-import of (a) over the two relays without swimmers of a first FICR import' do
    let!(:existing) { [existing_relay(2, 53, 55), existing_relay(2, 53, 55)] }

    it 'binds the tie in order (source order, DB ids), creates no relay and gives each its four legs', :aggregate_failures do
      stats = populate!([relay("2'53.55", [0, 1, 2, 3]), relay("2'53.55", [4, 5, 6, 7], rank: '2')])

      expect(staged.pluck(:import_key, :meeting_relay_result_id)).to eq(
        [[import_key("2'53.55"), existing.first.id], ["#{import_key("2'53.55")}#2", existing.last.id]]
      )
      expect(stats[:relay_bindings]).to include('tied_time' => 2)

      expect { committer.commit_all }.not_to(change(relays_in_program, :count))
      expect(existing.map { |mrr| legs_of(mrr).pluck(:swimmer_id) }).to eq([swimmers.first(4).map(&:id), swimmers[4, 4].map(&:id)])
      expect(existing.map { |mrr| mrr.reload.meeting_relay_swimmers_count }).to eq([4, 4])
      expect(sql).to include("WHERE id IN (#{existing.map(&:id).sort.join(', ')});")
    end
  end

  describe '(d) an ambiguous group' do
    let!(:existing) { [existing_relay(3, 0, 0), existing_relay(3, 1, 0)] }

    it 'is recorded by Phase 5 and refused by the commit (rolled back, never a duplicate)', :aggregate_failures do
      stats = populate!([relay("2'59.00", [0, 1, 2, 3]), relay("2'58.00", [4, 5, 6, 7], rank: '2')])

      expect(staged.pluck(:meeting_relay_result_id)).to eq([nil, nil])
      expect(stats[:ambiguous_relay_bindings_count]).to eq(1)
      expect(stats[:ambiguous_relay_bindings].sole).to include(meeting_program_id: program.id, team_id: team.id,
                                                               db: existing.map { |mrr| include(id: mrr.id, swimmers: 0) })

      expect { committer.commit_all }.to raise_error(StandardError, /ambiguous relay binding/)
      expect(relays_in_program.pluck(:id)).to eq(existing.map(&:id))
      expect(committer.sql_log.last).to eq('ROLLBACK;')
    end
  end

  describe '(e) a corrected member' do
    let!(:existing) { existing_relay(2, 53, 55, members: [0, 8, 2, 3]) }
    let!(:sub_leg_lap) do
      leg = legs_of(existing).find_by!(relay_order: 2)
      FactoryBot.create(:relay_lap, meeting_relay_swimmer: leg, meeting_relay_result: existing, swimmer: swimmers[8], team:, length_in_meters: 25)
    end

    it 'updates the leg in place (by its relay order) and its relay laps follow the new swimmer', :aggregate_failures do
      leg_ids = legs_of(existing).pluck(:id)
      stats = populate!([relay("2'53.55", [0, 1, 2, 3])])

      expect(stats).to include(relay_swimmer_conflicts_count: 0)
      expect(GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).order(:relay_order).pluck(:meeting_relay_swimmer_id))
        .to eq(leg_ids)

      expect { committer.commit_all }.not_to(change { GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: existing.id).count })
      leg = legs_of(existing).find_by!(relay_order: 2)
      expect([leg.id, leg.swimmer_id, leg.badge_id]).to eq([leg_ids[1], swimmers[1].id, badges[1].id])
      expect(sub_leg_lap.reload.swimmer_id).to eq(swimmers[1].id)
      expect(committer.stats[:relay_laps_realigned]).to eq(1)
      expect(sql).to include("WHERE `meeting_relay_swimmer_id`=#{leg.id};")
    end

    it 'reports two existing rows for one leg before any write (never "first wins")', :aggregate_failures do
      FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: existing, badge: badges[1], swimmer: swimmers[1], relay_order: 2,
                                                stroke_type_id: GogglesDb::StrokeType::FREESTYLE_ID)
      stats = populate!([relay("2'53.55", [0, 1, 2, 3])])

      expect(stats[:relay_swimmer_conflicts]).to contain_exactly(include(meeting_relay_result_id: existing.id, relay_order: 2))
      expect { committer.commit_all }.to raise_error(StandardError, /MRS conflict/)
      expect(legs_of(existing).where(relay_order: 2).pluck(:swimmer_id)).to contain_exactly(swimmers[8].id, swimmers[1].id)
    end
  end

  describe '(f) a rebuild' do
    before(:each) { [existing_relay(2, 53, 55), existing_relay(2, 53, 55)] }

    it 'gives identical keys and bindings' do
      relays = [relay("2'53.55", [0, 1, 2, 3]), relay("2'53.55", [4, 5, 6, 7], rank: '2'), relay("3'10.00", [8, 1, 2, 3], rank: '3')]
      populate!(relays)
      first_build = staged.pluck(:import_key, :meeting_relay_result_id)
      swimmer_keys = GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).order(:import_key).pluck(:import_key)

      populate!(relays)

      expect(staged.pluck(:import_key, :meeting_relay_result_id)).to eq(first_build)
      expect(GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).order(:import_key).pluck(:import_key)).to eq(swimmer_keys)
      expect(first_build.filter_map(&:last).size).to eq(2)
    end
  end
end

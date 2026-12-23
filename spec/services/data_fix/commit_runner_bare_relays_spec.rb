# frozen_string_literal: true

require 'rails_helper'

# (0.20.58) The rehearsal of a source whose relays have a team and a time only (Swim Mi Cup Merry X-Master 2026: the
# PDF prints no relay members), end to end: LT4 source -> Import::Phase5Populator -> DataFix::CommitRunner rehearsal.
# One team of the 'relay overwrite fixture' (4x50 SL women, season 242), nothing stored yet.
RSpec.describe DataFix::CommitRunner, type: :strategy do
  include_context 'with a relay overwrite fixture'

  let(:rehearsal) { described_class.new(source_path:).call(rehearse: true) }

  before(:each) { badges }

  def phase_path(phase) = source_path.sub(/\.json\z/, "-phase#{phase}.json")
  def swimmer_key(swimmer) = "F|#{swimmer.last_name}|#{swimmer.first_name}|1980"
  def write_json(phase, data) = File.write(phase_path(phase), JSON.pretty_generate('_meta' => {}, 'data' => data))
  def check(key) = rehearsal.checks.find { |row| row['key'] == key }

  def relay_with_members(timing, category:)
    laps = swimmers.first(4).each_with_index.map do |swimmer, idx|
      { 'distance' => "#{(idx + 1) * 50}m", 'delta' => '43.00', 'swimmer' => "#{swimmer_key(swimmer)}|#{team.name}" }
    end
    bare_relay(timing, category:).merge('laps' => laps)
  end

  def bare_relay(timing, category:) = { 'ranking' => '1', 'team' => team.name, 'timing' => timing, 'category' => category }

  def build!(relays)
    event_hash = { 'eventCode' => '4X50SL', 'eventGender' => 'F', 'eventLength' => '4x50', 'eventStroke' => 'SL', 'relay' => true,
                   'sessionOrder' => 1, 'eventDescription' => '4x50 m Stile Libero Femmine', 'results' => relays }
    File.write(source_path, JSON.generate('layoutType' => 4, 'seasonId' => 242, 'dates' => '2025-03-15', 'events' => [event_hash]))
    [phase1_data, phase2_data, phase3_data, phase4_data].each.with_index(1) { |data, phase| write_json(phase, data) }
    Import::Phase5Populator.new(source_path:, **(1..4).to_h { |phase| [:"phase#{phase}_path", phase_path(phase)] },
                                categories_cache: PdfResults::CategoriesCache.cached_for(season), progress: Import::Progress::Null.new).populate!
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

  def phase4_data
    { 'sessions' => [{ 'session_order' => 1, 'events' => [
      { 'key' => 'S4X50SL', 'id' => event.id, 'meeting_event_id' => event.id, 'session_order' => 1, 'event_type_id' => event.event_type_id,
        'event_order' => event.event_order, 'heat_type_id' => event.heat_type_id }
    ] }] }
  end

  it 'saves the relay the source gives without members and reports it as a notice, not as a problem', :aggregate_failures do
    build!([relay_with_members("2'50.00", category: '160-199'), bare_relay("2'55.00", category: '200-239')])

    expect(rehearsal).to be_rehearsed
    expect(rehearsal.stats).to include(mrrs_created: 2, mrss_created: 4)
    expect(check('relays_without_swimmers')).to include('count' => 0)
    expect(check('relays_bare_in_source')).to include('count' => 1)
  end

  it 'fails the check for a relay whose members the source gives and the commit does not write', :aggregate_failures do
    build!([relay_with_members("2'50.00", category: '160-199')])
    # (a committer that writes no leg: what the check is there to catch)
    allow(Import::Committers::MeetingRelaySwimmer).to receive(:new).and_return(instance_double(Import::Committers::MeetingRelaySwimmer, commit: nil))
    allow(Import::Committers::RelayLap).to receive(:new).and_return(instance_double(Import::Committers::RelayLap, commit: nil))

    expect(rehearsal).to be_rehearsed
    expect(check('relays_without_swimmers')).to include('count' => 1)
    expect(check('relays_bare_in_source')).to include('count' => 0)
  end
end

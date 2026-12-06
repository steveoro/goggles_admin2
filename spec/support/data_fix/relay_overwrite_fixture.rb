# frozen_string_literal: true

require 'tmpdir'

# Fixture of the relay overwrite specs (DataFix::RelayResultOverwriteReconciler, Import::Committers::RelayOverwrite):
# one meeting of season 242 with a 4x50 SL women relay event (session 1) and its programs by category, one team (or
# more) with swimmers and badges, staged relays written straight into the data_import_* tables of a tmp source path,
# and stored relays (MeetingRelayResult, with relay swimmers when given members).
#
# Include it in a spec (`include_context 'with a relay overwrite fixture'`) and call `relay_overwrite_program('160-199')`,
# `stage_relay(...)`, `store_relay(...)`.
RSpec.shared_context 'with a relay overwrite fixture' do
  let(:season) { GogglesDb::Season.find(242) }
  let(:female) { GogglesDb::GenderType.female }
  let(:badge_category) { season.category_types.where(relay: false).first }
  let(:meeting) { FactoryBot.create(:meeting, season:, header_date: Date.new(2025, 3, 15)) }
  let(:meeting_session) { FactoryBot.create(:meeting_session, meeting:, session_order: 1) }
  let(:relay_event_type) { GogglesDb::EventType.find_by!(code: 'S4X50SL') }
  let(:event) { FactoryBot.create(:meeting_event, meeting_session:, event_type: relay_event_type) }
  let(:team) { FactoryBot.create(:team) }
  let(:affiliation) { FactoryBot.create(:team_affiliation, team:, season:) }
  let(:swimmers) { Array.new(9) { FactoryBot.create(:swimmer, gender_type: female, year_of_birth: 1980) } }
  let(:badges) do
    swimmers.map { |swimmer| FactoryBot.create(:badge, swimmer:, season:, team:, team_affiliation: affiliation, category_type: badge_category) }
  end
  let(:tmp_dir) { Dir.mktmpdir('relay-overwrite-') }
  let(:source_path) { File.join(tmp_dir, 'relay-overwrite-lt4.json') }
  # { [event id, category code, gender id] => MeetingProgram } (relay_overwrite_program)
  let(:relay_overwrite_programs) { {} }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  # The program of +code+ (a relay category of season 242) in the event (+event_record+), created once.
  def relay_overwrite_program(code, event_record: event, gender: female)
    relay_overwrite_programs[[event_record.id, code, gender.id]] ||= FactoryBot.create(
      :meeting_program, meeting_event: event_record, gender_type: gender,
                        category_type: season.category_types.find_by!(code:, relay: true)
    )
  end

  def relay_program_key(code, session_order: 1, event_code: 'S4X50SL', gender_code: 'F') = "#{session_order}-#{event_code}-#{code}-#{gender_code}"

  # [minutes, seconds, hundredths] of "m'ss.hh".
  def relay_timing_parts(timing)
    minutes, rest = timing.include?("'") ? timing.split("'") : ['0', timing]
    seconds, hundredths = rest.split('.')
    [minutes.to_i, seconds.to_i, hundredths.to_i]
  end

  # A staged relay of the program of +code+ written into the staging tables. +options+: :team_record (default +team+),
  # :program (its DB program; default the fixture's one of +code+, nil for a new one), :bound (the MeetingRelayResult it
  # binds), :members (swimmer indexes of its relay swimmers), :suffix (of the import key), :rank, and the program key
  # parts of #relay_program_key (:session_order, :event_code, :gender_code).
  def stage_relay(code, timing, **options)
    team_record = options.fetch(:team_record, team)
    program = options.fetch(:program) { relay_overwrite_program(code) }
    program_key = relay_program_key(code, **options.slice(:session_order, :event_code, :gender_code))
    import_key = "#{GogglesDb::DataImportMeetingRelayResult.build_import_key(program_key, team_record.name, timing)}#{options[:suffix]}"
    minutes, seconds, hundredths = relay_timing_parts(timing)
    row = GogglesDb::DataImportMeetingRelayResult.create!(
      import_key:, phase_file_path: source_path, meeting_program_id: program&.id, team_id: team_record.id, team_key: team_record.name,
      team_affiliation_id: relay_affiliation_of(team_record).id, meeting_relay_result_id: options[:bound]&.id, rank: options.fetch(:rank, 1),
      minutes:, seconds:, hundredths:, meeting_program_key: program_key
    )
    stage_relay_swimmers(row, options.fetch(:members, []))
    row
  end

  def stage_relay_swimmers(row, members)
    members.each_with_index do |member, idx|
      GogglesDb::DataImportMeetingRelaySwimmer.create!(
        import_key: "#{row.import_key}-swimmer#{idx + 1}", parent_import_key: row.import_key, phase_file_path: source_path,
        meeting_relay_result_id: row.meeting_relay_result_id, swimmer_id: swimmers[member].id, badge_id: badges[member].id, relay_order: idx + 1,
        swimmer_key: "F|#{swimmers[member].last_name}|#{swimmers[member].first_name}|1980", meeting_relay_result_key: row.import_key,
        length_in_meters: (idx + 1) * 50, minutes: 0, seconds: 43, hundredths: 0
      )
    end
  end

  # A stored relay in the program of +code+. +options+: :team_record (default +team+), :program (default the fixture's
  # one of +code+), :members (swimmer indexes of its legs; none: no swimmers), :rank.
  def store_relay(code, timing, **options)
    team_record = options.fetch(:team_record, team)
    minutes, seconds, hundredths = relay_timing_parts(timing)
    mrr = FactoryBot.create(:meeting_relay_result, meeting_program: options[:program] || relay_overwrite_program(code), team: team_record,
                                                   team_affiliation: relay_affiliation_of(team_record), minutes:, seconds:, hundredths:,
                                                   rank: options.fetch(:rank, 1), disqualified: false, out_of_race: false)
    options.fetch(:members, []).each_with_index do |member, idx|
      FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: mrr, badge: badges[member], swimmer: swimmers[member], relay_order: idx + 1,
                                                stroke_type_id: GogglesDb::StrokeType::FREESTYLE_ID, length_in_meters: (idx + 1) * 50,
                                                minutes: 0, seconds: 43, hundredths: 0)
    end
    mrr.reload
  end

  # The affiliation of +team_record+ to the season (the fixture's one for +team+, created once for another team).
  def relay_affiliation_of(team_record)
    return affiliation if team_record == team

    GogglesDb::TeamAffiliation.find_by(team_id: team_record.id, season_id: season.id) || FactoryBot.create(:team_affiliation, team: team_record, season:)
  end

  def staged_relay_rows = DataFix::RelayResultOverwriteReconciler.staged_rows(source_path)

  def relay_candidates(**options)
    DataFix::RelayResultOverwriteReconciler.new(meeting_id: meeting.id, import_rows: staged_relay_rows, **options).discover
  end
end

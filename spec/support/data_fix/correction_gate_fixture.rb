# frozen_string_literal: true

require_relative '../pdf_results/db_comparison_fixture'
require_relative '../pdf_results/db_comparison_lt4'

# = CorrectionGatePhases
#
# The default data of the phase files 1-3 of CorrectionGateFixture (the existing meeting of DbComparisonFixture: its
# session, both teams and affiliations, every swimmer, the badges of the relay swimmers).
module CorrectionGatePhases
  def gate_phase1
    meeting = @fixture[:meeting]
    { 'id' => meeting.id, 'season_id' => meeting.season_id, 'name' => meeting.description,
      'meeting_session' => [{ 'id' => @fixture[:session].id, 'session_order' => fixture_session_order }] }
  end

  def gate_phase2
    { 'teams' => @teams.map { |_suffix, entry| { 'key' => entry[:team].name, 'name' => entry[:team].name, 'team_id' => entry[:team].id } },
      'team_affiliations' => @teams.map do |_suffix, entry|
        { 'team_key' => entry[:team].name, 'season_id' => @fixture[:meeting].season_id, 'team_id' => entry[:team].id,
          'team_affiliation_id' => entry[:affiliation].id, 'name' => entry[:team].name }
      end }
  end

  # Every swimmer known; the badges of the relay swimmers (the only ones of DbComparisonFixture).
  def gate_phase3
    season_id = @fixture[:meeting].season_id
    badges = GogglesDb::Badge.unscoped.where(season_id:, swimmer_id: @swimmers.values.map(&:id)).map do |badge|
      key = @swimmers.key(badge.swimmer)
      { 'swimmer_key' => gate_swimmer_key(key), 'team_key' => badge.team.name, 'season_id' => season_id, 'swimmer_id' => badge.swimmer_id,
        'team_id' => badge.team_id, 'category_type_id' => badge.category_type_id, 'badge_id' => badge.id }
    end
    { 'season_id' => season_id, 'swimmers' => @swimmers.map { |key, swimmer| { 'key' => gate_swimmer_key(key), 'swimmer_id' => swimmer.id } },
      'badges' => badges }
  end
end

# = CorrectionGateFixture
#
# A re-import from a result PDF prepared up to Phase 5 over the meeting of DbComparisonFixture, for the
# DataFix::CorrectionGate specs (include it explicitly; it includes DbComparisonFixture and DbComparisonLt4):
#
# - #prepare_gate_source! writes, in a temporary folder (#gate_dir, removed by #cleanup_gate_source!), the LT4 source
#   ('_meta.source' 'pdf_profile', the LT4 of DbComparisonLt4 or the one given) and the five phase files of the
#   existing meeting (teams, swimmers and the relay badges known), and stages one row bound to each DB result with
#   the same program, team and time (the relay with its four legs bound);
# - #stage_individual / #stage_lap add or replace staged rows (an example changes the staging to produce the case it
#   checks); #gate_pipeline is the DataFix::Pipeline of the source with a clean Phase 5 verdict.
module CorrectionGateFixture
  include DbComparisonFixture
  include DbComparisonLt4
  include CorrectionGatePhases

  def gate_dir = (@gate_dir ||= Dir.mktmpdir('correction-gate-'))
  def gate_source_path = File.join(gate_dir, 'gate-lt4.json')
  def gate_phase_path(phase) = File.join(gate_dir, "gate-lt4-phase#{phase}.json")

  def cleanup_gate_source!
    FileUtils.rm_rf(@gate_dir) if @gate_dir
  end

  # +lt4+: the source Hash; +stage+: false to write the files only; +phase_data+: { phase => data } replacing the
  # default data of a phase; +overwrite+: the '_meta.individual_result_overwrite' block of Phase 5.
  def prepare_gate_source!(lt4: comparison_lt4, stage: true, phase_data: {}, overwrite: nil, source: 'pdf_profile')
    File.write(gate_source_path, JSON.generate(lt4.merge('_meta' => { 'source' => source })))
    stage_bound_rows! if stage
    write_gate_phase_files!(phase_data:, overwrite:)
  end

  def write_gate_phase_files!(phase_data: {}, overwrite: nil)
    defaults = { 1 => gate_phase1, 2 => gate_phase2, 3 => gate_phase3, 4 => { 'sessions' => [] } }
    defaults.merge(phase_data.slice(1, 2, 3, 4)).each do |phase, data|
      File.write(gate_phase_path(phase), JSON.pretty_generate('_meta' => {}, 'data' => data))
    end
    meta = overwrite ? { 'individual_result_overwrite' => overwrite } : {}
    File.write(gate_phase_path(5), JSON.pretty_generate('name' => 'phase5', 'programs' => [], '_meta' => meta))
  end

  # The pipeline of the source, its Phase 5 verdict stubbed (+verdict+: the status).
  def gate_pipeline(verdict: 'clean')
    DataFix::Pipeline.for(gate_source_path).tap do |pipeline|
      allow(pipeline).to receive(:verdict).with(5).and_return(DataFix::Verdict.build(phase: 5, status: verdict, message: "verdict #{verdict}"))
    end
  end

  def gate_program_key(code, category, gender) = "#{fixture_session_order}-#{code}-#{category}-#{gender}"

  def gate_swimmer_key(key)
    last, first, year, gender = DbComparisonLt4::SWIMMERS.fetch(key)
    "#{gender == :male ? 'M' : 'F'}|#{last}|#{first}|#{year}|#{gate_team_name(key)}"
  end

  # A staged individual result of swimmer +key+ (a DbComparisonLt4 swimmer, or a full swimmer key String);
  # +time+: hundredths; +options+: +:bound_to+ (the MIR Phase 5 bound it to), +:team+ ('ALFA' by default), then any
  # column of the staging row.
  def stage_individual(key, program_key:, time:, **options)
    swimmer_key = key.is_a?(String) ? key : gate_swimmer_key(key)
    bound_to = options.delete(:bound_to)
    team = options.delete(:team) || 'ALFA'
    FactoryBot.create(:data_import_meeting_individual_result, import_key: "#{program_key}/#{swimmer_key}", meeting_program_key: program_key,
                                                              phase_file_path: gate_source_path, meeting_program_id: bound_to&.meeting_program_id,
                                                              swimmer_id: key.is_a?(String) ? nil : gate_swimmer(key).id, team_id: gate_team(team).id,
                                                              badge_id: nil, swimmer_key:, team_key: "NUOTO CLUB #{team}",
                                                              meeting_individual_result_id: bound_to&.id, rank: 1, **gate_timing(time),
                                                              disqualified: false, **options)
  end

  def gate_team(suffix) = @teams.fetch(suffix)[:team]
  def gate_swimmer(key) = @swimmers.fetch(key)

  # A staged lap of the staged result +row+ (+time+: hundredths from the start).
  def stage_lap(row, length, time)
    FactoryBot.create(:data_import_lap, import_key: "#{row.import_key}/#{length}", parent_import_key: row.import_key,
                                        meeting_individual_result_key: row.import_key, phase_file_path: gate_source_path,
                                        meeting_individual_result_id: nil, length_in_meters: length, **gate_timing(time),
                                        **gate_timing(time).transform_keys { |unit| :"#{unit}_from_start" })
  end

  def staged_row(key) = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: gate_source_path).find_by(swimmer_key: gate_swimmer_key(key))

  private

  def fixture_session_order = @fixture[:session].session_order

  def gate_team_name(key) = %i[verdi_beta marangoni].include?(key) ? 'NUOTO CLUB BETA' : 'NUOTO CLUB ALFA'

  def gate_timing(hundredths)
    minutes, rest = hundredths.to_i.divmod(6000)
    { minutes:, seconds: rest / 100, hundredths: rest % 100 }
  end

  def stage_bound_rows!
    @fixture[:mirs].each do |key, mir|
      program = mir.meeting_program
      program_key = gate_program_key(program.event_type.code, program.category_type.code, program.gender_type.code)
      time = (((mir.minutes * 60) + mir.seconds) * 100) + mir.hundredths
      stage_individual(key, program_key:, time:, bound_to: mir, team: mir.team_id == gate_team('BETA').id ? 'BETA' : 'ALFA',
                            rank: mir.rank, disqualified: mir.disqualified)
    end
    stage_bound_relay!
  end

  def stage_bound_relay!
    mrr = @fixture[:mrr]
    import_key = "#{gate_program_key('S4X50SL', '160-199', 'M')}/NUOTO CLUB ALFA-2'00.00"
    FactoryBot.create(:data_import_meeting_relay_result, import_key:, meeting_program_key: gate_program_key('S4X50SL', '160-199', 'M'),
                                                         phase_file_path: gate_source_path, meeting_program_id: mrr.meeting_program_id,
                                                         team_id: mrr.team_id, team_affiliation_id: mrr.team_affiliation_id, team_key: 'NUOTO CLUB ALFA',
                                                         meeting_relay_result_id: mrr.id, rank: 1, **gate_timing(12_000), relay_code: '')
    GogglesDb::MeetingRelaySwimmer.where(meeting_relay_result_id: mrr.id).order(:relay_order).each { |mrs| stage_bound_leg(mrs, import_key) }
  end

  def stage_bound_leg(mrs, import_key)
    FactoryBot.create(:data_import_meeting_relay_swimmer, import_key: "mrs#{mrs.relay_order}-#{import_key}", parent_import_key: import_key,
                                                          meeting_relay_result_key: import_key, phase_file_path: gate_source_path,
                                                          meeting_relay_result_id: mrs.meeting_relay_result_id, meeting_relay_swimmer_id: mrs.id,
                                                          swimmer_id: mrs.swimmer_id, badge_id: mrs.badge_id, relay_order: mrs.relay_order,
                                                          swimmer_key: gate_swimmer_key(@swimmers.key(mrs.swimmer)), minutes: mrs.minutes,
                                                          seconds: mrs.seconds, hundredths: mrs.hundredths)
  end
end

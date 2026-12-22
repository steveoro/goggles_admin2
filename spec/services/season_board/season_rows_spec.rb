# frozen_string_literal: true

require 'rails_helper'
require_relative 'disk_fixtures'

# (0.20.48) The rows of a season of a year pair other than the board's FIN season: one per calendar row and per
# meeting without a calendar row, a season row for a FINA / LEN season with neither, plus the sources waiting.
RSpec.describe SeasonBoard::SeasonRows, type: :service do
  include SeasonBoardDiskFixtures

  let(:data_dir) { Dir.mktmpdir('season-rows') }
  let(:today) { Date.new(2032, 1, 15) }

  after(:each) { FileUtils.rm_rf(data_dir) }

  def season_of(code, from, to)
    FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code:), begin_date: Date.parse(from), end_date: Date.parse(to))
  end

  def rows_for(season) = described_class.new(season:, today:, data_dir:).call

  def write_source(season, name, hash)
    path = File.join(data_dir, 'results.new', season.id.to_s, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate(hash))
    path
  end

  def meeting_with_results(season, header_date)
    meeting = FactoryBot.create(:meeting_individual_result).meeting_program.meeting_event.meeting_session.meeting
    meeting.update_columns(season_id: season.id, header_date:) # rubocop:disable Rails/SkipsModelValidations
    meeting
  end

  def blank_calendar(season, date, **attrs)
    FactoryBot.create(:calendar_with_blank_meeting, season:, scheduled_date: date, **attrs)
  end

  describe 'a circuit season' do
    let(:season) { season_of('MASCSI', '2031-10-01', '2032-09-30') }
    let!(:in_meeting) { meeting_with_results(season, Date.new(2031, 11, 9)) }
    let!(:cal_in) { FactoryBot.create(:calendar, season:, meeting: in_meeting) }
    let!(:cal_missing) { blank_calendar(season, '2031-12-07') }
    let!(:cal_cancelled) { blank_calendar(season, '2032-02-01', cancelled: true) }
    let!(:cal_upcoming) { blank_calendar(season, '2032-03-01') }
    let!(:lone_meeting) { FactoryBot.create(:meeting, season:, header_date: Date.new(2031, 10, 20), results_acquired: false) }

    it 'gives one row per calendar row and one per meeting without a calendar row, by date' do
      expect(rows_for(season).map(&:key)).to eq(
        ["#{season.id}-m#{lone_meeting.id}", "#{season.id}-c#{cal_in.id}", "#{season.id}-c#{cal_missing.id}",
         "#{season.id}-c#{cal_cancelled.id}", "#{season.id}-c#{cal_upcoming.id}"]
      )
    end

    it 'marks a meeting with results in, a calendar row without a meeting missing, a cancelled one cancelled', :aggregate_failures do
      rows = rows_for(season).index_by(&:key)
      expect(rows["#{season.id}-c#{cal_in.id}"]).to have_attributes(
        kind: :calendar, status: :in, meeting_id: in_meeting.id, mir_count: 1, date: Date.new(2031, 11, 9), season_id: season.id,
        season_type_code: 'MASCSI'
      )
      expect(rows["#{season.id}-c#{cal_missing.id}"]).to have_attributes(status: :missing, meeting_id: nil, date: Date.new(2031, 12, 7))
      expect(rows["#{season.id}-c#{cal_cancelled.id}"].status).to eq(:cancelled)
      expect(rows["#{season.id}-c#{cal_upcoming.id}"].status).to eq(:upcoming)
      expect(rows["#{season.id}-m#{lone_meeting.id}"]).to have_attributes(kind: :meeting, status: :missing, name: lone_meeting.description)
    end

    it 'joins a waiting source to its calendar row by FIN id, and by the meeting id of its Phase 1 otherwise', :aggregate_failures do
      cal_missing.update!(results_code: '150500')
      fin_source = write_source(season, '2031-12-07-Trofeo.json', lt2_hash(fin_id: 150_500, results: true))
      pdf_source = write_source(season, 'pdf-meeting-lt4.json', lt4_hash(results: true))
      write_source(season, 'pdf-meeting-lt4-phase1.json', 'data' => { 'id' => lone_meeting.id })
      rows = rows_for(season).index_by(&:key)
      expect(rows.size).to eq(5)
      expect(rows["#{season.id}-c#{cal_missing.id}"]).to have_attributes(status: :pending, detail: :waiting, source_path: fin_source)
      # (its Phase 1, the stored link, makes it a session in review: final review of 0.20.48)
      expect(rows["#{season.id}-m#{lone_meeting.id}"]).to have_attributes(status: :pending, detail: :in_review, source_path: pdf_source,
                                                                          review_phase: 1)
    end

    # (0.20.49) nothing hidden: a row shows one waiting file, a second one tied to the same row is a row of its own that
    # names the row it is tied to (final review: not "tied to no row")
    it 'gives a second waiting file tied to the same row a row of its own, naming that row', :aggregate_failures do
      first = write_source(season, 'a-pdf-lt4.json', lt4_hash(results: true))
      write_source(season, 'a-pdf-lt4-phase1.json', 'data' => { 'id' => lone_meeting.id })
      second = write_source(season, 'b-pdf-lt4.json', lt4_hash(results: true))
      write_source(season, 'b-pdf-lt4-phase1.json', 'data' => { 'id' => lone_meeting.id })
      rows = rows_for(season)
      expect(rows.find { |row| row.key == "#{season.id}-m#{lone_meeting.id}" }).to have_attributes(source_path: first, tied_to: nil)
      expect(rows.last).to have_attributes(kind: :source, key: "#{season.id}-src-b-pdf", source_path: second, status: :pending,
                                           tied_to: lone_meeting.description)
    end

    # (0.20.49 final review) the FIN id is the row's own link: its file takes the row before a file tied by its Phase 1
    it 'gives the row to the file with its FIN id before a file tied by its Phase 1, whatever their names', :aggregate_failures do
      cal_missing.update!(results_code: '150500')
      pdf_source = write_source(season, 'a-pdf-lt4.json', lt4_hash(results: true))
      write_source(season, 'a-pdf-lt4-phase1.json', 'data' => { 'id' => lone_meeting.id })
      lone_meeting.update!(header_date: cal_missing.scheduled_date)
      FactoryBot.create(:calendar, season:, meeting: lone_meeting, scheduled_date: cal_missing.scheduled_date)
      cal_missing.destroy!
      linked = GogglesDb::Calendar.find_by(meeting_id: lone_meeting.id)
      linked.update!(results_code: '150500')
      fin_source = write_source(season, 'z-Trofeo.json', lt2_hash(fin_id: 150_500, results: true))
      rows = rows_for(season)
      expect(rows.find { |row| row.key == "#{season.id}-c#{linked.id}" }.source_path).to eq(fin_source)
      expect(rows.last).to have_attributes(kind: :source, source_path: pdf_source)
    end

    # (0.20.49) the rule of DbIndex#calendars_by_fin_id: of two calendar rows with the same FIN id, the linked one
    it 'ties a waiting file to the linked calendar row when two rows share its FIN id', :aggregate_failures do
      cal_missing.update!(results_code: '150600')
      linked = FactoryBot.create(:calendar, season:, meeting: lone_meeting, scheduled_date: '2031-10-20', results_code: '150600')
      fin_source = write_source(season, '2031-10-20-Trofeo.json', lt2_hash(fin_id: 150_600, results: true))
      rows = rows_for(season).index_by(&:key)
      expect(rows["#{season.id}-c#{linked.id}"]).to have_attributes(status: :pending, source_path: fin_source)
      expect(rows["#{season.id}-c#{cal_missing.id}"].status).to eq(:missing)
    end

    # (0.20.49) the Phase 1 file DiskIndex found, when it is not named after the working copy (an LT2 + LT4 pair whose
    # phase files carry the LT2 name)
    it 'reads the meeting id of the Phase 1 file found on disk when it is not named after the working copy' do
      write_source(season, 'pair.json', lt2_hash(results: true))
      write_source(season, 'pair-lt4.json', lt4_hash(results: true))
      write_source(season, 'pair-phase1.json', 'data' => { 'id' => lone_meeting.id })
      expect(rows_for(season).find { |row| row.key == "#{season.id}-m#{lone_meeting.id}" }.status).to eq(:pending)
    end

    it 'shows a source already in review without a pipeline record as in review, not to prepare', :aggregate_failures do
      path = write_source(season, 'Review-Trophy-lt4.json', lt4_hash(results: true))
      write_source(season, 'Review-Trophy-lt4-phase4.json', 'data' => {})
      row = rows_for(season).last
      expect(row).to have_attributes(kind: :source, status: :pending, detail: :in_review, review_phase: 4, source_path: path)
      expect(row).not_to be_preparable
    end

    it 'lists a waiting source matched to no row on its own, after the dated rows' do
      path = write_source(season, 'Loose-Trophy-lt4.json', lt4_hash(results: true))
      expect(rows_for(season).last).to have_attributes(
        kind: :source, key: "#{season.id}-src-Loose-Trophy", date: nil, name: 'Loose-Trophy', status: :pending, detail: :waiting,
        source_path: path
      )
    end
  end

  # (0.20.53) the stages of the catch-up of a year pair (SeasonBoard::CatchUp)
  it 'shows each catch-up stage of a waiting source' do
    season = season_of('MASFIN', '2031-10-01', '2032-09-30')
    %w[Ready Blocked Imported].each { |name| write_source(season, "#{name}-Trophy-lt4.json", lt4_hash(results: true)) }
    stop = Ops::PipelineRun.new(status: 'refused', error: 'already_imported', finished_at: 1.hour.ago)
    facts = {
      'Ready-Trophy' => pipeline_facts('Ready-Trophy', review_phase: 5, highest_phase: 4),
      'Blocked-Trophy' => pipeline_facts('Blocked-Trophy', stage: 'blocked', review_phase: 5, highest_phase: 5, collision_bases: ['other']),
      'Imported-Trophy' => pipeline_facts('Imported-Trophy', review_phase: 2, highest_phase: 1, last_run: stop)
    }
    index = instance_double(SeasonBoard::PipelineIndex)
    allow(index).to receive(:for_entry) { |entry| facts[SeasonBoard::PipelineIndex.active_source(entry)&.base] }
    rows = described_class.new(season:, today:, data_dir:, pipeline_index: index).call.select { |row| row.kind == :source }
    expect(rows.to_h { |row| [row.name, row.detail] })
      .to eq('Blocked-Trophy' => :collision_wait, 'Imported-Trophy' => :already_imported, 'Ready-Trophy' => :awaiting_turn)
  end

  # Pipeline facts of a source in review at step 2 (five clean verdicts) unless overridden.
  def pipeline_facts(base, **overrides)
    SeasonBoard::PipelineIndex::Facts.new(
      source_id: nil, base:, source_path: nil, stage: 'needs_review', stage_reason: nil, review_phase: 2, review_count: 1, new_teams: 0,
      new_swimmers: 0, held: false, preparing: false, verdict_count: 5, fresh: true, edited_recorded: false, stale_phases: [], db_behind: false,
      collision_bases: [], last_run: nil, failed: false, source_changed: false, failed_phase: nil, failed_message: nil, highest_phase: nil, **overrides
    )
  end

  it 'leaves out a manifest PDF waiting alone: manifests are extracted for the board season only' do
    season = season_of('MASCSI', '2033-10-01', '2034-09-30')
    path = File.join(data_dir, 'manifests', season.id.to_s, 'manifest-2033-11-09-Trofeo.pdf')
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, '%PDF-1.4')
    expect(rows_for(season)).to eq([])
  end

  it 'gives a FINA or LEN season without a meeting one season row, upcoming when it starts after today, missing when past', :aggregate_failures do
    fina = season_of('MASFINA', '2031-07-20', '2031-08-05')
    len = season_of('MASLEN', '2032-06-26', '2032-07-05')
    expect(rows_for(fina)).to contain_exactly(
      have_attributes(kind: :season, key: "#{fina.id}-s", date: Date.new(2031, 7, 20), name: fina.description, status: :missing)
    )
    expect(rows_for(len)).to contain_exactly(have_attributes(kind: :season, status: :upcoming, season_type_code: 'MASLEN'))
  end

  it 'gives a FINA season with a meeting one row per meeting' do
    fina = season_of('MASFINA', '2031-07-20', '2031-08-05')
    meeting = meeting_with_results(fina, Date.new(2031, 7, 25))
    expect(rows_for(fina)).to contain_exactly(have_attributes(kind: :meeting, meeting_id: meeting.id, status: :in))
  end

  it 'gives a CSI season with nothing at all no row' do
    expect(rows_for(season_of('MASCSI', '2033-10-01', '2034-09-30'))).to eq([])
  end
end

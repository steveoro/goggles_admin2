# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# F5 (0.20.36): a team printed two ways in one source (here cut by the column width in the middle of a word, both
# new) keeps its two Phase 2 keys, but Phase 3 and Phase 5 are built with the canonical (whole) name: one swimmer key
# and one badge per swimmer, every staged row on the whole team key.
RSpec.describe DataFix::TeamAliases, type: :strategy do
  include PdfRecordsHelpers

  let(:season) { GogglesDb::Season.find(242) }
  let(:categories_cache) { PdfResults::CategoriesCache.cached_for(season) }
  let(:tmp_dir) { Dir.mktmpdir('team-aliases-chain-') }
  let(:source_path) { File.join(tmp_dir, season.id.to_s, '2025-03-15-Trofeo_ZZ_Alias-lt4.json') }
  let(:resolver) { DataFix::SourceResolver.new }
  let(:whole) { 'ZZ Polisportiva Fantasia Acquatica' }
  let(:cut) { 'ZZ Polisportiva Fantasia Acquat' }
  let(:names) { Array.new(4) { "ZZ#{FFaker::NameIT.last_name.upcase.delete("' ")} #{FFaker::NameIT.first_name.upcase.delete("' ")}" }.uniq }
  let(:name) { names.first }
  let(:document) do
    relay = pdf_result(rank: '1', relay_name: "#{cut} A", team: cut, category: '160-199', timing: '2:20.00',
                       swimmers: [pdf_member(names[0], '1980'), pdf_member(names[1], '1975'), pdf_member(names[2], '1970'), pdf_member(names[3], '1979')],
                       laps: pdf_laps([50, '35.00', '35.00'], [100, '1:10.00', '35.00'], [150, '1:45.00', '35.00']))
    pdf_document(events: [
                   pdf_event('100 m Stile Libero Femmine', [pdf_result(rank: '1', name:, year: '1980', team: whole, category: 'M45', timing: '1:10.50')]),
                   pdf_event('50 m Dorso Femmine', [pdf_result(rank: '1', name:, year: '1980', team: cut, category: 'M45', timing: '35.50')]),
                   pdf_event('4x50 m Stile Libero Femmine', [relay])
                 ])
  end
  let(:lt4) do
    PdfResults::Lt4Writer.call(document, season_id: season.id, link: { 'meetingName' => 'Trofeo ZZ Alias', 'dates' => '2025-03-15' },
                                         categories: categories_cache)
  end
  let(:whole_key) do
    last, first = name.split(' ', 2)
    "F|#{last}|#{first}|1980|#{whole}"
  end

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def phase_path(phase) = resolver.default_phase_path_for(source_path, phase)

  def phase_data(phase) = JSON.parse(File.read(phase_path(phase)))['data']

  def build_phases! # rubocop:disable Metrics/AbcSize
    FileUtils.mkdir_p(File.dirname(source_path))
    File.write(source_path, JSON.pretty_generate(lt4))
    Import::Solvers::Phase1Solver.new(season:).build!(source_path:, lt_format: 4)
    Import::Solvers::TeamSolver.new(season:).build!(source_path:, lt_format: 4)
    Import::Solvers::SwimmerSolver.new(season:, categories_cache:).build!(source_path:, lt_format: 4, phase1_path: phase_path(1), phase2_path: phase_path(2))
    Import::Solvers::EventSolver.new(season:).build!(source_path:, lt_format: 4, phase1_path: phase_path(1))
  end

  it 'keeps both Phase 2 keys and builds one Phase 3 swimmer and one badge on the whole team', :aggregate_failures do
    build_phases!
    expect(phase_data(2)['teams'].pluck('key')).to contain_exactly(cut, whole)
    expect(described_class.aliases(phase_data(2)['teams'])).to eq(cut => whole)

    keys = phase_data(3)['swimmers'].pluck('key')
    expect(keys).to include(whole_key)
    expect(keys.grep(/\|#{Regexp.escape(cut)}\z/)).to be_empty
    expect(phase_data(3)['badges'].pluck('team_key').uniq).to eq([whole])
  end

  it 'stages every individual and relay row on the whole team key', :aggregate_failures do
    build_phases!
    stats = Import::Phase5Populator.new(source_path:, phase1_path: phase_path(1), phase2_path: phase_path(2), phase3_path: phase_path(3),
                                        phase4_path: phase_path(4), categories_cache:).populate!
    expect(stats[:errors]).to be_empty

    mirs = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path)
    expect(mirs.map { |mir| [mir.swimmer_key, mir.team_key] }).to contain_exactly([whole_key, whole], [whole_key, whole])
    expect(GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: source_path).pluck(:team_key)).to eq([whole])
    expect(GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).pluck(:swimmer_key)).to include(whole_key)
  end
end

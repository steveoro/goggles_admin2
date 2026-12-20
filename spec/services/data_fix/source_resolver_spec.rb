# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe DataFix::SourceResolver, type: :service do
  subject(:resolver) { described_class.new }

  let(:temp_dir) { Dir.mktmpdir('source_resolver_spec') }
  let(:lt2_path) { File.join(temp_dir, '2026-11-08-test-meeting.json') }
  let(:lt4_path) { File.join(temp_dir, '2026-11-08-test-meeting-lt4.json') }
  let(:phase_paths) { (1..5).map { |n| File.join(temp_dir, "2026-11-08-test-meeting-lt4-phase#{n}.json") } }

  let(:lt2_header) do
    {
      'layoutType' => 2,
      'name' => 'Test Meeting',
      'meetingURL' => 'https://example.test/risultati?id=1',
      'manifestURL' => 'https://example.test/manifest?file=abc',
      'dateDay1' => '08', 'dateMonth1' => 'Novembre', 'dateYear1' => '2026',
      'venue1' => 'Test Pool'
    }
  end
  let(:lt2_with_results) do
    lt2_header.merge(
      'sections' => [
        {
          'title' => '50 Stile Libero - M45',
          'fin_sesso' => 'M',
          'fin_sigla_categoria' => 'M45',
          'rows' => [{ 'pos' => '1', 'name' => 'ROSSI Mario', 'year' => '1978', 'sex' => 'M',
                       'team' => 'Team A', 'timing' => '31.00' }]
        }
      ]
    )
  end
  let(:lt2_result_free) { lt2_header.merge('sections' => []) }

  # Shape written by PdfManifests::Lt4Builder.
  let(:manifest_lt4) do
    {
      'layoutType' => 4,
      'meetingURL' => 'https://example.test/risultati?id=1',
      'meetingName' => 'Test Meeting',
      'dates' => '2026-11-08',
      'swimmers' => {},
      'teams' => {},
      'events' => [{ 'eventCode' => '50SL', 'sessionOrder' => 1, 'eventOrder' => 1, 'results' => [] }],
      '_meta' => { 'generated_by' => 'PdfManifests::Extractor', 'meeting_only' => true, 'warnings' => [] }
    }
  end

  def write_json(path, payload)
    File.write(path, JSON.pretty_generate(payload))
  end

  # Phase file built by the pipeline (a 'built' stamp matching its data: not an operator edit).
  def stamped_payload(phase)
    payload = { 'data' => {}, '_meta' => {} }
    payload['_meta']['built'] = { 'by' => 'auto', 'digest' => DataFix::Pipeline::Digests.data_digest(payload, phase) }
    payload
  end

  # (stamped: false => pre-existing files without a build stamp, adopted as edited by DataFix::Pipeline)
  def write_phase_files(stamped: true)
    phase_paths.each_with_index do |path, index|
      write_json(path, stamped ? stamped_payload(index + 1) : { 'data' => {}, '_meta' => {} })
    end
  end

  after(:each) { FileUtils.rm_rf(temp_dir) }

  describe '#resolve_working_source_path' do
    context 'with a manifest LT4 copy and an LT2 sibling that now has results' do
      before(:each) do
        write_json(lt2_path, lt2_with_results)
        write_json(lt4_path, manifest_lt4)
        write_phase_files
      end

      shared_examples 'supersedes the manifest copy' do
        it 'returns the LT4 path re-materialized from the LT2 results' do
          expect(resolved).to eq(lt4_path)
          data = JSON.parse(File.read(lt4_path))
          expect(data['layoutType']).to eq(4)
          expect(data.dig('_meta', 'meeting_only')).to be_nil
          expect(data['events'].flat_map { |ev| Array(ev['results']) }).not_to be_empty
          expect(data['meetingURL']).to eq(lt2_header['meetingURL'])
        end

        it 'backs up the manifest copy with the .orig.json naming' do
          resolved
          backup_path = File.join(temp_dir, '2026-11-08-test-meeting-lt4.orig.json')
          expect(File).to exist(backup_path)
          expect(JSON.parse(File.read(backup_path))).to eq(manifest_lt4)
        end

        it 'removes the stale phase 1..5 files' do
          resolved
          phase_paths.each { |path| expect(File).not_to exist(path) }
        end

        it 'keeps a .orig.json backup of each existing phase file before removing it' do
          resolved
          phase_paths.each_with_index do |path, index|
            backup = path.sub(/\.json\z/, '.orig.json')
            expect(File).to exist(backup)
            expect(JSON.parse(File.read(backup))).to eq(stamped_payload(index + 1))
          end
        end

        it 'clears the data_import_* rows bound to the LT4 source' do
          allow(GogglesDb::DataImportMeetingIndividualResult).to receive(:where).and_call_original
          resolved
          expect(GogglesDb::DataImportMeetingIndividualResult).to have_received(:where).with(phase_file_path: lt4_path)
        end

        it 'uses a numbered backup when a .orig.json already exists' do
          File.write(File.join(temp_dir, '2026-11-08-test-meeting-lt4.orig.json'), '{}')
          resolved
          expect(File).to exist(File.join(temp_dir, '2026-11-08-test-meeting-lt4.orig-2.json'))
        end
      end

      context 'when given the LT2 path' do
        subject(:resolved) { resolver.resolve_working_source_path(lt2_path) }

        it_behaves_like 'supersedes the manifest copy'
      end

      context 'when given the -lt4.json path directly' do
        subject(:resolved) { resolver.resolve_working_source_path(lt4_path) }

        it_behaves_like 'supersedes the manifest copy'
      end
    end

    # (phase 09) DataFix::Pipeline#invalidate! never deletes an edited phase: a pre-existing file (no build stamp)
    # counts as edited.
    context 'with a manifest LT4 copy superseded under edited (or pre-existing) phase files' do
      before(:each) do
        write_json(lt2_path, lt2_with_results)
        write_json(lt4_path, manifest_lt4)
        write_phase_files(stamped: false)
      end

      it 're-materializes the source but keeps every phase file and marks the source blocked' do
        expect(resolver.resolve_working_source_path(lt2_path)).to eq(lt4_path)
        expect(JSON.parse(File.read(lt4_path)).dig('_meta', 'meeting_only')).to be_nil
        phase_paths.each { |path| expect(File).to exist(path) }

        row = Ops::PipelineSource.find_by(base: '2026-11-08-test-meeting')
        expect(row).to have_attributes(stage: 'blocked', stage_reason: Ops::PipelineSource::SOURCE_CHANGED_UNDER_EDITS)
        expect(row.stage_details).to include('phases' => [1, 2, 3, 4, 5], 'edited' => [1, 2, 3, 4, 5], 'reason' => 'manifest_superseded')
      end
    end

    context 'with a manifest LT4 copy and a still result-free LT2 sibling' do
      before(:each) do
        write_json(lt2_path, lt2_result_free)
        write_json(lt4_path, manifest_lt4)
        write_phase_files
      end

      [:lt2_path, :lt4_path].each do |given|
        it "reuses the manifest copy untouched (given #{given})" do
          before_content = File.read(lt4_path)
          expect(resolver.resolve_working_source_path(send(given))).to eq(lt4_path)
          expect(File.read(lt4_path)).to eq(before_content)
          expect(Dir.glob(File.join(temp_dir, '*.orig*.json'))).to be_empty
          phase_paths.each { |path| expect(File).to exist(path) }
        end
      end
    end

    context 'with a regular (non-manifest) LT4 working copy' do
      let(:working_copy) do
        Import::Adapters::Layout2To4.normalize(data_hash: lt2_with_results).merge('_meta' => { 'retry_needed' => false })
      end

      before(:each) do
        write_json(lt2_path, lt2_with_results)
        write_json(lt4_path, working_copy)
        write_phase_files
      end

      [:lt2_path, :lt4_path].each do |given|
        it "reuses the working copy untouched (given #{given})" do
          before_content = File.read(lt4_path)
          expect(resolver.resolve_working_source_path(send(given))).to eq(lt4_path)
          expect(File.read(lt4_path)).to eq(before_content)
          expect(Dir.glob(File.join(temp_dir, '*.orig*.json'))).to be_empty
          phase_paths.each { |path| expect(File).to exist(path) }
        end
      end
    end

    context 'with a manifest LT4 file and no LT2 sibling' do
      before(:each) { write_json(lt4_path, manifest_lt4) }

      it 'returns the manifest file untouched' do
        before_content = File.read(lt4_path)
        expect(resolver.resolve_working_source_path(lt4_path)).to eq(lt4_path)
        expect(File.read(lt4_path)).to eq(before_content)
      end
    end
  end

  describe '#source_result_free? / #source_has_result_rows? with PDF ranking & stats sections' do
    let(:ranking_and_stats_sections) do
      [
        { 'title' => 'Overall Team Ranking', 'ranking' => true,
          'rows' => [{ 'pos' => '1', 'team' => 'Team A', 'ind_score' => '10', 'overall_score' => '10' }] },
        { 'title' => 'Overall Stats', 'stats' => true, 'rows' => [{ 'stats_label' => 'Teams', 'stats_value' => '1' }] }
      ]
    end

    it 'ignores the ranking & stats rows of an LT2 source' do
      write_json(lt2_path, lt2_header.merge('sections' => ranking_and_stats_sections))

      expect(resolver.source_result_free?(lt2_path)).to be true
      expect(resolver.source_has_result_rows?(lt2_path)).to be false
    end

    it 'still counts the actual result sections' do
      write_json(lt2_path, lt2_with_results.merge('sections' => lt2_with_results['sections'] + ranking_and_stats_sections))

      expect(resolver.source_result_free?(lt2_path)).to be false
      expect(resolver.source_has_result_rows?(lt2_path)).to be true
    end
  end

  # K3 (0.20.27): FICR groups by the age in the meeting's year, the FIN Master rule by the age in the year the
  # season ends; the categories of a FICR crawl are computed once by Data-Fix's rule, whatever its codes.
  describe '#resolve_working_source_path with a FICR crawl (categories by the year of birth)' do
    let(:season_dir) { File.join(temp_dir, '262').tap { |dir| FileUtils.mkdir_p(dir) } } # (season 262: 2026-10-01..2027-09-30)
    let(:ficr_path) { File.join(season_dir, '2026-11-08-ficr-meeting-lt4.json') }
    let(:ficr_url) { 'https://nuoto.ficr.it/#/NUO/tempi/Trofeo%20Test/2026/29/27/AAX/1' }
    let(:last_name) { FFaker::NameIT.last_name.upcase }
    let(:first_name) { FFaker::NameIT.first_name.upcase }
    let(:mark) { { 'category_rule' => 'year_of_birth' } }

    def swimmer_key(year) = "F|#{last_name}|#{first_name}|#{year}|TEAM A"

    def ficr_crawl(year:, category:, url: ficr_url, meta: nil)
      swimmer = { 'lastName' => last_name, 'firstName' => first_name, 'gender' => 'F', 'year' => year, 'team' => 'TEAM A',
                  'category' => category }.compact
      individual = { 'swimmer' => swimmer_key(year), 'team' => 'TEAM A', 'timing' => "3'01.00", 'gender' => 'F',
                     'category' => category, 'source_category' => '60F' }
      relay = { 'relay' => true, 'team' => 'TEAM A', 'timing' => "2'10.00", 'category' => '100-119', 'source_category' => '10M' }
      {
        'layoutType' => 4, 'meetingURL' => url, 'meetingName' => 'Trofeo Test', 'dates' => '2026-11-08', 'seasonId' => 262,
        'swimmers' => { swimmer_key(year) => swimmer }, 'teams' => {},
        'events' => [
          { 'eventCode' => '200DO', 'eventGender' => 'X', 'relay' => false, 'results' => [individual] },
          { 'eventCode' => '4X50SL', 'eventGender' => 'X', 'relay' => true, 'results' => [relay] }
        ]
      }.merge(meta ? { '_meta' => meta } : {})
    end

    def ficr_phase_paths = (3..5).map { |n| ficr_path.sub(/\.json\z/, "-phase#{n}.json") }
    def backups = Dir.glob(File.join(season_dir, '*.orig*.json'))
    def resolved_data = JSON.parse(File.read(ficr_path))
    def ficr_pipeline = DataFix::Pipeline.for(ficr_path, progress: Import::Progress::Null.new)

    # Phases 1-5 built by the pipeline from the current source file (a build stamp with its real input digests).
    def stamp_ficr_phases!
      pipeline = ficr_pipeline
      # (every file first: the inputs of a phase digest its upstream phase files)
      DataFix::Pipeline::PHASES.map { |phase| pipeline.phase_path(phase) }.each { |path| write_json(path, { 'data' => {}, '_meta' => {} }) }
      DataFix::Pipeline::PHASES.each do |phase|
        body = JSON.parse(File.read(pipeline.phase_path(phase)))
        body['_meta']['built'] = { 'by' => 'auto', 'digest' => DataFix::Pipeline::Digests.data_digest(body, phase),
                                   'inputs' => DataFix::Pipeline::Digests.projections(phase, pipeline) }
        write_json(pipeline.phase_path(phase), body)
      end
    end

    def stale_phases
      pipeline = ficr_pipeline
      DataFix::Pipeline::PHASES.select { |phase| pipeline.phase_exists?(phase) && pipeline.stale?(phase).any? }
    end

    it 'rewrites the individual categories from the year of birth, once, keeping source_category' do
      write_json(ficr_path, ficr_crawl(year: 1962, category: 'M60')) # (64 in 2026, 65 in 2027)

      expect(resolver.resolve_working_source_path(ficr_path)).to eq(ficr_path)
      expect(resolved_data.dig('events', 0, 'results', 0)).to include('category' => 'M65', 'source_category' => '60F')
      expect(resolved_data.dig('swimmers', swimmer_key(1962), 'category')).to eq('M65')
      expect(resolved_data['_meta']).to include(mark)
      expect(backups.size).to eq(1)

      after_first = File.read(ficr_path)
      described_class.new.resolve_working_source_path(ficr_path)
      expect(File.read(ficr_path)).to eq(after_first)
      expect(backups.size).to eq(1)
    end

    it 'fills the blank categories of a FICR crawl (rows no FICR subcategory returned)' do
      data = ficr_crawl(year: 1962, category: nil)
      data['events'][0]['results'][0]['source_category'] = nil
      write_json(ficr_path, data)

      resolver.resolve_working_source_path(ficr_path)

      expect(resolved_data.dig('events', 0, 'results', 0, 'category')).to eq('M65')
      expect(resolved_data['_meta']).to include(mark)
    end

    it 'keeps a category the operator edited after the mark' do
      write_json(ficr_path, ficr_crawl(year: 1962, category: 'M60', meta: mark))
      before_content = File.read(ficr_path)

      resolver.resolve_working_source_path(ficr_path)

      expect(File.read(ficr_path)).to eq(before_content)
      expect(backups).to be_empty
    end

    it 'marks a FICR crawl whose categories are already right without invalidating its phases or making them stale' do
      write_json(ficr_path, ficr_crawl(year: 1997, category: 'M30')) # (29 in 2026, 30 in 2027)
      stamp_ficr_phases!

      resolver.resolve_working_source_path(ficr_path)

      expect(resolved_data['_meta']).to include(mark)
      expect(resolved_data.dig('events', 0, 'results', 0, 'category')).to eq('M30')
      ficr_phase_paths.each { |path| expect(File).to exist(path) }
      expect(stale_phases).to be_empty
    end

    it 'after a category change, rebuilds phases 3-5 and leaves phases 1 and 2 current' do
      write_json(ficr_path, ficr_crawl(year: 1962, category: 'M60'))
      stamp_ficr_phases!

      resolver.resolve_working_source_path(ficr_path)

      expect(ficr_phase_paths.map { |path| File.exist?(path) }).to eq([false, false, false])
      expect(stale_phases).to be_empty # (phases 1 and 2: their source input re-stamped)
    end

    it 'leaves the relay category as printed' do
      write_json(ficr_path, ficr_crawl(year: 1962, category: 'M60'))

      resolver.resolve_working_source_path(ficr_path)

      expect(resolved_data.dig('events', 1, 'results', 0)).to include('category' => '100-119', 'source_category' => '10M')
    end

    it 'keeps the band of a swimmer without a year of birth and still marks the file' do
      write_json(ficr_path, ficr_crawl(year: nil, category: 'M60'))

      resolver.resolve_working_source_path(ficr_path)

      expect(resolved_data.dig('events', 0, 'results', 0, 'category')).to eq('M60')
      expect(resolved_data['_meta']).to include(mark)
    end

    it 'counts the skipped categories in its log line (a swimmer without a year of birth keeps its band)' do
      write_json(ficr_path, ficr_crawl(year: nil, category: 'M60'))
      allow(Rails.logger).to receive(:info).and_call_original

      resolver.resolve_working_source_path(ficr_path)

      expect(Rails.logger).to have_received(:info).with(/Normalized result categories .* 2 skipped/)
    end

    it 'leaves a FICR crawl with no swimmers (relays only) untouched, with no warning' do
      data = ficr_crawl(year: 1962, category: 'M60').merge('swimmers' => {})
      data['events'].shift
      write_json(ficr_path, data)
      before_content = File.read(ficr_path)
      allow(Rails.logger).to receive(:warn).and_call_original

      resolver.resolve_working_source_path(ficr_path)

      expect(File.read(ficr_path)).to eq(before_content)
      expect(Rails.logger).not_to have_received(:warn).with(/category normalization skipped/)
    end

    it 'takes a FICR meetingURL with a raw space as a FICR crawl' do
      write_json(ficr_path, ficr_crawl(year: 1962, category: 'M60', url: 'https://nuoto.ficr.it/#/NUO/tempi/Trofeo Test/2026/29/27/AAX/1'))

      resolver.resolve_working_source_path(ficr_path)

      expect(resolved_data.dig('events', 0, 'results', 0, 'category')).to eq('M65')
    end

    it 'leaves a crawl of another site with season codes untouched' do
      write_json(ficr_path, ficr_crawl(year: 1962, category: 'M60', url: "#{Sources::CrawlKinds::FIN_RESULTS_BASE_URL}150097:x.html"))
      before_content = File.read(ficr_path)

      resolver.resolve_working_source_path(ficr_path)

      expect(File.read(ficr_path)).to eq(before_content)
      expect(backups).to be_empty
    end
  end
end

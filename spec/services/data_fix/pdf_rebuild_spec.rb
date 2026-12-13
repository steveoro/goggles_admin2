# frozen_string_literal: true

require 'rails_helper'

# A PDF extracted again by a fixed layout profile: the phases whose section of the source changed (and the phases
# built on them) are discarded, the others are kept (edits included) and re-stamped on the new source.
RSpec.describe DataFix::PdfRebuild do
  let(:tmp_dir) { Dir.mktmpdir('pdf-rebuild-') }
  let(:pipeline) { pipeline_from_fixture('clean_fin', dir: tmp_dir) }
  let(:source) { pipeline.source_path }
  let(:old_lt4) { source.sub('-lt4.json', '-lt4.orig.json') }

  before(:each) do
    add_later_phases
    FileUtils.cp(source, old_lt4) # (the backup the forced extraction writes)
    allow(SeasonBoard::Scheduler).to receive(:prepare!).and_return(true)
  end

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  # Phase 4 + flat phase 5 files stamped as built.
  def add_later_phases
    PhaseFileManager.new(pipeline.phase_path(4)).write!(
      data: { 'sessions' => [{ 'session_order' => 1, 'events' => [{ 'key' => '50SL', 'session_order' => 1, 'event_type_id' => 1, 'id' => nil }] }] },
      meta: { 'generator' => 'spec' }
    )
    PhaseFileManager.new(pipeline.phase_path(5)).write_payload!('name' => 'phase5', 'programs' => [])
    pipeline.reload!
    [4, 5].each { |phase| pipeline.send(:stamp_built!, phase) }
    pipeline.reload!
  end

  # The new extraction: the source rewritten with +changes+ applied.
  def reextract!(&)
    data = JSON.parse(File.read(source))
    yield(data)
    data['_meta'] = { 'source' => 'pdf_profile', 'profile' => 'fin', 'profile_version' => 3 }
    File.write(source, JSON.pretty_generate(data))
  end

  def fresh_pipeline = DataFix::Pipeline.for(source, progress: Import::Progress::Null.new, actor: :auto)

  def call(origin: 'operator')
    described_class.call(lt4_path: source, old_lt4_path: old_lt4, origin:, season_id: 242, fin_event_id: 'FIN-1')
  end

  context 'when the teams changed' do
    before(:each) do
      pipeline.mark_edited!(1, action: 'spec_edit')
      reextract! { |data| data['teams'] = { 'Nuoto Club' => { 'name' => 'Nuoto Club' } } }
    end

    it 'discards the teams step and the steps built on it' do
      result = call
      expect(result).to have_attributes(changed: [2, 5], discarded: [2, 3, 5], kept: [1, 4], refused: false)
      expect([1, 2, 3, 4, 5].map { |phase| fresh_pipeline.phase_exists?(phase) }).to eq([true, false, false, true, false])
    end

    it 'keeps the other steps fresh on the new source, edits included' do
      call
      expect(fresh_pipeline.stale?(1)).to eq([])
      expect(fresh_pipeline.stale?(4)).to eq([])
      expect(fresh_pipeline.edited?(1)).to be(true)
    end

    it 'queues the prepare of an operator run' do
      call
      expect(SeasonBoard::Scheduler).to have_received(:prepare!)
        .with(season_id: 242, source_path: source, origin: 'operator', fin_event_id: 'FIN-1')
    end

    it 'queues the prepare of an automatic run as automatic (refused by the job when automatic prepares are off)' do
      call(origin: 'auto')
      expect(SeasonBoard::Scheduler).to have_received(:prepare!)
        .with(season_id: 242, source_path: source, origin: 'auto', fin_event_id: 'FIN-1')
    end

    it 'records an event' do
      call
      expect(Ops::Event.where(kind: 'datafix.pdf_rebuilt').last&.data).to include('discarded' => [2, 3, 5])
    end
  end

  context 'when a changed step holds edits' do
    before(:each) do
      pipeline.mark_edited!(3, action: 'spec_edit')
      reextract! { |data| data['teams'] = { 'Nuoto Club' => { 'name' => 'Nuoto Club' } } }
    end

    it 'keeps every step of an automatic run (edits made after the planner looked), blocking the source for the operator' do
      expect(call(origin: 'auto')).to have_attributes(refused: :edited, discarded: [])
      expect([1, 2, 3, 4, 5].map { |phase| fresh_pipeline.phase_exists?(phase) }).to all(be(true))
      expect(fresh_pipeline.edited?(3)).to be(true)
      expect(fresh_pipeline.stale?(1)).to eq([]) # (the unchanged steps are still moved onto the new source)
      expect(SeasonBoard::Scheduler).not_to have_received(:prepare!)
    end

    it 'discards it on the operator\'s approval' do
      expect(call).to have_attributes(refused: false, discarded: [2, 3, 5])
    end
  end

  context 'when another owner holds the build lease' do
    before(:each) do
      reextract! { |data| data['teams'] = { 'Nuoto Club' => { 'name' => 'Nuoto Club' } } }
      allow_any_instance_of(DataFix::Pipeline).to receive(:leased_by_another?).and_return(true) # rubocop:disable RSpec/AnyInstance
    end

    it 'touches nothing and says so (the caller retries)' do
      expect(call).to have_attributes(refused: :leased, discarded: [])
      expect([1, 2, 3, 4, 5].map { |phase| fresh_pipeline.phase_exists?(phase) }).to all(be(true))
      expect(SeasonBoard::Scheduler).not_to have_received(:prepare!)
    end
  end

  context 'when only the extraction notes changed' do
    before(:each) { reextract! { |data| data } }

    it 'discards nothing and keeps every step fresh' do
      expect(call).to have_attributes(changed: [], discarded: [], kept: [1, 2, 3, 4, 5])
      expect([1, 2, 3, 4, 5].map { |phase| fresh_pipeline.stale?(phase) }).to all(eq([]))
    end
  end

  context 'without the previous extraction' do
    before(:each) do
      FileUtils.rm_f(old_lt4)
      reextract! { |data| data }
    end

    it 'discards every step' do
      expect(call).to have_attributes(discarded: [1, 2, 3, 4, 5], kept: [])
    end
  end
end

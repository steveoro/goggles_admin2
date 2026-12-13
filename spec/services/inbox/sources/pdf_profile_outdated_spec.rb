# frozen_string_literal: true

require 'rails_helper'
require_relative '../summary_fixtures'

# The layout profile is stubbed ('fin' at version 3); every file lives in a temporary data folder.
RSpec.describe Inbox::Sources::PdfProfileOutdated do
  include InboxSummaryFixtures

  around(:each) { |example| I18n.with_locale(:en) { example.run } }

  let(:data_dir) { Pathname.new(Dir.mktmpdir('inbox-pdf-outdated-')).realpath }
  let(:season) { FactoryBot.build_stubbed(:season, id: 262) }
  let(:context) { inbox_context(data_dir:, season:) }

  before(:each) do
    allow(PdfResults::ProfileRegistry).to receive(:find).and_return(nil)
    allow(PdfResults::ProfileRegistry).to receive(:find).with('fin').and_return(instance_double(PdfResults::Profile, id: 'fin', version: 3))
    DataFix::Automation.store!(:auto_pdf_extract, true)
  end

  after(:each) { FileUtils.rm_rf(data_dir) }

  # The LT4 of +base+ in +folder+ (profile 'fin' at +version+) and its PDF; returns the LT4 path.
  def extraction!(base, version: 2, folder: 'results.new')
    lt4 = data_dir.join(folder, '262', "#{base}-lt4.json")
    FileUtils.mkdir_p(lt4.dirname)
    File.write(lt4, JSON.pretty_generate('layoutType' => 4, 'events' => [],
                                         '_meta' => { 'source' => 'pdf_profile', 'profile' => 'fin', 'profile_version' => version }))
    FileUtils.mkdir_p(data_dir.join('pdfs/262'))
    File.write(data_dir.join('pdfs/262', "#{base}.pdf"), '%PDF')
    lt4.to_s
  end

  def edit!(lt4)
    PhaseFileManager.new(lt4.sub('.json', '-phase1.json')).write!(data: { 'meeting' => {} }, meta: {})
    DataFix::Pipeline.for(lt4, progress: Import::Progress::Null.new).mark_edited!(1, action: 'spec_edit')
  end

  it 'is registered in the inbox registry' do
    expect(Inbox::Registry.sources).to include(described_class)
  end

  it 'lists an outdated extraction with edited steps, opening its Data-Fix steps' do
    lt4 = extraction!('2026-11-01-Memorial-res')
    edit!(lt4)
    item = described_class.new.items(context).sole
    expect(item).to have_attributes(key: 'pdf:262:2026-11-01-Memorial-res-lt4.json:profile_outdated', kind: :pdf_profile_outdated, band: :review,
                                    subject: hash_including(lt4_path: lt4, season_id: 262))
    expect(item.title).to eq(I18n.t('inbox.pdf_profile_outdated.title', name: '2026-11-01-Memorial-res.pdf', profile: 'fin', from: 2, to: 3))
    expect(item.action).to have_attributes(http_method: :get, path: Rails.application.routes.url_helpers.review_sessions_path(file_path: lt4))
  end

  it 'lists an unedited one too, saying whether the automation extracts it again (the planner may still skip it)' do
    extraction!('2026-11-01-Memorial-res')
    expect(described_class.new.items(context).sole).to have_attributes(band: :notice, detail: I18n.t('inbox.pdf_profile_outdated.detail_automatic'))

    DataFix::Automation.store!(:auto_pdf_extract, false)
    expect(described_class.new.items(context).sole).to have_attributes(band: :review, detail: I18n.t('inbox.pdf_profile_outdated.detail_automation_off'))
  end

  it 'says when its new extraction is queued or running' do
    extraction!('2026-11-01-Memorial-res')
    PdfResults::ScanState.queue!(data_dir.join('pdfs/262/2026-11-01-Memorial-res.pdf'), { force: true }, engine: 'profile', origin: 'auto')
    expect(described_class.new.items(context).sole).to have_attributes(band: :notice, detail: I18n.t('inbox.pdf_profile_outdated.detail_pending'))
  end

  it 'stays next to the board item of the same source (not merged with it by file path)' do
    lt4 = extraction!('2026-11-01-Memorial-res')
    edit!(lt4)
    board = Class.new(Inbox::Source) do
      define_singleton_method(:key) { :needs_review }
      define_singleton_method(:name) { 'TestNeedsReview' }
      define_method(:items) do |_context|
        [item(key: 'board:150091', kind: :needs_review, band: :review, title: 'Needs review', action: action('Open', '/'), subject: { file_path: lt4 })]
      end
    end
    sources = Inbox::Builder.new(sources: [board, described_class]).call(context).items.map(&:source)
    expect(sources).to contain_exactly(:needs_review, :pdf_profile_outdated)
  end

  it 'never lists a current or a committed extraction' do
    edit!(extraction!('2026-11-01-Memorial-res', version: 3))
    extraction!('2026-10-01-Trofeo-res', folder: 'results.done')
    DataFix::Automation.store!(:auto_pdf_extract, false)
    expect(described_class.new.items(context)).to be_empty
  end

  it 'lists nothing without a board season' do
    edit!(extraction!('2026-11-01-Memorial-res'))
    expect(described_class.new.items(inbox_context(data_dir:))).to be_empty
  end
end

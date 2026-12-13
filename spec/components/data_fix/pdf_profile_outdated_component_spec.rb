# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# Every file lives in a temporary data root, never in crawler/data; the layout profile is stubbed ('fin' at version 3).
RSpec.describe DataFix::PdfProfileOutdatedComponent, type: :component do
  let(:data_root) { Pathname.new(Dir.mktmpdir('pdf-profile-outdated-spec-')).realpath }
  let(:source_path) { data_root.join('results.new/262/2026-11-01-Memorial-res-lt4.json').to_s }
  let(:pdf) { data_root.join('pdfs/262/2026-11-01-Memorial-res.pdf') }

  before(:each) do
    allow(PdfResults::ProfileRegistry).to receive(:find).and_return(nil)
    allow(PdfResults::ProfileRegistry).to receive(:find).with('fin').and_return(instance_double(PdfResults::Profile, id: 'fin', version: 3))
  end

  after(:each) { FileUtils.rm_rf(data_root) }

  def write_source(version: 2, path: source_path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.pretty_generate('layoutType' => 4, 'events' => [],
                                          '_meta' => { 'source' => 'pdf_profile', 'profile' => 'fin', 'profile_version' => version }))
  end

  def write_pdf
    FileUtils.mkdir_p(pdf.dirname)
    File.write(pdf, '%PDF')
  end

  def render_for(source = source_path, **options)
    render_inline(described_class.new(source_path: source, data_root:, **options))
  end

  it 'names the profile versions and offers to extract again with the current one and rebuild' do
    write_source
    write_pdf
    render_for(edited_phases: [])

    expect(page).to have_css('#data-fix-pdf-profile-outdated', text: I18n.t('data_fix.pdf_profile_outdated.title', profile: 'fin', from: 2, to: 3))
    form = page.find("form[action='/sources/pdfs/extract']")
    expect(form).to have_css('input[name="path"][value="pdfs/262/2026-11-01-Memorial-res.pdf"]', visible: :hidden)
    expect(form).to have_css('input[name="rebuild"][value="1"]', visible: :hidden)
    expect(form).to have_button(I18n.t('data_fix.pdf_profile_outdated.button', to: 3))
    expect(form.find('button')['data-turbo-confirm']).to eq(I18n.t('data_fix.pdf_profile_outdated.confirm', name: pdf.basename.to_s, to: 3))
  end

  it 'lists the edited steps as "may be discarded" in the confirmation' do
    write_source
    write_pdf
    render_for(edited_phases: [1, 3])

    confirm = page.find("form[action='/sources/pdfs/extract'] button")['data-turbo-confirm']
    expect(confirm).to include(I18n.t('data_fix.pdf_profile_outdated.edited', phases: '1, 3'))
  end

  it 'finds the edited steps itself when not given' do
    write_source
    write_pdf
    PhaseFileManager.new(source_path.sub('.json', '-phase1.json')).write!(data: { 'meeting' => {} }, meta: {})
    DataFix::Pipeline.for(source_path, progress: Import::Progress::Null.new).mark_edited!(1, action: 'spec_edit')
    render_for

    expect(page.find("form[action='/sources/pdfs/extract'] button")['data-turbo-confirm'])
      .to include(I18n.t('data_fix.pdf_profile_outdated.edited', phases: '1'))
  end

  it 'says the extraction is queued instead of offering it again' do
    write_source
    write_pdf
    PdfResults::ScanState.queue!(pdf, { force: true }, engine: 'profile')
    render_for(edited_phases: [])

    expect(page).to have_css('#data-fix-pdf-profile-outdated', text: I18n.t('data_fix.pdf_profile_outdated.pending'))
    expect(page).to have_no_css("form[action='/sources/pdfs/extract']")
  end

  it 'points to the Sources PDFs tab when the PDF is missing' do
    write_source
    render_for(edited_phases: [])

    expect(page).to have_css('#data-fix-pdf-profile-outdated', text: I18n.t('data_fix.pdf_profile_outdated.missing', name: pdf.basename.to_s, season_id: '262'))
    expect(page).to have_no_css("form[action='/sources/pdfs/extract']")
    expect(page).to have_link(I18n.t('data_fix.pdf_reextract.pdfs_tab'), href: '/sources/pdfs?season_id=262')
  end

  it 'renders nothing while a layout profile file cannot be loaded (never breaks the Data-Fix page)' do
    write_source
    write_pdf
    allow(PdfResults::ProfileRegistry).to receive(:find).with('fin').and_raise(PdfResults::Profile::Invalid, 'bad yaml')
    expect(render_for(edited_phases: []).to_html).to be_blank
  end

  it 'renders nothing for an extraction by the current version, a missing source or a committed one' do
    write_source(version: 3)
    write_pdf
    expect(render_for(edited_phases: []).to_html).to be_blank
    expect(render_for(data_root.join('results.new/262/none-lt4.json').to_s).to_html).to be_blank

    done = data_root.join('results.done/262/2026-11-01-Memorial-res-lt4.json').to_s
    write_source(path: done)
    expect(render_for(done, edited_phases: []).to_html).to be_blank
  end
end

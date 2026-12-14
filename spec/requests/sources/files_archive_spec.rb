# frozen_string_literal: true

require 'rails_helper'

# 0.20.18: the Archive / Move back buttons of the Files tab (Sources::Archive::Run).
RSpec.describe 'Sources files: Archive and Move back' do
  include_context 'with a Sources data root'

  let(:lock_dir) { Dir.mktmpdir('files-archive-lock-') }

  def html = response.parsed_body

  def forms(action) = html.css("form[action=\"/sources/files/#{action}\"]")

  before(:each) { Sources::Cleanup::ApplyLock.lock_dir = lock_dir }

  after(:each) do
    Sources::Cleanup::ApplyLock.lock_dir = nil
    FileUtils.rm_rf(lock_dir)
  end

  it 'shows Archive on a source and a manifest, not on a phase file, with the files and the folder in the confirmation' do
    write_data('results.new/262/X.json', '{}')
    write_data('results.new/262/X-lt4-phase1.json', '{}')
    get sources_files_path(dir: 'results.new/262')
    expect(forms('archive').map { |form| form.at_css('input[name="path"]')['value'] }).to eq(['results.new/262/X.json'])
    expect(forms('archive').first['data-turbo-confirm']).to include('X-lt4-phase1.json', 'results.done/262')
    write_data('manifests/262/manifest-M.pdf', '%PDF')
    get sources_files_path(dir: 'manifests/262')
    expect(forms('archive').size).to eq(1)
  end

  it 'says in the confirmation what each kind of group brings along and whether it can come back' do
    write_data('results.new/262/X.json', '{}')
    write_data('results.new/262/X-lt4-phase1.json', '{}')
    write_data('manifests/262/manifest-M.pdf', '%PDF')
    write_data('manifests/262/manifest-M.txt', 'text')
    write_data('results.done/262/C-lt4.json', '{}')
    write_data('results.new/262/C-lt4.log', 'log')
    get sources_files_path(dir: 'results.new/262')
    confirms = forms('archive').to_h { |form| [form.at_css('input[name="path"]')['value'], form['data-turbo-confirm']] }
    expect(confirms['results.new/262/X.json']).to include(I18n.t('sources.files.archive_notes.results_set'))
    expect(confirms['results.new/262/C-lt4.log']).to include(I18n.t('sources.files.archive_notes.leftover'))
    get sources_files_path(dir: 'manifests/262')
    expect(forms('archive').first['data-turbo-confirm']).to include(I18n.t('sources.files.archive_notes.manifest'))
    expect(I18n.t('sources.files.archive_notes.manifest')).not_to eq(I18n.t('sources.files.archive_notes.results_set'))
  end

  it 'names the duplicates folder in the notice when an identical copy was already archived' do
    write_data('manifests/262/manifest-M.pdf', '%PDF')
    write_data('manifests.done/262/manifest-M.pdf', '%PDF')
    post sources_file_archive_path, params: { path: 'manifests/262/manifest-M.pdf' }
    expect(flash[:notice]).to include('manifest-M.pdf', 'results.backup/262/archive-')
  end

  it 'says nothing moved when the first move failed (no run folder)' do
    write_data('manifests/262/manifest-M.pdf', '%PDF')
    allow_any_instance_of(Sources::Cleanup::Mover).to receive(:call).and_raise(Errno::EACCES) # rubocop:disable RSpec/AnyInstance
    post sources_file_archive_path, params: { path: 'manifests/262/manifest-M.pdf' }
    error = 'manifests/262/manifest-M.pdf: Errno::EACCES: Permission denied'
    expect(flash[:alert]).to eq(I18n.t('sources.files.archive_failed_none', name: 'manifest-M.pdf', error:))
  end

  it 'archives with a notice naming the folder, back to the listing' do
    write_data('results.new/262/X.json', '{}')
    write_data('results.new/262/X-lt4-phase1.json', '{}')
    post sources_file_archive_path, params: { path: 'results.new/262/X.json', return_to: '/sources/files?dir=results.new%2F262' }
    expect(response).to redirect_to('/sources/files?dir=results.new%2F262')
    expect(flash[:notice]).to include('X.json', 'results.done/262')
    expect(data_root.join('results.done/262/X-lt4-phase1.json')).to exist
  end

  it 'shows Move back in pdfs.done (no other action there) and moves the PDF back' do
    write_data('pdfs.done/262/R-res.pdf', '%PDF')
    get sources_files_path(dir: 'pdfs.done/262')
    expect(forms('move_back').size).to eq(1)
    expect(html.css('form[action="/sources/files"] button.btn-outline-danger')).to be_empty
    expect(html.at_css('#sources-files-read-only').text).to include(I18n.t('sources.files.read_only_move_back'))
    post sources_file_move_back_path, params: { path: 'pdfs.done/262/R-res.pdf' }
    expect(flash[:notice]).to include('pdfs/262')
    expect(data_root.join('pdfs/262/R-res.pdf')).to exist
  end

  it 'offers no Move back on a set a commit archived, and says why a refused click did nothing' do
    write_data('results.done/262/C.json', '{}')
    get sources_files_path(dir: 'results.done/262')
    expect(forms('move_back')).to be_empty
    expect(forms('archive')).to be_empty
    post sources_file_move_back_path, params: { path: 'results.done/262/C.json' }
    expect(flash[:warning]).to include(I18n.t('sources.cleanup.reasons.committed_set'))
    expect(data_root.join('results.done/262/C.json')).to exist
  end

  it 'offers Move back on a set the Archive button put in results.done' do
    write_data('results.new/262/X.json', '{}')
    post sources_file_archive_path, params: { path: 'results.new/262/X.json' }
    get sources_files_path(dir: 'results.done/262')
    expect(forms('move_back').map { |form| form.at_css('input[name="path"]')['value'] }).to eq(['results.done/262/X.json'])
  end

  it 'refuses a path outside the data root' do
    post sources_file_archive_path, params: { path: '../outside.json' }
    expect(flash[:warning]).to be_present
    expect(response).to have_http_status(:see_other)
  end
end

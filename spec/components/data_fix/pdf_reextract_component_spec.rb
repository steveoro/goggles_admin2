# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# Every file lives in a temporary data root, never in crawler/data.
RSpec.describe DataFix::PdfReextractComponent, type: :component do
  let(:data_root) { Pathname.new(Dir.mktmpdir('pdf-reextract-spec-')).realpath }
  let(:source_path) { data_root.join('results.new/262/2026-11-01-Memorial-res-lt4.json').to_s }

  after(:each) { FileUtils.rm_rf(data_root) }

  def write_file(relative, content = '%PDF')
    data_root.join(relative).tap do |path|
      FileUtils.mkdir_p(path.dirname)
      File.write(path, content)
    end
  end

  def render_for(source = source_path, **options)
    render_inline(described_class.new(source_path: source, data_root:, **options))
  end

  it 'offers the forced extraction of the PDF, with its confirmation, and the PDF page' do
    write_file('pdfs/262/2026-11-01-Memorial-res.pdf')
    render_for

    expect(page).to have_css('#data-fix-pdf-reextract[data-pdf-reextract="available"]', text: '2026-11-01-Memorial-res.pdf')
    form = page.find("form[action='/sources/pdfs/extract']")
    expect(form).to have_css('input[name="path"][value="pdfs/262/2026-11-01-Memorial-res.pdf"]', visible: :hidden)
    expect(form).to have_css('input[name="force"][value="1"]', visible: :hidden)
    expect(form).to have_button(I18n.t('data_fix.pdf_reextract.button'))
    expect(form.find('button')['data-turbo-confirm']).to eq(I18n.t('data_fix.pdf_reextract.confirm', name: '2026-11-01-Memorial-res.pdf'))
    expect(page).to have_link(I18n.t('data_fix.pdf_reextract.pdf_page'), href: '/sources/pdfs/show?path=pdfs%2F262%2F2026-11-01-Memorial-res.pdf')
  end

  it 'names the DOM ids after the given id' do
    write_file('pdfs/262/2026-11-01-Memorial-res.pdf')
    render_for(id: 'commit-summary-pdf-reextract')
    expect(page).to have_css('#commit-summary-pdf-reextract #btn-commit-summary-pdf-reextract')
  end

  it 'says where the PDF is expected and links the Sources PDFs tab when the PDF is missing' do
    render_for

    expect(page).to have_css('#data-fix-pdf-reextract[data-pdf-reextract="missing"]',
                             text: I18n.t('data_fix.pdf_reextract.missing', name: '2026-11-01-Memorial-res.pdf', season_id: '262'))
    expect(page).to have_no_css('form')
    expect(page).to have_link(I18n.t('data_fix.pdf_reextract.pdfs_tab'), href: '/sources/pdfs?season_id=262')
  end

  it 'treats a PDF outside the Sources data root as missing' do
    other_root = Pathname.new(Dir.mktmpdir('pdf-reextract-other-')).realpath
    pdf = other_root.join('pdfs/262/x-res.pdf')
    FileUtils.mkdir_p(pdf.dirname)
    File.write(pdf, '%PDF')
    render_for(other_root.join('results.new/262/x-res-lt4.json').to_s)
    expect(page).to have_css('[data-pdf-reextract="missing"]')
  ensure
    FileUtils.rm_rf(other_root) if other_root
  end

  it 'renders nothing for a source not named or placed like an extraction output' do
    expect(render_for(data_root.join('results.new/262/crawled.json').to_s).to_html).to be_blank
    expect(render_for(nil).to_html).to be_blank
  end
end

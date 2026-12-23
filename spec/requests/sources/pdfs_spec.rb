# frozen_string_literal: true

require 'rails_helper'

# PDFs tab, the PDF page and the background scan (ported from the former PDF page specs: odd file names, missing
# file, the log). Nothing runs pdftotext or the parser here (PdfScanJob has its own spec).
RSpec.describe 'Sources PDFs' do
  include ActiveJob::TestHelper

  include_context 'with a Sources data root'

  let(:pdf) { write_data(%(pdfs/242/my "odd" file; touch pwned.pdf), '%PDF') }
  let(:relative) { Sources::FileGuard.new(root: data_root).relative(pdf) }

  def html = response.parsed_body

  it 'lists the PDFs of the season with their TXT, JSON and scan badges' do
    write_data('pdfs/242/a.pdf', '%PDF')
    write_data('pdfs/242/a.txt', 'page')
    write_data('results.new/242/a.json', '{}')
    PdfResults::ScanState.queue!(data_root.join('pdfs/242/a.pdf').to_s)
    get(sources_pdfs_path(season_id: 242))
    row = html.at_css('#sources-pdfs-table tr[data-sources-file="a.pdf"]')
    expect(row.text).to include('TXT', 'JSON', I18n.t('sources.pdfs.scan.badges.queued'))
    expect(row.at_css('a.btn')['href']).to eq(sources_pdf_path(path: 'pdfs/242/a.pdf'))
  end

  describe 'GET /sources/pdfs/show' do
    it 'shows the first TXT page once extracted, and the scan form (a file name with spaces and quotes)' do
      write_data(relative.sub('.pdf', '.txt'), "page one\fpage two")
      get(sources_pdf_path(path: relative))
      expect(response).to have_http_status(:success)
      expect(html.at_css('.sources-txt-preview').text).to eq('page one')
      expect(html.at_css('#frm-sources-pdf-scan input[name="path"]')['value']).to eq(relative)
      expect(html.css('#frm-sources-pdf-scan select[name="ffamily"] option').map(&:text)).to include('1-ficr1')
      expect(html.at_css('#sources-pdf-scan-none')).to be_present
      expect(File).not_to exist(data_root.join('pdfs', '242', 'pwned.pdf'))
    end

    it 'does not extract the text in the request' do
      allow_any_instance_of(Sources::PdfsController).to receive(:system).and_raise('no pdftotext in a request') # rubocop:disable RSpec/AnyInstance
      get(sources_pdf_path(path: relative))
      expect(html.at_css('#sources-pdf-no-txt')).to be_present
    end

    it 'refuses a missing path, a PDF outside pdfs/<season> and one outside the data root' do
      get(sources_pdf_path)
      expect(flash[:warning]).to eq(I18n.t('sources.files.refused.blank'))
      get(sources_pdf_path(path: write_data('results.new/242/x.pdf', '%PDF').to_s))
      expect(flash[:warning]).to eq(I18n.t('sources.files.refused.outside'))
      outside = sources_base_dir.join('x.pdf')
      File.write(outside, '%PDF')
      get(sources_pdf_path(path: outside.to_s))
      expect(flash[:warning]).to eq(I18n.t('sources.files.refused.outside'))
    end
  end

  describe 'POST /sources/pdfs/scan' do
    it 'queues a PdfScanJob on the pipeline worker (priority 10) with the scan options, once' do
      expect do
        post(sources_pdf_scan_path, params: { path: relative, ffamily: '1-ficr1', start_page: '2', end_page: '', debug: '1' })
      end.to have_enqueued_job(PdfScanJob).on_queue('pipeline').with(pdf_path: pdf.to_s, ffamily: '1-ficr1', start_page: 2, debug: true)
      expect(enqueued_jobs.last['priority']).to eq(10)
      expect(PdfResults::ScanState.read(pdf)).to have_attributes(status: 'queued', pending?: true)
      expect(response).to redirect_to(sources_pdf_path(path: relative))
      expect { post(sources_pdf_scan_path, params: { path: relative }) }.not_to have_enqueued_job(PdfScanJob)
      expect(flash[:warning]).to eq(I18n.t('sources.pdfs.scan.already_queued'))
    end

    it 'ignores an unknown format family' do
      expect { post(sources_pdf_scan_path, params: { path: relative, ffamily: '../../x' }) }
        .to have_enqueued_job(PdfScanJob).with(pdf_path: pdf.to_s, debug: false)
    end
  end

  describe 'the extraction (profile engine)' do
    let(:lt4) { write_data("results.new/242/#{File.basename(pdf.to_s, '.pdf')}-lt4.json", '{}') }
    let(:report) do
      { 'pages' => 3, 'events' => 4, 'results' => 50, 'relays' => 1, 'relay_swimmers' => 4, 'profile' => 'fin',
        'coverage' => { 'overall' => 0.99, 'worst_page' => { 'page' => 2, 'ratio' => 0.97 } }, 'flags' => { 'spill' => 2 }, 'errors' => 0, 'warnings' => 2,
        'flagged' => [{ 'page' => 2, 'event' => '50 SL M', 'name' => 'ROSSI Mario', 'code' => 'spill', 'severity' => 'warn', 'message' => 'moved: x' }] }
    end

    def finish(status, **options)
      PdfResults::ScanState.queue!(pdf, {}, engine: 'profile')
      PdfResults::ScanState.finish_extraction!(
        pdf, PdfResults::Extraction::Result.new(status:, message: "#{status} message", lt4_path: nil, profile_id: nil, report: nil, **options)
      )
    end

    it 'queues a PdfExtractJob on the pipeline worker (priority 10), once, and refuses while a scan is pending too' do
      expect { post(sources_pdf_extract_path, params: { path: relative }) }
        .to have_enqueued_job(PdfExtractJob).on_queue('pipeline').with(pdf_path: pdf.to_s, force: false)
      expect(enqueued_jobs.last['priority']).to eq(10)
      expect(PdfResults::ScanState.read(pdf)).to have_attributes(status: 'queued', engine: 'profile', pending?: true)
      expect(response).to redirect_to(sources_pdf_path(path: relative))
      expect { post(sources_pdf_extract_path, params: { path: relative }) }.not_to have_enqueued_job(PdfExtractJob)
      expect(flash[:warning]).to eq(I18n.t('sources.pdfs.extract.already_queued'))
      expect { post(sources_pdf_scan_path, params: { path: relative }) }.not_to have_enqueued_job(PdfScanJob)
    end

    it 'refuses an extraction while a legacy scan is pending' do
      PdfResults::ScanState.queue!(pdf)
      expect { post(sources_pdf_extract_path, params: { path: relative }) }.not_to have_enqueued_job(PdfExtractJob)
      expect(flash[:warning]).to eq(I18n.t('sources.pdfs.extract.already_queued'))
    end

    it 'passes force=1 through' do
      expect { post(sources_pdf_extract_path, params: { path: relative, force: '1' }) }
        .to have_enqueued_job(PdfExtractJob).with(pdf_path: pdf.to_s, force: true)
    end

    it 'passes rebuild=1 through, always forced (extract again with the current profile and rebuild Data-Fix)' do
      expect { post(sources_pdf_extract_path, params: { path: relative, rebuild: '1' }) }
        .to have_enqueued_job(PdfExtractJob).with(pdf_path: pdf.to_s, force: true, rebuild: true)
      expect(response).to redirect_to(sources_pdf_path(path: relative))
    end

    describe 'the layout profile menu (0.20.57)' do
      def menu = html.at_css('#frm-sources-pdf-extract select[name="profile"]')

      it 'offers the automatic choice first, then every shipped profile', :aggregate_failures do
        get(sources_pdf_path(path: relative))
        expect(menu.css('option').pluck('value')).to eq(['', *PdfResults::ProfileRegistry.all.map(&:id)])
        expect(menu.at_css('option').text).to eq(I18n.t('sources.pdfs.extract.profile_auto'))
        expect(menu.at_css('option[selected]')).to be_nil
        expect(html.at_css('#sources-pdf-extract-forced')).to be_nil
      end

      it 'extracts with the chosen profile, remembered on the page and by the next runs that name none', :aggregate_failures do
        expect { post(sources_pdf_extract_path, params: { path: relative, profile: 'niagara' }) }
          .to have_enqueued_job(PdfExtractJob).with(pdf_path: pdf.to_s, force: false, profile: 'niagara')
        result = PdfResults::Extraction::Result.new(status: :ok, message: 'ok', lt4_path: lt4.to_s, profile_id: 'niagara', report:)
        PdfResults::ScanState.finish_extraction!(pdf, result)
        get(sources_pdf_path(path: relative))
        expect(menu.at_css('option[selected]')['value']).to eq('niagara')
        expect(html.at_css('#sources-pdf-extract-forced').text).to include(I18n.t('sources.pdfs.extract.profile_forced'))
        expect { post(sources_pdf_extract_path, params: { path: relative, rebuild: '1' }) }
          .to have_enqueued_job(PdfExtractJob).with(pdf_path: pdf.to_s, force: true, rebuild: true, profile: 'niagara')
      end

      it 'goes back to the automatic choice' do
        PdfResults::ScanState.queue!(pdf, {}, engine: 'profile', forced_profile: 'niagara')
        PdfResults::ScanState.fail!(pdf, 'x')
        expect { post(sources_pdf_extract_path, params: { path: relative, profile: '' }) }
          .to have_enqueued_job(PdfExtractJob).with(pdf_path: pdf.to_s, force: false)
        expect(PdfResults::ScanState.read(pdf).forced_profile).to be_nil
      end

      it 'refuses an unknown profile, queuing nothing' do
        expect { post(sources_pdf_extract_path, params: { path: relative, profile: '../../x' }) }.not_to have_enqueued_job(PdfExtractJob)
        expect(flash[:warning]).to eq(I18n.t('sources.pdfs.extract.unknown_profile', profile: '../../x'))
        expect(PdfResults::ScanState.read(pdf)).to be_nil
      end
    end

    it 'refuses a PDF outside pdfs/<season> and a missing path' do
      expect { post(sources_pdf_extract_path, params: { path: write_data('results.new/242/x.pdf', '%PDF').to_s }) }.not_to have_enqueued_job(PdfExtractJob)
      expect(flash[:warning]).to eq(I18n.t('sources.files.refused.outside'))
      expect { post(sources_pdf_extract_path) }.not_to have_enqueued_job(PdfExtractJob)
    end

    it 'shows the Extract button and the collapsed legacy card on a PDF never extracted' do
      get(sources_pdf_path(path: relative))
      expect(html.at_css('#frm-sources-pdf-extract input[name="path"]')['value']).to eq(relative)
      expect(html.at_css('#btn-sources-pdf-extract')['disabled']).to be_nil
      expect(html.at_css('#sources-pdf-extract-none')).to be_present
      expect(html.at_css('#sources-pdf-legacy.collapse:not(.show)')).to be_present
      expect(html.at_css('#sources-pdf-legacy #frm-sources-pdf-scan')).to be_present
    end

    it 'says when an older version of the extraction wrote the Data-Fix source, and its one button then extracts again (forced)' do
      lt4.write(JSON.generate('_meta' => { 'source' => 'pdf_profile', 'writer_version' => PdfResults::Lt4Writer::WRITER_VERSION - 1 }))
      get(sources_pdf_path(path: relative))
      expect(html.at_css('#sources-pdf-extract-outdated').text).to include(lt4.basename.to_s)
      form = html.at_css('#frm-sources-pdf-extract')
      expect(form.at_css('input[name="force"]')['value']).to eq('1')
      expect(form['data-turbo-confirm']).to eq(I18n.t('sources.pdfs.extract.again_confirm'))
      expect(form.at_css('#btn-sources-pdf-extract').text).to include(I18n.t('sources.pdfs.extract.again'))
      expect { post(sources_pdf_extract_path, params: { path: relative, force: '1' }) }
        .to have_enqueued_job(PdfExtractJob).with(pdf_path: pdf.to_s, force: true)
    end

    it 'shows the notice of an extraction by an older version of its layout profile, with Extract again and rebuild' do
      allow(PdfResults::ProfileRegistry).to receive(:find).and_call_original
      allow(PdfResults::ProfileRegistry).to receive(:find).with('fin').and_return(instance_double(PdfResults::Profile, id: 'fin', version: 3))
      lt4.write(JSON.generate('_meta' => { 'source' => 'pdf_profile', 'writer_version' => PdfResults::Lt4Writer::WRITER_VERSION,
                                           'profile' => 'fin', 'profile_version' => 2 }))
      get(sources_pdf_path(path: relative))
      notice = html.at_css('#sources-pdf-profile-outdated')
      expect(notice.text).to include(I18n.t('data_fix.pdf_profile_outdated.title', profile: 'fin', from: 2, to: 3))
      expect(notice.at_css('input[name="rebuild"]')['value']).to eq('1')
    end

    it 'extracts again, forced and confirmed, over a source the extraction wrote (0.20.57: a profile chosen in the menu applies at once)', :aggregate_failures do
      lt4.write(JSON.generate('_meta' => { 'source' => 'pdf_profile', 'writer_version' => PdfResults::Lt4Writer::WRITER_VERSION }))
      get(sources_pdf_path(path: relative))
      form = html.at_css('#frm-sources-pdf-extract')
      expect(html.at_css('#sources-pdf-extract-outdated')).to be_nil
      expect(form.at_css('input[name="force"]')['value']).to eq('1')
      expect(form['data-turbo-confirm']).to eq(I18n.t('sources.pdfs.extract.again_confirm'))
      expect(form.at_css('#btn-sources-pdf-extract').text).to include(I18n.t('sources.pdfs.extract.again'))
    end

    it 'keeps the plain Extract button for a crawled source and an unreadable one' do
      lt4.write(JSON.generate('_meta' => { 'source' => 'crawler' }))
      get(sources_pdf_path(path: relative))
      expect(html.at_css('#sources-pdf-extract-outdated')).to be_nil
      expect(html.at_css('#frm-sources-pdf-extract input[name="force"]')).to be_nil
      lt4.write('{ not json')
      get(sources_pdf_path(path: relative))
      expect(response).to have_http_status(:success)
      expect(html.at_css('#sources-pdf-extract-outdated')).to be_nil
    end

    it 'renders the report card of an ok extraction (counts, flags, Open in Data-Fix, Extract again)' do
      finish(:ok, lt4_path: lt4.to_s, profile_id: 'fin', report:)
      get(sources_pdf_path(path: relative))
      expect(html.at_css('#sources-pdf-extract-counts').text).to include('50')
      expect(html.at_css('#sources-pdf-extract-flagged').text).to include('ROSSI Mario', 'moved: x')
      expect(html.at_css('#btn-sources-pdf-extract-data-fix')['href']).to include('/data_fix/review_sessions', 'phase_v2=1')
      expect(html.at_css('#frm-sources-pdf-extract-again input[name="force"]')['value']).to eq('1')
      expect(html.at_css('#sources-pdf-scan-none')).to be_present # (the legacy card shows no scan)
    end

    it 'renders the exists outcome with Open in Data-Fix and Extract again' do
      finish(:exists, lt4_path: lt4.to_s)
      get(sources_pdf_extract_result_path(path: relative))
      expect(html.at_css('turbo-frame#sources-pdf-extract')).to be_present
      expect(html.at_css('#sources-pdf-extract-exists')).to be_present
      expect(html.at_css('#btn-sources-pdf-extract-data-fix')).to be_present
      expect(html.at_css('#btn-sources-pdf-extract-again')).to be_present
    end

    it 'renders no_profile and failed outcomes' do
      finish(:no_profile)
      get(sources_pdf_path(path: relative))
      expect(html.at_css('#sources-pdf-extract-no-profile').text).to include(I18n.t('sources.pdfs.extract.no_profile'))
      expect(html.at_css('#btn-sources-pdf-extract-data-fix')).to be_nil
      finish(:failed)
      get(sources_pdf_path(path: relative))
      expect(html.at_css('#sources-pdf-extract-error').text).to include('failed message')
    end

    it 'keeps the busy marker and disables both buttons while the extraction is pending' do
      PdfResults::ScanState.queue!(pdf, {}, engine: 'profile')
      get(sources_pdf_path(path: relative))
      expect(html.at_css('#sources-pdf-extract-result [data-live-busy="true"]')).to be_present
      expect(html.at_css('#btn-sources-pdf-extract')['disabled']).to be_present
      expect(html.at_css('#btn-sources-pdf-scan')['disabled']).to be_present
      expect(html.at_css('turbo-frame#sources-pdf-extract')['src']).to eq(sources_pdf_extract_result_path(path: relative))
    end

    it 'lists an LT4 badge, and "needs a profile" after a no_profile extraction' do
      write_data('pdfs/242/a.pdf', '%PDF')
      write_data('pdfs/242/b.pdf', '%PDF')
      write_data('results.new/242/a-lt4.json', '{}')
      finish_for = lambda do |name, status|
        path = data_root.join('pdfs/242', name)
        PdfResults::ScanState.queue!(path, {}, engine: 'profile')
        PdfResults::ScanState.finish_extraction!(path, PdfResults::Extraction::Result.new(status:, message: 'm', lt4_path: nil, profile_id: nil, report: nil))
      end
      finish_for.call('a.pdf', :ok)
      finish_for.call('b.pdf', :no_profile)
      get(sources_pdfs_path(season_id: 242))
      expect(html.at_css('#sources-pdfs-table tr[data-sources-file="a.pdf"]').text).to include('LT4')
      expect(html.at_css('#sources-pdfs-table tr[data-sources-file="b.pdf"]').text).to include(I18n.t('sources.pdfs.extract.badges.no_profile'))
    end
  end

  describe 'GET /sources/pdfs/scan_result (the frame reloaded while the scan runs)' do
    it 'renders the stored outcome: format table, Data-Fix button and the log' do
      write_data(relative.sub('.pdf', '.log'), "\e[1;32mscan log\e[0m")
      result = PdfResults::ScanRunner::Result.new(
        checked_formats: { '3-finlazio' => { valid: true, last_check: 1, valid_at: [[0, 1]] }, '1-ficr1' => { valid: false, last_check: 0, valid_at: [] } },
        page_count: 2, last_index: 2, result_format_type: '3-finlazio', last_valid_scan: { '3-finlazio' => { 'header' => true } },
        json_path: data_root.join('results.new/242/x.json').to_s, log_path: data_root.join(relative.sub('.pdf', '.log')).to_s,
        txt_path: nil, season_id: 242
      )
      PdfResults::ScanState.finish!(pdf, result)
      get(sources_pdf_scan_result_path(path: relative))
      expect(html.at_css('turbo-frame#sources-pdf-scan')).to be_present
      expect(html.at_css('#sources-pdf-scan-summary').text).to include(I18n.t('sources.pdfs.scan.full_parse', family: '3-finlazio', count: 2))
      expect(html.css('#sources-pdf-scan-formats tbody tr td.fw-semibold').map(&:text)).to eq(%w[3-finlazio 1-ficr1])
      expect(html.at_css('#btn-sources-pdf-data-fix')['href']).to include('/data_fix/review_sessions', 'phase_v2=1')
      expect(html.at_css('.sources-scan-log span.term-fg32')).to be_present
      expect(html.at_css('[data-live-busy="false"]')).to be_present
    end

    it 'says where no format matched, and keeps the busy marker while pending' do
      PdfResults::ScanState.finish!(pdf, PdfResults::ScanRunner::Result.new(checked_formats: {}, page_count: 12, last_index: 2, result_format_type: nil,
                                                                            last_valid_scan: {}, json_path: nil, log_path: nil, txt_path: nil, season_id: 242))
      get(sources_pdf_scan_result_path(path: relative))
      expect(html.at_css('#sources-pdf-scan-summary').text).to include(I18n.t('sources.pdfs.scan.no_match', page: 3, count: 12))
      expect(html.at_css('#btn-sources-pdf-data-fix')).to be_nil
      PdfResults::ScanState.queue!(pdf)
      get(sources_pdf_scan_result_path(path: relative))
      expect(html.at_css('[data-live-busy="true"]')).to be_present
    end
  end
end

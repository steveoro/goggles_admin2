# frozen_string_literal: true

require 'rails_helper'

# The layout profile review of a PDF no profile matches. No pdftotext (WordSource returns TSV fixture pages), no LLM
# (the job is only enqueued), and the profiles are saved into a temporary folder (the registry folder is stubbed).
RSpec.describe 'Sources PDF profiles' do
  include ActiveJob::TestHelper
  include PdfTsvFixtures

  include_context 'with a Sources data root'

  let(:pdf) { write_data('pdfs/262/2026-11-15-De_Akker-res.pdf', '%PDF') }
  let(:relative) { 'pdfs/262/2026-11-15-De_Akker-res.pdf' }
  let(:words) { tsv_pages('deakker_p1') }
  let(:draft) { PdfResults::ProfileDraft.call(words, id: 'de_akker') }
  let(:yaml) { PdfResults::ProfileStore::Emitter.call(draft.profile) }
  let(:profiles_dir) { sources_base_dir.join('profiles') }

  def html = response.parsed_body

  def finish_draft!
    PdfResults::ProfileDraftState.queue!(pdf, engine: 'none', id: 'de_akker')
    PdfResults::ProfileDraftState.finish!(pdf, PdfResults::ProfileDraftRun.call(pdf_path: pdf, id: 'de_akker', engine: 'none', words:))
  end

  before(:each) do
    pdf
    allow(PdfResults::Geometry::WordSource).to receive(:call).and_return(words)
  end

  describe 'POST /sources/pdfs/profile/draft' do
    it 'queues one PdfProfileDraftJob per PDF with the engine chosen (an LLM one on the background worker)' do
      expect { post(sources_pdf_profile_draft_path, params: { path: relative, engine: 'devin' }) }
        .to have_enqueued_job(PdfProfileDraftJob).on_queue('background').with(pdf_path: pdf.to_s, engine: 'devin', id: 'de_akker')
      expect(enqueued_jobs.last['priority']).to eq(10)
      expect(PdfResults::ProfileDraftState.read(pdf)).to have_attributes(queued?: true, engine: 'devin', id: 'de_akker')
      expect(response).to redirect_to(sources_pdf_profile_path(path: relative))
      expect { post(sources_pdf_profile_draft_path, params: { path: relative, engine: 'devin' }) }.not_to have_enqueued_job(PdfProfileDraftJob)
      expect(flash[:warning]).to eq(I18n.t('sources.pdf_profiles.draft.already_queued'))
    end

    it 'falls back to the deterministic draft (pipeline worker) for an unknown engine' do
      expect { post(sources_pdf_profile_draft_path, params: { path: relative, engine: 'gpt' }) }
        .to have_enqueued_job(PdfProfileDraftJob).on_queue('pipeline').with(hash_including(engine: 'none'))
    end

    it 'refuses a path outside pdfs/<season>' do
      write_data('results.new/262/x.pdf', '%PDF')
      expect { post(sources_pdf_profile_draft_path, params: { path: 'results.new/262/x.pdf' }) }.not_to have_enqueued_job
      expect(flash[:warning]).to eq(I18n.t('sources.files.refused.outside'))
    end
  end

  describe 'GET /sources/pdfs/profile' do
    it 'offers the draft form when the PDF was never drafted' do
      allow(PdfManifests::DevinClient).to receive(:installed?).and_return(true)
      allow(PdfManifests::OllamaClient).to receive(:installed?).and_return(false)
      get(sources_pdf_profile_path(path: relative))
      expect(response).to have_http_status(:success)
      expect(html.at_css('#sources-pdf-profile-none')).to be_present
      expect(html.at_css('#frm-sources-pdf-profile-draft input[name="path"]')['value']).to eq(relative)
      expect(html.at_css('#sel-sources-pdf-profile-engine option[value="ollama"]')['disabled']).to eq('disabled')
      expect(html.at_css('#sources-pdf-profile-empty')).to be_present
      expect(html.at_css('.breadcrumb')&.text.to_s).to include(I18n.t('sources.pdf_profiles.nav'))
    end

    it 'reloads the status frame while the draft is pending' do
      PdfResults::ProfileDraftState.queue!(pdf, engine: 'devin', id: 'de_akker')
      get(sources_pdf_profile_path(path: relative))
      frame = html.at_css('turbo-frame#sources-pdf-profile-status')
      expect(frame['src']).to eq(sources_pdf_profile_status_path(path: relative, reload: 1))
      expect(html.at_css('[data-controller="live-frames"]')).to be_present
      expect(html.at_css('#btn-sources-pdf-profile-draft')['disabled']).to eq('disabled')
    end

    it 'shows the proposal in the editor with its trial and the first records read' do
      finish_draft!
      get(sources_pdf_profile_path(path: relative))
      expect(html.at_css('#txt-sources-pdf-profile-yaml').text).to include('id: de_akker')
      expect(html.at_css('#txt-sources-pdf-profile-id')['value']).to eq('de_akker')
      expect(html.at_css('#sources-pdf-profile-winner').text).to include(I18n.t('sources.pdf_profiles.status.winner_draft', score: '').strip.first(20))
      expect(html.at_css('#sources-pdf-profile-trial')).to be_present
      expect(html.css('#sources-pdf-profile-preview tbody tr')).not_to be_empty
      expect(html.at_css('turbo-frame#sources-pdf-profile-status')['src']).to be_nil
    end
  end

  describe 'GET /sources/pdfs/profile/status' do
    it 'refreshes the whole page once the draft opened as pending is done' do
      finish_draft!
      get(sources_pdf_profile_status_path(path: relative, reload: 1))
      expect(html.at_css('turbo-frame#sources-pdf-profile-status turbo-stream[action="refresh"]')).to be_present
      get(sources_pdf_profile_status_path(path: relative))
      expect(html.at_css('turbo-stream')).to be_nil
    end
  end

  describe 'POST /sources/pdfs/profile/try' do
    it 'runs the trial of the edited profile in the editor frame, writing nothing' do
      post(sources_pdf_profile_try_path, params: { path: relative, id: 'go_swim', yaml: })
      expect(response).to have_http_status(:success)
      expect(html.at_css('#sources-pdf-profile-trial .card-header').text).to include(I18n.t('sources.pdf_profiles.trial.title_tried'))
      expect(html.at_css('#txt-sources-pdf-profile-id')['value']).to eq('go_swim')
      expect(profiles_dir).not_to exist
    end

    it 'shows the validator error of an invalid profile with its key path' do
      post(sources_pdf_profile_try_path, params: { path: relative, yaml: yaml.sub('record:', "colour: red\nrecord:") })
      expect(response).to have_http_status(:unprocessable_content)
      expect(html.at_css('#sources-pdf-profile-invalid').text).to include('colour')
      post(sources_pdf_profile_try_path, params: { path: relative, yaml: "- not\n- a mapping\n" })
      expect(html.at_css('#sources-pdf-profile-invalid').text).to include('not a YAML mapping')
    end
  end

  describe 'POST /sources/pdfs/profile/save' do
    before(:each) { stub_const('PdfResults::ProfileRegistry::DIRECTORY', profiles_dir.to_s) }

    after(:each) { PdfResults::ProfileRegistry.reload! }

    it 'saves the profile under the id of the field, then offers the extraction of the PDF' do
      post(sources_pdf_profile_save_path, params: { path: relative, id: 'go_swim', yaml: })
      expect(response).to redirect_to(sources_pdf_profile_path(path: relative, saved: 'go_swim'))
      expect(flash[:notice]).to eq(I18n.t('sources.pdf_profiles.save.saved', id: 'go_swim', file: 'go_swim.yml'))
      expect(PdfResults::Profile.load(profiles_dir.join('go_swim.yml')).id).to eq('go_swim')
      expect(PdfResults::ProfileRegistry.find('go_swim')).to be_present
      follow_redirect!
      expect(html.at_css('#sources-pdf-profile-saved')).to be_present
      expect(html.at_css('#frm-sources-pdf-profile-extract')['action']).to eq(sources_pdf_extract_path)
      # (0.20.57: back to the automatic choice, whatever profile was forced on the PDF before)
      expect(html.at_css('#frm-sources-pdf-profile-extract input[name="profile"]')['value']).to eq('')
      expect(html.at_css('#txt-sources-pdf-profile-yaml').text).to start_with('# ')
    end

    it 'refuses an existing id unless replaced with a higher version, offering the replace box' do
      post(sources_pdf_profile_save_path, params: { path: relative, id: 'go_swim', yaml: })
      post(sources_pdf_profile_save_path, params: { path: relative, id: 'go_swim', yaml: })
      expect(response).to have_http_status(:unprocessable_content)
      expect(html.at_css('#sources-pdf-profile-save-error').text).to include('exists already')
      expect(html.at_css('#chk-sources-pdf-profile-overwrite')).to be_present
      post(sources_pdf_profile_save_path, params: { path: relative, id: 'go_swim', overwrite: '1', yaml: yaml.sub('version: 1', 'version: 2') })
      expect(response).to redirect_to(sources_pdf_profile_path(path: relative, saved: 'go_swim'))
      expect(YAML.safe_load_file(profiles_dir.join('go_swim.yml'))['version']).to eq(2)
    end

    it 'refuses an invalid profile and a bad id' do
      post(sources_pdf_profile_save_path, params: { path: relative, yaml: yaml.sub('record:', "colour: red\nrecord:") })
      expect(html.at_css('#sources-pdf-profile-save-error').text).to include('colour')
      post(sources_pdf_profile_save_path, params: { path: relative, id: 'Bad-Id', yaml: })
      expect(response).to have_http_status(:unprocessable_content)
      expect(profiles_dir.glob('*.yml')).to be_empty
    end
  end
end

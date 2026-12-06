# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Sources::PdfExtractionReportComponent, type: :component do
  around(:each) { |example| I18n.with_locale(:en) { example.run } }

  let(:lt4) { Pathname.new(Dir.mktmpdir('pdf-extract-component-')).join('x-lt4.json') }
  let(:report) do
    {
      'pages' => 12, 'events' => 33, 'results' => 545, 'relays' => 28, 'relay_swimmers' => 112,
      'coverage' => { 'overall' => 0.9876, 'worst_page' => { 'page' => 7, 'ratio' => 0.9312 } },
      'flags' => { 'spill' => 3, 'ungrounded' => 5, 'weird_new_code' => 1 }, 'errors' => 5, 'warnings' => 4, 'ok' => false,
      'flagged' => [{ 'page' => 3, 'event' => '50 SL M', 'name' => 'ROSSI Mario', 'code' => 'ungrounded', 'severity' => 'error',
                      'message' => 'timing not on the page' }]
    }
  end

  after(:each) { FileUtils.rm_rf(lt4.dirname) }

  def state(**payload)
    PdfResults::ScanState.new({ 'engine' => 'profile', 'status' => 'done', 'finished_at' => Time.current.iso8601 }.merge(payload.stringify_keys))
  end

  def render_state(state) = render_inline(described_class.new(state:, relative: 'pdfs/262/x.pdf'))

  it 'says "never extracted" without a state' do
    render_state(nil)
    expect(page).to have_css('#sources-pdf-extract-none')
    expect(page).to have_no_css('#frm-sources-pdf-extract-again')
  end

  it 'shows the busy marker while queued or running' do
    render_state(state(status: 'running', started_at: Time.current.iso8601))
    expect(page).to have_css('[data-live-busy="true"]')
    expect(page).to have_css('#sources-pdf-extract-pending')
  end

  # P11b: an extraction queued by the automatic result-PDF extraction.
  it 'marks an automatic extraction with an "automatic" badge next to the outcome, whatever the outcome' do
    render_state(state(outcome: 'no_profile', origin: 'auto'))
    expect(page).to have_css('.card-header #sources-pdf-extract-status + #sources-pdf-extract-origin.badge', text: 'automatic')
    expect(page.find_by_id('sources-pdf-extract-origin')['title']).to eq(I18n.t('sources.pdfs.extract.automatic_title'))
    render_state(state(status: 'running', started_at: Time.current.iso8601, origin: 'auto'))
    expect(page).to have_css('#sources-pdf-extract-origin', text: 'automatic')
  end

  it 'shows no origin badge for an operator extraction, nor without a state' do
    render_state(state(outcome: 'no_profile'))
    expect(page).to have_no_css('#sources-pdf-extract-origin')
    render_state(nil)
    expect(page).to have_no_css('#sources-pdf-extract-origin')
  end

  it 'says "automatica" in Italian' do
    I18n.with_locale(:it) { render_state(state(outcome: 'no_profile', origin: 'auto')) }
    expect(page).to have_css('#sources-pdf-extract-origin', text: 'automatica')
  end

  it 'shows the error of a failed extraction' do
    render_state(state(status: 'failed', outcome: 'failed', error: 'PDF refused'))
    expect(page).to have_css('#sources-pdf-extract-error', text: 'PDF refused')
    expect(page).to have_no_css('#btn-sources-pdf-extract-data-fix')
  end

  it 'explains a missing profile and offers no Data-Fix link' do
    render_state(state(outcome: 'no_profile'))
    expect(page).to have_css('#sources-pdf-extract-no-profile', text: I18n.t('sources.pdfs.extract.no_profile'))
    expect(page).to have_no_css('#btn-sources-pdf-extract-data-fix')
    expect(page).to have_no_css('#btn-sources-pdf-extract-again')
  end

  it 'offers the draft of a layout profile with no profile, and the review page once a draft exists' do
    render_state(state(outcome: 'no_profile'))
    expect(page).to have_css('#frm-sources-pdf-profile-draft[action="/sources/pdfs/profile/draft"] input[name="path"][value="pdfs/262/x.pdf"]', visible: :all)
    expect(page).to have_button(I18n.t('sources.pdf_profiles.draft.submit'))
    expect(page).to have_no_css('#btn-sources-pdf-profile-review')
    draft = PdfResults::ProfileDraftState.new({ 'status' => 'done', 'engine' => 'none' })
    render_inline(described_class.new(state: state(outcome: 'no_profile'), relative: 'pdfs/262/x.pdf', draft:))
    expect(page).to have_link(I18n.t('sources.pdf_profiles.nav'), href: '/sources/pdfs/profile?path=pdfs%2F262%2Fx.pdf')
    expect(page).to have_button(I18n.t('sources.pdf_profiles.draft.again'))
  end

  context 'with an ok extraction' do
    before(:each) do
      File.write(lt4, '{}')
      render_state(state(outcome: 'ok', profile: 'fin', lt4_path: lt4.to_s, report:, message: 'extracted'))
    end

    it 'renders the counts and the word coverage' do
      expect(page).to have_css('#sources-pdf-extract-summary', text: 'fin')
      expect(page).to have_css('#sources-pdf-extract-counts', text: /Results\s*545/)
      expect(page).to have_css('#sources-pdf-extract-counts', text: /Relay swimmers\s*112/)
      expect(page).to have_css('#sources-pdf-extract-coverage', text: '98.8%')
      expect(page).to have_css('#sources-pdf-extract-worst-page', text: 'page 7 (93.1%)')
      expect(page).to have_css('#sources-pdf-extract-verdict', text: '5 errors')
    end

    it 'renders the flag counts with readable labels (an unknown code is humanized) and the flagged rows' do
      expect(page).to have_css('#sources-pdf-extract-flags li', text: /5\s+#{Regexp.escape(I18n.t('sources.pdfs.extract.flags.ungrounded'))}/)
      expect(page).to have_css('#sources-pdf-extract-flags li', text: 'Weird new code')
      row = page.find_by_id('sources-pdf-extract-flagged').find('tbody tr')
      expect(row.text).to include('3', '50 SL M', 'ROSSI Mario', 'timing not on the page')
    end

    it 'links Open in Data-Fix and offers the confirmed forced Extract again' do
      expect(page.find_by_id('btn-sources-pdf-extract-data-fix')[:href]).to include('/data_fix/review_sessions', 'phase_v2=1', CGI.escape(lt4.to_s))
      form = page.find_by_id('frm-sources-pdf-extract-again')
      expect(form['data-turbo-confirm']).to eq(I18n.t('sources.pdfs.extract.again_confirm'))
      expect(form).to have_field('force', type: :hidden, with: '1')
      expect(form).to have_field('path', type: :hidden, with: 'pdfs/262/x.pdf')
    end
  end

  it 'for an existing LT4 says so, with Open in Data-Fix and Extract again (no counts)' do
    File.write(lt4, '{}')
    render_state(state(outcome: 'exists', lt4_path: lt4.to_s))
    expect(page).to have_css('#sources-pdf-extract-exists', text: 'x-lt4.json')
    expect(page).to have_css('#btn-sources-pdf-extract-data-fix')
    expect(page).to have_css('#btn-sources-pdf-extract-again')
    expect(page).to have_no_css('#sources-pdf-extract-counts')
  end

  it 'offers no Data-Fix link when the LT4 file is gone' do
    render_state(state(outcome: 'exists', lt4_path: lt4.to_s))
    expect(page).to have_no_css('#btn-sources-pdf-extract-data-fix')
  end
end

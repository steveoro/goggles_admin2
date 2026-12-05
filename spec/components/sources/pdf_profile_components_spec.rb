# frozen_string_literal: true

require 'rails_helper'

# The draft form and the trial card of the layout profile review.
RSpec.describe 'Sources PDF profile components', type: :component do # rubocop:disable RSpec/DescribeClass
  around(:each) { |example| I18n.with_locale(:en) { example.run } }

  describe Sources::PdfProfileDraftFormComponent do
    it 'lists the engines, disabling those not installed, with the default engine selected when installed' do
      allow(PdfManifests::ClientFactory).to receive(:default_engine).and_return('devin')
      render_inline(described_class.new(relative: 'pdfs/262/x.pdf', installed: { 'devin' => true, 'ollama' => false }))
      expect(page).to have_select('engine', selected: I18n.t('sources.pdf_profiles.draft.engines.devin'))
      expect(page).to have_css('option[value="ollama"][disabled]', text: 'not installed')
      expect(page).to have_css('option[value="none"]:not([disabled])')
      expect(page).to have_button(I18n.t('sources.pdf_profiles.draft.submit'), disabled: false)
    end

    it 'falls back to no engine when the default one is not installed, and disables the button while busy' do
      allow(PdfManifests::ClientFactory).to receive(:default_engine).and_return('ollama')
      render_inline(described_class.new(relative: 'pdfs/262/x.pdf', busy: true, again: true, installed: { 'devin' => false, 'ollama' => false }))
      expect(page).to have_select('engine', selected: I18n.t('sources.pdf_profiles.draft.engines.none'))
      expect(page).to have_button(I18n.t('sources.pdf_profiles.draft.again'), disabled: true)
    end
  end

  describe Sources::PdfProfileTrialComponent do
    let(:trial) do
      {
        'valid' => true, 'score' => 84.3, 'pages' => 183, 'detected_pages' => 183, 'anchors' => 655, 'records' => 655, 'rank_lines' => 655,
        'events' => 1, 'results' => 655, 'relays' => 0, 'coverage' => { 'overall' => 0.8429, 'worst_page' => { 'page' => 56, 'ratio' => 0.5849 } },
        'flags' => { 'unknown_line' => 193, 'rank_order' => 473 }, 'errors' => 181, 'warnings' => 1432,
        'unknown_lines' => [{ 'page' => 1, 'text' => '. 50 STILE LIBERO MASTER 80 FEMMINILE' }],
        'preview' => [{ 'page' => 1, 'event' => '?', 'rank' => '1', 'name' => 'DE ANGELIS MARILENA', 'year' => '1945', 'team' => 'SO.GE.SE',
                        'timing' => "00'57\"63", 'laps' => 0, 'swimmers' => 0 }]
      }
    end

    it 'summarises a valid trial: score, pages, records, coverage, flags, unknown lines and the first records' do
      render_inline(described_class.new(trial:))
      expect(page).to have_css('#sources-pdf-profile-score.text-bg-warning', text: 'score 84.3')
      expect(page).to have_text('183 of 183')
      expect(page).to have_text('655 records, 655 anchors, 655 rank-like lines')
      expect(page).to have_css('#sources-pdf-profile-coverage', text: '84.3%')
      expect(page).to have_css('#sources-pdf-profile-flags li', count: 2)
      expect(page).to have_css('#sources-pdf-profile-unknown li', text: '. 50 STILE LIBERO')
      expect(page).to have_css('#sources-pdf-profile-preview tbody tr', count: 1, text: 'DE ANGELIS MARILENA')
    end

    it 'shows the error of an invalid profile, and nothing without a trial' do
      render_inline(described_class.new(trial: { 'valid' => false, 'error' => "'colour' is not a profile key" }, tried: true))
      expect(page).to have_css('#sources-pdf-profile-invalid', text: "'colour' is not a profile key")
      expect(page).to have_text(I18n.t('sources.pdf_profiles.trial.title_tried'))
      expect(render_inline(described_class.new(trial: nil)).to_html).to be_blank
    end
  end
end

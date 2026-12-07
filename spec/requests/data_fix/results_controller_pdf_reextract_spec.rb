# frozen_string_literal: true

require 'rails_helper'

# 0.20.4: Step 5 of a source extracted from its result PDF by an older version of the extraction shows, below the
# stepper, the button that extracts the PDF again (DataFix::PdfReextractComponent), when the Phase 5 verdict reports
# 'preflight_pdf_extraction_outdated'. (The verdict is the real one, with that issue added: building a staged source
# whose preflight reports it is the job of the preflight and verdict specs.)
RSpec.describe DataFix::ResultsController do
  include AdminSignInHelpers

  let(:admin_user) { prepare_admin_user }
  let(:data_root) { Pathname.new(Dir.mktmpdir('step5-reextract-')).realpath }
  let(:source_path) { data_root.join('results.new/262/2026-11-01-Memorial-res-lt4.json').to_s }
  let(:outdated_issue) { { 'code' => 'preflight_pdf_extraction_outdated', 'level' => 'blocked', 'count' => 1 } }

  before(:each) do
    sign_in_admin(admin_user)
    allow(SeasonBoard::DiskIndex).to receive(:default_data_dir).and_return(data_root)
    season = GogglesDb::Season.first || FactoryBot.create(:season)
    FileUtils.mkdir_p(File.dirname(source_path))
    File.write(source_path, JSON.generate('layoutType' => 4, 'events' => [], '_meta' => { 'source' => 'pdf_profile' }))
    File.write(source_path.sub('.json', '-phase1.json'), JSON.generate('data' => { 'id' => 4242, 'season_id' => season.id }))
    File.write(source_path.sub('.json', '-phase5.json'), JSON.generate('name' => 'phase5', 'source_file' => File.basename(source_path), 'programs' => []))
    FileUtils.mkdir_p(data_root.join('pdfs/262'))
    File.write(data_root.join('pdfs/262/2026-11-01-Memorial-res.pdf'), '%PDF')
  end

  after(:each) { FileUtils.rm_rf(data_root) }

  # The real summary, with +issues+ added to the Phase 5 verdict.
  def add_phase5_issues(*issues)
    allow_any_instance_of(DataFix::Pipeline).to receive(:summary).and_wrap_original do |original, **options| # rubocop:disable RSpec/AnyInstance
      summary = original.call(**options)
      phase5 = summary[5]
      summary.with(verdicts: summary.verdicts.merge(5 => phase5.with(issues: phase5.issues + issues)))
    end
  end

  def page_body = response.parsed_body

  it 'shows the Extract the PDF again button below the stepper when the Phase 5 verdict reports the outdated extraction' do
    add_phase5_issues(outdated_issue)
    get review_results_path(file_path: source_path, phase5_v2: 1)

    expect(response).to have_http_status(:success)
    notice = page_body.at_css('#data-fix-step5-pdf-reextract')
    expect(notice).to be_present
    form = notice.at_css("form[action='#{sources_pdf_extract_path}']")
    expect(form.at_css('input[name="path"]')['value']).to eq('pdfs/262/2026-11-01-Memorial-res.pdf')
    expect(form.at_css('input[name="force"]')['value']).to eq('1')
  end

  it 'shows nothing without that issue' do
    add_phase5_issues
    get review_results_path(file_path: source_path, phase5_v2: 1)

    expect(response).to have_http_status(:success)
    expect(page_body.at_css('#data-fix-step5-pdf-reextract')).to be_nil
  end
end

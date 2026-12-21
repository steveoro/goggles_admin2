# frozen_string_literal: true

require 'rails_helper'

# 0.20.43: Step 5 of a source in the folder of a FINA or LEN season keeps the printed ranks (official places of every
# nation, only the Italian swimmers imported) and says so at the top of the page.
RSpec.describe DataFix::ResultsController do
  include AdminSignInHelpers

  let(:temp_dir) { Dir.mktmpdir }
  let(:program_key) { '1-100SL-M25-M' }

  before(:each) { sign_in_admin(prepare_admin_user) }

  after(:each) { FileUtils.rm_rf(temp_dir) }

  # The source and its Phase 1 / Phase 5 files in the folder of +season+; ranks staged out of step with the times.
  def prepare_source(season, staged: true)
    source_path = File.join(temp_dir, season.id.to_s, 'ranks_source.json')
    FileUtils.mkdir_p(File.dirname(source_path))
    File.write(source_path, JSON.generate('layoutType' => 4, 'events' => []))
    File.write(source_path.sub('.json', '-phase1.json'), JSON.generate('data' => { 'id' => 4242, 'season_id' => season.id }))
    File.write(source_path.sub('.json', '-phase5.json'), JSON.generate('name' => 'phase5', 'source_file' => File.basename(source_path), 'programs' => [
                                                                         { 'session_order' => 1, 'event_key' => '100SL', 'event_code' => '100SL',
                                                                           'category_code' => 'M25', 'gender_code' => 'M', 'relay' => false,
                                                                           'result_count' => 2 }
                                                                       ]))
    (staged ? [[57, 4], [58, 9]] : []).each_with_index do |(seconds, rank), index|
      GogglesDb::DataImportMeetingIndividualResult.create!(import_key: "#{program_key}/#{FFaker::NameIT.last_name.upcase}#{index}",
                                                           phase_file_path: source_path, meeting_program_key: program_key,
                                                           minutes: 0, seconds:, hundredths: 0, rank:)
    end
    source_path
  end

  def season_of(code) = FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code:))

  it 'says the ranks of a FINA source are kept as printed', :aggregate_failures do
    get review_results_path(file_path: prepare_source(season_of('MASFINA')), phase5_v2: 1, filter_issues: 0)
    expect(response).to be_successful
    alert = response.parsed_body.at_css('#international-ranks-alert')
    expect(alert.text.squish).to include(I18n.t('data_fix.ranks.international_title', federation: 'FINA'),
                                         I18n.t('data_fix.ranks.international_count', count: 1))
    ranks = GogglesDb::DataImportMeetingIndividualResult.where(meeting_program_key: program_key).order(:seconds).pluck(:rank)
    expect(ranks).to eq([4, 9])
  end

  # (0.20.44) no ranks at all
  it 'shows no such alert for a result-free FINA source' do
    get review_results_path(file_path: prepare_source(season_of('MASFINA'), staged: false), phase5_v2: 1, filter_issues: 0)
    expect(response).to be_successful
    expect(response.parsed_body.at_css('#international-ranks-alert')).to be_nil
  end

  it 'shows no such alert for a FIN source, whose ranks are recomputed from the times', :aggregate_failures do
    get review_results_path(file_path: prepare_source(season_of('MASFIN')), phase5_v2: 1, filter_issues: 0)
    expect(response.parsed_body.at_css('#international-ranks-alert')).to be_nil
    ranks = GogglesDb::DataImportMeetingIndividualResult.where(meeting_program_key: program_key).order(:seconds).pluck(:rank)
    expect(ranks).to eq([1, 2])
    expect(response.parsed_body.at_css('[data-rank-note="recomputed"]')).to be_present
  end
end

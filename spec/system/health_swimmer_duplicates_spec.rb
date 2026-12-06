# frozen_string_literal: true

require 'rails_helper'

# Possible swimmer duplicates (0.10.112): on the season page, a pair row shows its verdict chip; opening "Compare badges"
# loads the side-by-side table in a full-width row below it (lazy Turbo frame, expand_row_controller.js), the finding page
# shows the same table in its card, and the "select all" box of the bulk form checks every row of the page
# (indeterminate when only some are).
RSpec.describe 'Data health: possible swimmer duplicates' do
  let(:admin_user) { prepare_admin_user }
  let(:season) { closed_health_season }
  let(:team) { FactoryBot.create(:team, editable_name: 'ZZ Alpha Aquatics') }
  let(:swimmers) do
    [1970, 1971, 1972].map do |year|
      FactoryBot.create(:swimmer, last_name: 'ZZPLUTARCO', first_name: 'ANSELMO', complete_name: 'ZZPLUTARCO ANSELMO',
                                  year_of_birth: year, gender_type: GogglesDb::GenderType.male)
    end
  end
  let(:findings) do
    [swimmers.first(2), swimmers.last(2)].map do |pair|
      ids = pair.map(&:id)
      FactoryBot.create(:ops_health_finding, season_id: season.id, check_key: Health::SwimmerPairComparison::CHECK_KEY, group_key: 'people',
                                             severity: 'warning', subject_type: 'swimmers', subject_id: ids.first, subject_ids: ids.join(','),
                                             payload: { 'verdict' => 'same_person', 'rake' => { 'src' => ids.last, 'dest' => ids.first },
                                                        'title_args' => { 'name1' => 'ZZPLUTARCO ANSELMO', 'year1' => pair.first.year_of_birth,
                                                                          'name2' => 'ZZPLUTARCO ANSELMO', 'year2' => pair.last.year_of_birth } })
    end
  end
  let(:section) { "##{Health::SectionComponent.dom_id_for(Health::SwimmerPairComparison::CHECK_KEY)}" }

  before(:each) do
    allow(APIProxy).to receive(:call).and_raise('no API call expected')
    FactoryBot.create(:meeting, season:)
    affiliation = FactoryBot.create(:team_affiliation, season:, team:)
    category = FactoryBot.create(:category_type, season:)
    swimmers.each do |swimmer|
      FactoryBot.create(:badge, season:, swimmer:, team:, team_affiliation: affiliation, category_type: category)
    end
    findings
    sign_in_through_form(admin_user)
  end

  it 'loads the comparison when a row is opened, and selects every row of the page with one box' do # rubocop:disable RSpec/MultipleExpectations
    visit(health_season_path(season.id))
    scroll_to(find(section)) # (the section body is a lazy frame)
    within(section) do
      expect(page).to have_css('details.health-swimmer-compare', count: 2)
      expect(page).to have_css('[data-swimmer-verdict="same_person"]', count: 2)
      expect(page).to have_no_table(class: 'health-comparison-table')

      find("details.health-swimmer-compare[data-finding-id='#{findings.first.id}'] summary").click
      # (a lazy frame: it loads only once inside the window, and the page above it grows with every new check)
      scroll_to(find("turbo-frame#health-finding-#{findings.first.id}-comparison"), align: :center)
      within("turbo-frame#health-finding-#{findings.first.id}-comparison") do
        expect(page).to have_css("tr[data-season-id='#{season.id}'][data-relation='same_team'].bg-success-subtle")
        expect(page).to have_text('ZZ Alpha Aquatics')
      end
      # (expand_row_controller.js: the table shows in a full-width row below the finding row; closing the row hides it)
      expect(page).to have_css("tr.expand-row-detail td[colspan] turbo-frame#health-finding-#{findings.first.id}-comparison")
      expect(page).to have_table(class: 'health-comparison-table', count: 1)
      find("details.health-swimmer-compare[data-finding-id='#{findings.first.id}'] summary").click
      expect(page).to have_no_css('tr.expand-row-detail')

      find('input.health-select-all').check
      expect(page.all('input.health-finding-select').map(&:checked?)).to eq([true, true])
      first('input.health-finding-select').uncheck
      expect(page.evaluate_script("document.querySelector('input.health-select-all').indeterminate")).to be(true)
    end

    visit(health_finding_path(findings.first))
    within('#health-finding-comparison') do
      expect(page).to have_css('[data-swimmer-verdict="same_person"]')
      expect(page).to have_css("tr[data-season-id='#{season.id}'][data-relation='same_team']")
      expect(page).to have_css('.health-comparison-legend')
    end
    expect(severe_js_log_messages).to be_empty
  end
end

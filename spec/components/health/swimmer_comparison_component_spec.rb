# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Health::SwimmerComparisonComponent, type: :component do
  let(:comparison) { Health::SwimmerPairComparison }
  let(:scope) { 'health.swimmer_comparison' }
  let(:newest) { comparison::SeasonInfo.new(id: 262, header_year: '2026/2027', begin_date: Date.new(2026, 10, 1), type_code: 'MASFIN') }
  let(:middle) { comparison::SeasonInfo.new(id: 252, header_year: '2025/2026', begin_date: Date.new(2025, 10, 1), type_code: 'MASFIN') }
  let(:oldest) { comparison::SeasonInfo.new(id: 132, header_year: '2013/2014', begin_date: Date.new(2013, 10, 1), type_code: 'MASFIN') }
  let(:csi) { comparison::SeasonInfo.new(id: 121, header_year: '2012/2013', begin_date: Date.new(2012, 11, 4), type_code: 'MASCSI') }
  let(:older) { comparison::SeasonInfo.new(id: 112, header_year: '2011/2012', begin_date: Date.new(2011, 10, 23), type_code: 'MASFIN') }
  let(:window) { comparison::Window.new(fin_seasons: [newest, middle, oldest], extra_season: csi) }
  let(:alpha) { comparison::BadgeInfo.new(id: 1, team_id: 71, team_name: 'SPORT MANAGEMENT', city: 'Verona', results: 2) }
  let(:beta) { comparison::BadgeInfo.new(id: 2, team_id: 736, team_name: 'AQUATIC CENTER', city: nil, results: 7) }
  let(:rows) do
    [comparison::Row.new(season: newest, badges: [[beta], []], shared_meetings: 0, clashes: 0, same_time_clashes: 0),
     comparison::Row.new(season: middle, badges: [[beta], [alpha]], shared_meetings: 1, clashes: 2, same_time_clashes: 1),
     comparison::Row.new(season: oldest, badges: [[alpha], [alpha]], shared_meetings: 0, clashes: 0, same_time_clashes: 0),
     comparison::Row.new(season: csi, badges: [[alpha], [beta]], shared_meetings: 0, clashes: 0, same_time_clashes: 0),
     comparison::Row.new(season: older, badges: [[alpha], [alpha]], shared_meetings: 0, clashes: 0, same_time_clashes: 0)]
  end
  let(:result) do
    comparison::Result.new(swimmers: [comparison::SwimmerInfo.new(id: 10_487, name: 'MAGLIO ELIA', year: 1995),
                                      comparison::SwimmerInfo.new(id: 18_154, name: 'MAGLIO ELIA', year: 1994)],
                           rows:, window:, verdict: 'different_people', verdict_seasons: [middle])
  end

  it 'renders one row per season with the teams, ids, cities and result counts of both swimmers, toned by relation' do
    render_inline(described_class.new(result:))
    expect(page.all('thead th').map { |cell| cell.text.squish }).to eq([I18n.t("#{scope}.season"), 'MAGLIO ELIA (1995) #10487', 'MAGLIO ELIA (1994) #18154',
                                                                        I18n.t("#{scope}.shared_meetings")])
    trs = page.all('tbody tr')
    expect(trs.pluck('data-season-id')).to eq(%w[262 252 132 121 112])
    expect(trs.map { |tr| tr[:class].to_s }).to eq(['', 'bg-danger-subtle', 'bg-success-subtle', 'bg-warning-subtle', 'bg-success-subtle'])
    expect(trs[0].first('td').text.squish).to eq("AQUATIC CENTER #736 · #{I18n.t("#{scope}.results", count: 7)}")
    expect(trs[0].all('td')[1].text.squish).to eq('—')
    expect(trs[2].first('td').text.squish).to eq("SPORT MANAGEMENT #71 · Verona · #{I18n.t("#{scope}.results", count: 2)}")
  end

  it 'marks the same races, the same times, the same team, another season type and the older seasons' do
    render_inline(described_class.new(result:))
    trs = page.all('tbody tr')
    expect(trs[1]).to have_css('.health-same-race', text: I18n.t("#{scope}.same_race", count: 1))
    expect(trs[1]).to have_css('.health-same-time', text: I18n.t("#{scope}.same_time", count: 1))
    expect(trs[2]).to have_css("i[aria-label='#{I18n.t("#{scope}.same_team")}']")
    expect(trs[3]).to have_css('.badge', text: 'MASCSI')
    expect(trs[4]).to have_text(I18n.t("#{scope}.older"))
    expect(trs[2]).to have_no_text(I18n.t("#{scope}.older"))
  end

  it 'heads the table with the verdict chip, the reason line and the seasons compared, and adds the legend' do
    render_inline(described_class.new(result:))
    expect(page).to have_css('[data-swimmer-verdict="different_people"]', text: I18n.t("#{scope}.verdicts.different_people.label"))
    expect(page.find('.health-comparison-reason').text).to eq(I18n.t("#{scope}.verdict_seasons", seasons: '2025/2026'))
    expect(page.find('.health-comparison-window').text).to include(I18n.t("#{scope}.window", from: '2013/2014', to: '2026/2027', count: 3))
    expect(page.find('.health-comparison-window').text).to include(I18n.t("#{scope}.window_extra", season: '2012/2013'))
    expect(page).to have_css('.health-comparison-legend')
  end

  it 'leaves the chip, the window line and the legend out in compact mode (the window becomes the reason tooltip)' do
    render_inline(described_class.new(result:, compact: true))
    expect(page).to have_no_css('[data-swimmer-verdict]')
    expect(page).to have_no_css('.health-comparison-legend')
    expect(page).to have_no_css('.health-comparison-window')
    expect(page.find('.health-comparison-reason')[:title]).to include(I18n.t("#{scope}.window_extra", season: '2012/2013'))
    expect(page).to have_table(class: %w[health-comparison-table small])
    expect(page).to have_css('tbody tr', count: 5)
  end

  it 'says so when a swimmer no longer exists, or when no season has a badge' do
    render_inline(described_class.new(result: nil))
    expect(page).to have_text(I18n.t("#{scope}.missing"))
    render_inline(described_class.new(result: result.with(rows: [], verdict: 'unclear', verdict_seasons: [])))
    expect(page).to have_text(I18n.t("#{scope}.no_rows"))
    expect(page.find('.health-comparison-reason').text).to eq(I18n.t("#{scope}.verdicts.unclear.hint"))
  end

  describe Health::VerdictChipComponent do
    it 'renders a chip with the label and the reading as tooltip for every verdict, nothing for a blank one' do
      Health::SwimmerPairComparison::VERDICTS.each do |verdict|
        render_inline(described_class.new(verdict:))
        chip = page.find("span[data-swimmer-verdict='#{verdict}']")
        expect(chip.text.strip).to eq(I18n.t("health.swimmer_comparison.verdicts.#{verdict}.label"))
        expect(chip[:title]).to eq(I18n.t("health.swimmer_comparison.verdicts.#{verdict}.hint"))
      end
      expect(render_inline(described_class.new(verdict: nil)).to_html).to be_blank
    end
  end
end

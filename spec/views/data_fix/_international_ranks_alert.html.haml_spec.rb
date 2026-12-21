# frozen_string_literal: true

require 'rails_helper'

# Step 5 of a FINA/LEN source (0.20.43): the printed ranks are the official places, kept as printed.
RSpec.describe 'data_fix/_international_ranks_alert.html.haml' do
  around(:each) { |example| I18n.with_locale(:en) { example.run } }

  def alert_text(kept_count)
    html = render(partial: 'data_fix/international_ranks_alert', locals: { federation: 'LEN', kept_count: })
    Nokogiri::HTML.fragment(html).at_css('#international-ranks-alert.alert.alert-warning').text.squish
  end

  it 'says the ranks are kept, with the federation, the count of programs with gaps and the manual way', :aggregate_failures do
    text = alert_text(3)
    expect(text).to include(I18n.t('data_fix.ranks.international_title', federation: 'LEN'))
    expect(text).to include(I18n.t('data_fix.ranks.international_body'))
    expect(text).to include('3 programs here have gaps')
  end

  # (0.20.44)
  it 'pluralises the count', :aggregate_failures do
    expect(alert_text(1)).to include('1 program here has gaps')
    expect(alert_text(1)).not_to include('programs')
    expect(alert_text(0)).to include('No program here has gaps')
  end

  it 'asks for a Step 5 rebuild instead of a count when the ranks were computed before the rule (no count)', :aggregate_failures do
    text = alert_text(nil)
    expect(text).to include(I18n.t('data_fix.ranks.international_rebuild'))
    expect(text).not_to include('program here', 'programs here')
  end
end

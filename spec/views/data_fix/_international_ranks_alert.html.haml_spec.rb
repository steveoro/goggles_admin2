# frozen_string_literal: true

require 'rails_helper'

# Step 5 of a FINA/LEN source (0.20.43): the printed ranks are the official places, kept as printed.
RSpec.describe 'data_fix/_international_ranks_alert.html.haml' do
  it 'says the ranks are kept, with the federation, the count of programs with gaps and the manual way', :aggregate_failures do
    render(partial: 'data_fix/international_ranks_alert', locals: { federation: 'LEN', kept_count: 3 })
    alert = Nokogiri::HTML.fragment(rendered).at_css('#international-ranks-alert.alert.alert-warning')
    expect(alert.text.squish).to include(I18n.t('data_fix.ranks.international_title', federation: 'LEN'))
    expect(alert.text.squish).to include(I18n.t('data_fix.ranks.international_body', count: 3))
  end
end

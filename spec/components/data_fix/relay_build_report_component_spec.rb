# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::RelayBuildReportComponent, type: :component do
  let(:populate) do
    {
      'relay_categories' => {
        'not_staged' => 2,
        'unresolved_relays' => [{ 'program_key' => '1-S4X50SL-?-M', 'team' => 'ASD Uno', 'relay_name' => 'A', 'timing' => "1'59.00",
                                  'reason' => 'category' }],
        'inconsistent_relays' => [{ 'program_key' => '1-S4X50SL-100-119-M', 'team' => 'ASD Due', 'timing' => "2'01.10", 'printed' => '100-119',
                                    'age_sum' => 180, 'computed' => '160-199' }]
      },
      'ambiguous_relay_bindings' => [{ 'program_key' => '2-S4X50MI-120-159-F', 'team_key' => 'ASD Tre', 'staged' => [{ 'import_key' => 'k', 'timing' => "2'10.00" }],
                                       'db' => [{ 'id' => 11, 'timing' => "2'10.00", 'swimmers' => 4 }, { 'id' => 12, 'timing' => "2'10.00", 'swimmers' => 1 }] }],
      'ambiguous_relay_bindings_count' => 3,
      'relay_swimmer_conflicts' => [{ 'meeting_relay_result_id' => 77, 'relay_order' => 2, 'mrs_ids' => [5, 6] }]
    }
  end

  it 'lists the four kinds of problem with the relay facts' do
    render_inline(described_class.new(populate:))

    expect(page).to have_css('#relay-build-unresolved td', text: '1-S4X50SL-?-M')
    expect(page).to have_css('#relay-build-unresolved td', text: I18n.t('data_fix.wizard.results.relay_build.reason_category'))
    expect(page).to have_css('#relay-build-inconsistent td', text: '160-199')
    expect(page).to have_css('#relay-build-ambiguous td', text: '#11')
    expect(page).to have_css('#relay-build-ambiguous h3', text: '3')
    expect(page).to have_css('#relay-build-conflicts td', text: '#5, #6')
  end

  it 'renders nothing when every list is empty or the data is missing' do
    expect(render_inline(described_class.new(populate: { 'relay_categories' => { 'unresolved_relays' => [] } })).to_html).to be_blank
    expect(render_inline(described_class.new(populate: nil)).to_html).to be_blank
  end
end

# frozen_string_literal: true

require 'rails_helper'

# 0.20.35: two NEW swimmers of one team and year that may be one swimmer (a shorter first name, under the cut length)
# scream on Step 3 and take the operator's answer on their card.
RSpec.describe 'Data-Fix Step 3: new swimmers that may be one' do
  include AdminSignInHelpers

  let(:temp_dir) { Dir.mktmpdir }
  let(:source_file) { File.join(temp_dir, 'twins-source.json') }
  let(:phase3_file) { source_file.sub('.json', '-phase3.json') }
  let(:season) { FactoryBot.create(:season) }
  let(:last_name) { FFaker::NameIT.last_name.upcase.delete("'")[0, 4] }
  let(:first_name) { FFaker::NameIT.first_name.upcase.delete("'")[0, 4] }
  let(:short_key) { "M|#{last_name}|#{first_name}|2004|ICOS SPORTING CLUB" }
  let(:long_key) { "M|#{last_name}|#{first_name} XY|2004|ICOS SPORTING CLUB" }

  def card(key, first)
    { 'key' => key, 'last_name' => last_name, 'first_name' => first, 'complete_name' => "#{last_name} #{first}", 'year_of_birth' => 2004,
      'gender_type_code' => 'M', 'swimmer_id' => nil, 'fuzzy_matches' => [] }
  end

  def stored_cards = Array(PhaseFileManager.new(phase3_file).data['swimmers']).index_by { |swimmer| swimmer['key'] }

  def answer!(key, value)
    patch update_phase3_swimmer_path, params: { file_path: source_file, swimmer_key: key, swimmer: { twin_answer: value } }
  end

  before(:each) do
    sign_in_admin(prepare_admin_user)
    File.write(source_file, JSON.generate({ 'layoutType' => 4, 'swimmers' => {} }))
    PhaseFileManager.new(phase3_file).write!(data: { 'season_id' => season.id, 'swimmers' => [card(long_key, "#{first_name} XY"), card(short_key, first_name)],
                                                     'badges' => [] }, meta: { 'generator' => 'test' })
  end

  after(:each) { FileUtils.rm_rf(temp_dir) }

  it 'shows a red alert and a red badge on both cards, with the answer choice' do
    get review_swimmers_path(file_path: source_file, phase3_v2: 1)

    page = response.parsed_body
    expect(page.css('.data-fix-new-swimmer-twin-badge.text-bg-danger').size).to eq(2)
    expect(page.css('select[name="swimmer[twin_answer]"] option').pluck('value')).to include("same:#{long_key}", "apart:#{long_key}")
    expect(flash[:alert]).to include(body: a_string_including('1'))
  end

  it "stores 'the same swimmer as' and 'two swimmers', and clears them" do
    answer!(short_key, "same:#{long_key}")
    expect(stored_cards[short_key]).to include('alias_of' => long_key)

    answer!(short_key, "apart:#{long_key}")
    expect(stored_cards[short_key]).to include('not_twin_of' => [long_key])
    expect(stored_cards[short_key]).not_to have_key('alias_of')

    answer!(short_key, 'clear:')
    expect(stored_cards[short_key].keys).not_to include('alias_of', 'not_twin_of')
  end

  # (0.20.35 review fixes)
  def write_cards!(*cards)
    PhaseFileManager.new(phase3_file).write!(data: { 'season_id' => season.id, 'swimmers' => cards, 'badges' => [] }, meta: { 'generator' => 'test' })
  end

  it "keeps both cards consistent: the latest answer wins on both, 'two swimmers' included" do
    answer!(short_key, "apart:#{long_key}")
    expect(stored_cards[long_key]).to include('not_twin_of' => [short_key])

    answer!(long_key, "same:#{short_key}")
    expect(stored_cards[long_key]).to include('alias_of' => short_key)
    expect(stored_cards[long_key]).not_to have_key('not_twin_of')
    expect(stored_cards[short_key]).not_to have_key('not_twin_of')

    answer!(short_key, "apart:#{long_key}")
    expect(stored_cards[long_key]).not_to have_key('alias_of')
    expect(stored_cards[long_key]).to include('not_twin_of' => [short_key])
  end

  it 'stores the end of a chain of answers, and never a loop' do
    third_key = "M|#{last_name}|#{first_name} XYZ|2004|ICOS SPORTING CLUB"
    write_cards!(card(long_key, "#{first_name} XY"), card(short_key, first_name), card(third_key, "#{first_name} XYZ"))

    answer!(short_key, "same:#{long_key}")
    answer!(long_key, "same:#{third_key}")
    expect(stored_cards[short_key]['alias_of']).to eq(third_key)
    expect(stored_cards[long_key]['alias_of']).to eq(third_key)

    answer!(third_key, "same:#{short_key}")
    expect(stored_cards[third_key]).not_to have_key('alias_of')
  end

  it 'takes an answer naming a card bound to a DB swimmer' do
    write_cards!(card(long_key, "#{first_name} XY").merge('swimmer_id' => 42), card(short_key, first_name))
    answer!(short_key, "same:#{long_key}")
    expect(stored_cards[short_key]).to include('alias_of' => long_key)
  end

  it "offers 'two swimmers' on a card folded by a cut name, 'one swimmer' selected" do
    whole = []
    whole << FFaker::NameIT.first_name.upcase.delete("'") while whole.join(' ').length < 20
    whole = whole.join(' ')
    cut = whole[0, whole.length - 3].strip
    whole_key = "M|#{last_name}|#{whole}|2004|ICOS SPORTING CLUB"
    cut_key = "M|#{last_name}|#{cut}|2004|ICOS SPORTING CLUB"
    write_cards!(card(whole_key, whole), card(cut_key, cut))

    get review_swimmers_path(file_path: source_file, phase3_v2: 1)
    select = response.parsed_body.css('select[name="swimmer[twin_answer]"]')
    expect(select.size).to eq(1)
    expect(select.css('option').pluck('value')).to include("same:#{whole_key}", "apart:#{whole_key}")
    expect(select.css('option[selected]').pluck('value')).to eq(["same:#{whole_key}"])
  end

  it 'refuses a target that is not another new swimmer of the file' do
    answer!(short_key, 'same:M|NOBODY|X|2004|ICOS SPORTING CLUB')
    expect(stored_cards[short_key]).not_to have_key('alias_of')
  end
end

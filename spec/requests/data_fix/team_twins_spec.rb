# frozen_string_literal: true

require 'rails_helper'

# F5 (0.20.36): a team printed two ways (DataFix::TeamAliases) on the Step 2 page: the automatic pairs show as "same
# team as", the pairs that need the operator scream and take the answer on the card.
RSpec.describe 'Data-Fix Step 2: a team printed two ways' do
  include AdminSignInHelpers

  let(:temp_dir) { Dir.mktmpdir }
  let(:source_file) { File.join(temp_dir, 'team-twins-source.json') }
  let(:phase2_file) { source_file.sub('.json', '-phase2.json') }
  let(:phase3_file) { source_file.sub('.json', '-phase3.json') }
  let(:season) { FactoryBot.create(:season) }
  let(:bound_team) { FactoryBot.create(:team) }
  let(:whole) { 'ZZ Gamma Nuoto Master Club' }
  let(:cut) { 'ZZ Gamma Nuoto Master Clu' }

  def team(key, team_id = nil) = { 'key' => key, 'name' => key, 'editable_name' => key, 'team_id' => team_id, 'fuzzy_matches' => [] }

  def stored_teams = Array(PhaseFileManager.new(phase2_file).data['teams']).index_by { |entry| entry['key'] }

  def answer!(key, value)
    patch update_phase2_team_path, params: { file_path: source_file, team_key: key, team: { twin_answer: value } }
  end

  def stale_reasons(phase) = DataFix::Pipeline.for(source_file).stale?(phase).pluck('key')

  # Phase 3 as a build leaves it: empty, stamped with every input (the team groups included)
  def build_phase3!
    PhaseFileManager.new(phase3_file).write!(data: { 'season_id' => season.id, 'swimmers' => [], 'badges' => [] }, meta: { 'generator' => 'test' })
    DataFix::Pipeline.for(source_file).restamp!(3, keys: DataFix::Pipeline::Digests::INPUT_KEYS_BY_PHASE.fetch(3))
  end

  def write_teams!(*teams)
    PhaseFileManager.new(phase2_file).write!(data: { 'season_id' => season.id, 'teams' => teams, 'team_affiliations' => [] },
                                             meta: { 'generator' => 'test' })
  end

  before(:each) do
    sign_in_admin(prepare_admin_user)
    File.write(source_file, JSON.generate({ 'layoutType' => 4, 'teams' => {} }))
    write_teams!(team(whole, bound_team.id), team(cut))
  end

  after(:each) { FileUtils.rm_rf(temp_dir) }

  it 'shows a red alert, a red badge and the answer choice for a new key that is a bound one cut short' do
    get review_teams_path(file_path: source_file, phase2_v2: 1)

    page = response.parsed_body
    expect(page.css('.data-fix-team-twin-badge.text-bg-danger').size).to eq(2)
    expect(page.css('select[name="team[twin_answer]"] option').pluck('value')).to include("same:#{whole}", "apart:#{whole}", "same:#{cut}")
    expect(flash[:alert]).to include(body: a_string_including('1'))
  end

  it 'stores the answer on both cards, and leaves Phases 3 and 5 to be built again (not re-stamped)' do
    build_phase3!

    answer!(cut, "same:#{whole}")
    expect(stored_teams[cut]).to include('alias_of' => whole)
    expect(stale_reasons(3)).to include('p2_aliases')
    # (review of 0.20.36: a later save of any card keeps it stale)
    patch update_phase2_team_path, params: { file_path: source_file, team_key: whole, team: { editable_name: 'ZZ Gamma Nuoto' } }
    expect(stale_reasons(3)).to include('p2_aliases')

    answer!(whole, "apart:#{cut}")
    expect(stored_teams[cut]).not_to have_key('alias_of')
    expect(stored_teams[cut]).to include('not_twin_of' => [whole])
  end

  it 'marks an automatic pair as the same team, with "two teams" offered on the alias card' do
    other_whole = 'ZZ Polisportiva Fantasia Acquatica'
    other_cut = 'ZZ Polisportiva Fantasia Acquat'
    write_teams!(team(other_whole), team(other_cut))
    get review_teams_path(file_path: source_file, phase2_v2: 1, filter_state: 'all')

    page = response.parsed_body
    expect(page.css('.data-fix-same-team-badge').size).to eq(1)
    select = page.css('select[name="team[twin_answer]"]')
    expect(select.size).to eq(1)
    # (review of 0.20.36: the automatic choice is shown as such, and saving the card stores no answer)
    expect(select.css('option[selected]').pluck('value')).to eq(['auto:'])
    expect(select.css('option').pluck('value')).to include("apart:#{other_whole}")

    answer!(other_cut, 'auto:')
    expect(stored_teams[other_cut].keys).not_to include('alias_of', 'not_twin_of')
  end

  # (0.20.42) the swimmers of an alias key are under its own key until Phase 3 is built with the groups, then under the
  # canonical key (TeamAliases.rewrite)
  describe '"Verify via swimmers" on a bound alias card' do
    let(:season) { GogglesDb::Season.find(242) }
    let(:alias_key) { 'ZZ Gamma Nuoto' }
    let(:swimmer) { FactoryBot.create(:swimmer) }

    before(:each) do
      write_teams!(team(whole, bound_team.id), team(alias_key, bound_team.id))
      FactoryBot.create(:badge, swimmer:, season:, team: bound_team,
                                team_affiliation: FactoryBot.create(:team_affiliation, team: bound_team, season:),
                                category_type: GogglesDb::CategoryType.where(season_id: season.id, relay: false).first)
    end

    def phase3_with_badge_under(team_key)
      PhaseFileManager.new(phase3_file).write!(data: { 'season_id' => season.id, 'badges' => [{ 'team_key' => team_key, 'swimmer_id' => swimmer.id }],
                                                       'swimmers' => [{ 'key' => 'K', 'swimmer_id' => swimmer.id, 'complete_name' => swimmer.complete_name }] },
                                               meta: { 'generator' => 'test' })
    end

    def verified_names
      get data_fix_verify_team_path(file_path: source_file, team_key: alias_key, canonical_key: whole, candidate_team_id: bound_team.id)
      response.parsed_body['swimmers'].pluck('name')
    end

    it 'carries the card key and its canonical key' do
      get review_teams_path(file_path: source_file, phase2_v2: 1, filter_state: 'all')

      urls = response.parsed_body.css('[data-verify-team-url-value]').pluck('data-verify-team-url-value')
      queries = urls.map { |url| Rack::Utils.parse_query(URI.parse(url).query).slice('team_key', 'canonical_key') }
      expect(queries).to eq([{ 'team_key' => whole }, { 'team_key' => alias_key, 'canonical_key' => whole }])
    end

    it "reads the card key's own swimmers while Phase 3 still holds them" do
      phase3_with_badge_under(alias_key)
      expect(verified_names).to eq([swimmer.complete_name])
    end

    it 'reads the swimmers of the canonical key once Phase 3 files them there' do
      phase3_with_badge_under(whole)
      expect(verified_names).to eq([swimmer.complete_name])
    end
  end

  # (review of 0.20.36) binding one card of an automatic pair of new keys binds the pair: one team, nothing to rebuild
  it 'binds both keys of an automatic pair of new keys to the team chosen on one card' do
    other_whole = 'ZZ Polisportiva Fantasia Acquatica'
    other_cut = 'ZZ Polisportiva Fantasia Acquat'
    write_teams!(team(other_whole), team(other_cut))
    build_phase3!

    patch update_phase2_team_path, params: { file_path: source_file, team_key: other_cut, team: { team_id: bound_team.id } }

    expect(stored_teams.values_at(other_whole, other_cut).pluck('team_id')).to eq([bound_team.id, bound_team.id])
    expect(DataFix::TeamAliases.aliases(stored_teams.values)).to eq(other_cut => other_whole)
    expect(stale_reasons(3)).not_to include('p2_aliases')
  end
end

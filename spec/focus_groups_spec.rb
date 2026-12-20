# frozen_string_literal: true

require 'rails_helper'

# spec/support/focus_groups.rb: the focus-group tags of a spec file, from its path.
RSpec.describe FocusGroups do
  {
    'spec/strategies/pdf_results/record_reader_ficr_spec.rb' => %i[pdf_parsing ficr],
    './spec/strategies/pdf_results/record_reader_goandswim_spec.rb' => %i[pdf_parsing goandswim],
    'spec/strategies/pdf_results/record_reader_fin_rankings_spec.rb' => %i[pdf_parsing fin],
    'spec/strategies/pdf_results/crawl_comparison_spec.rb' => %i[pdf_parsing crawls],
    'spec/tasks/pdf_results_regress_rake_spec.rb' => %i[pdf_parsing],
    'spec/jobs/pdf_extract_job_spec.rb' => %i[pdf_parsing],
    'spec/components/data_fix/pdf_reextract_component_spec.rb' => %i[pdf_parsing data_import],
    'spec/strategies/pdf_results/lt4_data_fix_spec.rb' => %i[pdf_parsing data_import],
    'spec/services/data_fix/team_aliases_spec.rb' => %i[data_import],
    'spec/strategies/import/committers/main_spec.rb' => %i[data_import],
    'spec/services/sources/crawl_link_spec.rb' => %i[crawls],
    'spec/services/external_watch/matcher_spec.rb' => %i[external_watch],
    'spec/services/external_watch/sites/ficr_spec.rb' => %i[external_watch ficr],
    'spec/services/shell/navigation_spec.rb' => %i[guards],
    'spec/requests/data_fix_controller_phase3_spec.rb' => %i[data_import],
    'spec/services/phase3/relay_merge_service_spec.rb' => %i[data_import],
    'spec/services/phase1_nested_param_parser_spec.rb' => %i[data_import],
    'spec/data_fix_issue_labels_spec.rb' => %i[data_import],
    'spec/strategies/recompute/wrong_ranks_spec.rb' => %i[data_import],
    'spec/strategies/pdf_results/crawl_comparison/imported_spec.rb' => %i[pdf_parsing crawls],
    'spec/services/data_fix/category_recomputer_spec.rb' => %i[data_import crawls],
    'spec/services/external_watch/sites/go_and_swim_spec.rb' => %i[external_watch goandswim],
    'spec/services/season_board/state_resolver_spec.rb' => [],
    'spec/services/drift/fingerprint_spec.rb' => []
  }.each do |path, tags|
    it "tags #{path} with #{tags.inspect}" do
      expect(described_class.tags_for(path)).to match_array(tags)
    end
  end

  it 'tags the examples of this run from their file' do |example|
    expect(example.metadata.slice(*FocusGroups::AREAS.keys, *FocusGroups::SOURCES.map(&:to_sym))).to be_empty
  end
end

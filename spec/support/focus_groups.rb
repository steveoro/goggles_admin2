# frozen_string_literal: true

# = FocusGroups
#
# Tags every example with the focus groups of its spec file, from the file path alone (no tag to write in the spec
# files: a new spec file in the right place or with the right name joins its groups). Run one group instead of the
# whole suite while working on an area, e.g.:
#
#   bundle exec rspec --tag pdf_parsing                 # the PDF reader, its profiles, rake tasks, jobs and pages
#   bundle exec rspec --tag ficr                        # every spec about FICR sources (PDF profile, crawls, watcher)
#   bundle exec rspec --tag pdf_parsing --tag guards    # either group (RSpec ORs repeated --tag options)
#
# Area tags: :pdf_parsing, :data_import, :crawls, :external_watch, :guards (the app-wide guard specs). Source tags (a
# word of the file name, or a folder, or SOURCE_FILES): :fin, :ficr, :goandswim, :niagara, :dbmeeting. The system
# specs (spec/system/, Chrome) are in no group. The whole suite still runs at the end of a milestone (and once or twice
# a day at most).
module FocusGroups
  AREAS = {
    pdf_parsing: [%r{\Aspec/strategies/pdf_results/}, %r{\Aspec/tasks/pdf_results_}, %r{/pdf_[^/]*_spec\.rb\z}, %r{_pdf_[^/]*_spec\.rb\z},
                  %r{\Aspec/requests/sources/pdf}],
    data_import: [%r{\Aspec/services/data_fix/}, %r{\Aspec/strategies/import/}, %r{\Aspec/(requests|components|views)/data_fix/},
                  %r{\Aspec/requests/data_fix_}, %r{\Aspec/data_fix_}, %r{\Aspec/services/phase\d}, %r{\Aspec/strategies/recompute/},
                  %r{\Aspec/helpers/data_fix}, %r{\Aspec/jobs/data_fix_}, %r{\Aspec/tasks/import_}, %r{/lt4_data_fix_spec\.rb\z}],
    crawls: [%r{crawl[^/]*_spec\.rb\z}, %r{\Aspec/(strategies|services)/crawler}, %r{/crawl_comparison/}, %r{/category_recomputer_spec\.rb\z}],
    external_watch: [/external_/],
    guards: [%r{/(automation_boundary|queue_names|navigation|i18n_parity|stimulus_identifiers|bs4_leftovers|data_fix_inline_handlers|
               base_grid_headers|iso_date_fields)_spec\.rb\z}x]
  }.freeze
  SOURCES = %w[fin ficr goandswim niagara dbmeeting].freeze
  # Other spellings of a source in the file names ("go_and_swim_spec.rb").
  SOURCE_ALIASES = { 'go_and_swim' => 'goandswim' }.freeze
  # The spec files of a source whose name and folders do not say it (FIN fixtures).
  SOURCE_FILES = {
    'spec/strategies/pdf_results/record_reader_spec.rb' => %i[fin],
    'spec/strategies/pdf_results/record_reader/line_cells_spec.rb' => %i[fin]
  }.freeze

  module_function

  # The focus-group tags (Symbols) of the spec file at +path+ (relative to the app root, with or without "./").
  def tags_for(path)
    relative = path.to_s.delete_prefix('./')
    return [] if relative.start_with?('spec/system/')

    areas = AREAS.select { |_tag, patterns| patterns.any? { |pattern| relative.match?(pattern) } }.keys
    name = SOURCE_ALIASES.reduce(File.basename(relative, '_spec.rb')) { |text, (from, to)| text.gsub(from, to) }
    words = name.split(/[_\d]+/) + File.dirname(relative).split('/')
    areas | (SOURCES.select { |source| words.include?(source) }.map(&:to_sym) + SOURCE_FILES.fetch(relative, []))
  end
end

RSpec.configure do |config|
  config.define_derived_metadata do |metadata|
    FocusGroups.tags_for(metadata[:rerun_file_path] || metadata[:file_path]).each { |tag| metadata[tag] = true unless metadata.key?(tag) }
  end
end

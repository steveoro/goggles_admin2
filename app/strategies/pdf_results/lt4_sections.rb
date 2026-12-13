# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::Lt4Sections
  #
  # Splits an LT4 source into the sections each Data-Fix phase reads, so that a new extraction of the same PDF
  # (a fixed layout profile, see DataFix::PdfRebuild) tells which phases it changes:
  #
  # | Phase | Section                                                                                       |
  # |-------|-----------------------------------------------------------------------------------------------|
  # | 1     | the root keys but 'swimmers', 'teams', 'teamRankings', 'events', '_meta' (header, dates, pool) |
  # | 2     | 'teams' + 'teamRankings' (Import::Solvers::TeamSolver, Import::TeamScoreExtractor)             |
  # | 3     | 'swimmers' (Import::Solvers::SwimmerSolver)                                                   |
  # | 4     | 'events' without their 'results' (Import::Solvers::EventSolver)                               |
  # | 5     | everything but '_meta'                                                                        |
  #
  # '_meta' (profile version, warnings, generation time) never counts. The phases built on a changed one
  # (DataFix::Pipeline.downstream_of) are the caller's business.
  #
  module Lt4Sections
    PHASES = (1..5)
    OWN_KEYS = %w[swimmers teams teamRankings events _meta].freeze

    module_function

    # { 1 => sha256, ..., 5 => sha256 } of +json+ (a parsed LT4 Hash; anything else digests as empty).
    def digests(json)
      data = json.is_a?(Hash) ? json : {}
      sections = {
        1 => data.except(*OWN_KEYS),
        2 => data.slice('teams', 'teamRankings'),
        3 => data.slice('swimmers'),
        4 => Array(data['events']).map { |event| event.is_a?(Hash) ? event.except('results') : event },
        5 => data.except('_meta')
      }
      sections.transform_values { |section| Digest::SHA256.hexdigest(canonical(section).to_json) }
    end

    # The phases whose section differs between +old_json+ and +new_json+ (all of them when +old_json+ is not a Hash).
    def changed_phases(old_json, new_json)
      return PHASES.to_a unless old_json.is_a?(Hash)

      old_digests = digests(old_json)
      new_digests = digests(new_json)
      PHASES.reject { |phase| old_digests[phase] == new_digests[phase] }
    end

    # (Hash keys sorted at every level: a reordered key is not a change)
    def canonical(value)
      case value
      when Hash then value.keys.sort_by(&:to_s).index_with { |key| canonical(value[key]) }
      when Array then value.map { |item| canonical(item) }
      else value
      end
    end
  end
end

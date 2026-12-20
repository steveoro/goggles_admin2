# frozen_string_literal: true

require 'date'
require 'fileutils'
require 'json'
require 'securerandom'

module DataFix
  class CategoryRecomputer # rubocop:disable Style/Documentation
    class InvalidSource < StandardError; end

    attr_reader :source_path, :season, :meeting_date, :categories_cache

    # True when +data+ (a parsed LT4) holds swimmers to recompute from (a crawl of relays only has none: #call would
    # raise InvalidSource).
    def self.swimmers?(data)
      swimmers = data.is_a?(Hash) ? data['swimmers'] : nil
      (swimmers.is_a?(Array) || swimmers.is_a?(Hash)) && swimmers.present?
    end

    # - meta: a Hash merged into the source's `_meta` (e.g. DataFix::SourceResolver::FICR_CATEGORY_RULE); the file
    #   is written when a category changes or when a key of +meta+ is not already there with the same value.
    # - fill_blank: true to give an individual result without a category the computed one (a FICR crawl row no
    #   FICR subcategory returned); by default such a result is left as it is.
    def initialize(source_path:, season:, meeting_date:, categories_cache:, progress: nil, meta: nil, fill_blank: false)
      @source_path = source_path
      @season = season
      @meeting_date = meeting_date
      @categories_cache = categories_cache
      @progress = progress || ->(_message, _current, _total) {}
      @meta = meta.presence
      @fill_blank = fill_blank == true
    end

    def call
      source_data = JSON.parse(File.read(source_path))
      swimmers = source_data['swimmers']
      validate_source!(swimmers)
      swimmer_entries = source_swimmer_entries(swimmers)

      swimmer_index = {
        exact: {},
        normalized: Hash.new { |hash, key| hash[key] = [] },
        name_only: Hash.new { |hash, key| hash[key] = [] }
      }
      stats = {
        swimmers_processed: 0,
        swimmer_categories_changed: 0,
        result_categories_changed: 0,
        unchanged_categories: 0,
        skipped_categories: []
      }

      swimmer_entries.each_with_index do |(swimmer, source_key), index|
        stats[:swimmers_processed] += 1
        @progress.call('Recomputing swimmer categories', index + 1, swimmer_entries.size)
        identity = swimmer_identity(swimmer, source_key:)
        category_code = compute_category_code(identity)

        if category_code.present?
          if swimmer['category'].to_s == category_code
            stats[:unchanged_categories] += 1
          else
            swimmer['category'] = category_code
            stats[:swimmer_categories_changed] += 1
          end
        else
          stats[:skipped_categories] << skip_reason(identity, 'swimmer')
        end

        index_swimmer(swimmer_index, identity, swimmer)
      end

      walk_results(source_data, swimmer_index, stats)
      meta_pending = meta_pending?(source_data)
      source_data['_meta'] = current_meta(source_data).merge(@meta) if meta_pending
      no_change = stats[:swimmer_categories_changed].zero? && stats[:result_categories_changed].zero?
      return stats.merge(backup_path: nil, invalidated_artifacts: []) if no_change && !meta_pending

      backup_path = replace_source_atomically(source_data)
      stats.merge(backup_path:, invalidated_artifacts: [])
    end

    private

    # True when a key of @meta is missing from the source's `_meta` or has another value there.
    def meta_pending?(source_data)
      @meta.present? && @meta.any? { |key, value| current_meta(source_data)[key] != value }
    end

    def current_meta(source_data)
      source_data['_meta'].is_a?(Hash) ? source_data['_meta'] : {}
    end

    def validate_source!(swimmers)
      return if self.class.swimmers?('swimmers' => swimmers)

      raise InvalidSource, 'LT4 source must contain a non-empty swimmers array or dictionary'
    end

    def source_swimmer_entries(swimmers)
      return swimmers.map { |swimmer| [swimmer, swimmer['key']] } if swimmers.is_a?(Array)

      swimmers.map { |source_key, swimmer| [swimmer, source_key] }
    end

    def swimmer_identity(swimmer, source_key: nil)
      key = (source_key || swimmer['key']).to_s
      parts = key.split('|')
      gender = swimmer['gender_type_code'] || swimmer['gender']
      last_name = swimmer['last_name'] || swimmer['lastName']
      first_name = swimmer['first_name'] || swimmer['firstName']
      year_of_birth = swimmer['year_of_birth'] || swimmer['year'] || swimmer['yob']

      if last_name.blank? || first_name.blank? || year_of_birth.blank?
        offset = parts.first.to_s.match?(/\A[MF]\z/i) ? 1 : 0
        last_name ||= parts[offset]
        first_name ||= parts[offset + 1]
        year_of_birth ||= parts[offset + 2]
        gender ||= parts.first if offset == 1
      end

      {
        key: key.presence,
        last_name: last_name.to_s,
        first_name: first_name.to_s,
        year_of_birth: year_of_birth.to_i,
        gender: normalize_gender(gender),
        normalized_key: normalized_identity(last_name, first_name, year_of_birth)
      }
    end

    def compute_category_code(identity)
      return nil unless identity[:year_of_birth].positive? && identity[:gender].present? && meeting_date.present?

      _category_id, category_code = Import::CategoryComputer.compute_category(
        year_of_birth: identity[:year_of_birth],
        gender_code: identity[:gender],
        meeting_date: meeting_date,
        season: season,
        categories_cache: categories_cache
      )
      category_code
    end

    def index_swimmer(index, identity, swimmer)
      index[:exact][identity[:key]] = swimmer if identity[:key].present?
      index[:normalized][identity[:normalized_key]] ||= []
      index[:normalized][identity[:normalized_key]] << swimmer if identity[:normalized_key].present?
      name_key = normalized_identity(identity[:last_name], identity[:first_name], nil)
      index[:name_only][name_key] << swimmer if name_key.present?
    end

    # Walks the source: individual results with a category, relay results (an LT4 relay result row: inside a relay
    # event or marked 'relay', with 'laps' or a 'category' key) with or without one; +relay_event+ is the relay event
    # being walked (for the legs of its relays).
    def walk_results(node, swimmer_index, stats, relay_event: nil)
      case node
      when Array
        node.each { |child| walk_results(child, swimmer_index, stats, relay_event:) }
      when Hash
        relay_event = node if node['relay'] == true && node.key?('results')
        if relay_event.nil? && node['relay'] != true
          update_result_category(node, swimmer_index, stats) if node['swimmer'].present? && (@fill_blank || node['category'].present?)
        elsif relay_result_row?(node)
          update_relay_result_category(node, relay_event || {}, swimmer_index, stats)
        end
        node.each_value { |child| walk_results(child, swimmer_index, stats, relay_event:) }
      end
    end

    def relay_result_row?(node)
      !node.key?('results') && (node.key?('laps') || node.key?('category'))
    end

    def update_result_category(result, swimmer_index, stats)
      swimmer = find_swimmer(result['swimmer'], swimmer_index)
      unless swimmer
        stats[:skipped_categories] << { scope: 'result', swimmer: result['swimmer'], reason: 'unmatched_or_ambiguous_swimmer' }
        return
      end

      identity = swimmer_identity(swimmer)
      category_code = compute_category_code(identity)
      if category_code.blank?
        stats[:skipped_categories] << skip_reason(identity, 'result')
        return
      end

      if result['category'].to_s == category_code
        stats[:unchanged_categories] += 1
      else
        result['category'] = category_code
        stats[:result_categories_changed] += 1
      end
    end

    # The one relay category rule (Import::RelayCategory.resolve, the same as Phase 5): a printed category of the
    # season wins and is kept as printed (a band the members' age sum misses included: Phase 5 flags it); the
    # season's undivided category only when the source says so; computed from the members' years of birth (from
    # their keys, else from the swimmers of the source) only when nothing valid is printed; otherwise unresolved:
    # the category becomes null (Phase 5 then blocks the relay), never the undivided catch-all.
    def update_relay_result_category(result, relay_event, swimmer_index, stats)
      members = Array(result['laps']).filter_map { |lap| lap['swimmer'].presence if lap.is_a?(Hash) }.uniq
      resolution = Import::RelayCategory.resolve(
        source_category: result['category'], years_of_birth: members.map { |key| member_year_of_birth(key, swimmer_index) },
        meeting_date:, categories_cache:, legs: Import::RelayCategory.legs_of(relay_event)
      )
      stats[:skipped_categories] << relay_skip_reason(result, members) unless resolution.resolved?
      if %w[printed undivided].include?(resolution.source) || result['category'] == resolution.code
        stats[:unchanged_categories] += 1 if resolution.resolved?
      else
        result['category'] = resolution.code
        stats[:result_categories_changed] += 1
      end
    end

    # The year of birth of a relay member: from its key, else from its swimmer in the source; nil when unknown.
    def member_year_of_birth(key, swimmer_index)
      year = Import::CategoryComputer.extract_yob_from_key(key)
      return year if year&.positive?

      indexed = find_swimmer(key, swimmer_index)
      year = indexed && swimmer_identity(indexed)[:year_of_birth]
      year if year.to_i.positive?
    end

    def relay_skip_reason(result, members)
      reason = if members.empty? then 'no_swimmer_keys_in_laps'
               elsif meeting_date.blank? then 'missing_ages_or_meeting_date'
               else 'unresolved_swimmer_yob'
               end
      { scope: 'relay_result', reason:, printed: result['category'], swimmers: members }
    end

    def find_swimmer(key, index)
      return index[:exact][key] if index[:exact].key?(key)

      normalized = normalized_identity_from_key(key)
      candidates = index[:normalized][normalized]
      return candidates.first if candidates&.one?

      # Fallback: try name-only match (without YOB) for keys with missing YOB
      name_only = normalized_name_from_key(key)
      name_candidates = index[:name_only][name_only]
      name_candidates&.one? ? name_candidates.first : nil
    end

    def key_offset(key)
      parts = key.to_s.split('|')
      parts.first.to_s.match?(/\A[MF]\z/i) || parts.first.to_s.empty? ? 1 : 0
    end

    def normalized_identity_from_key(key)
      parts = key.to_s.split('|')
      offset = key_offset(key)
      normalized_identity(parts[offset], parts[offset + 1], parts[offset + 2])
    end

    def normalized_name_from_key(key)
      parts = key.to_s.split('|')
      offset = key_offset(key)
      normalized_identity(parts[offset], parts[offset + 1], nil)
    end

    def normalized_identity(last_name, first_name, year_of_birth)
      [last_name, first_name, year_of_birth].map { |value| normalize_text(value) }.join('|')
    end

    def normalize_text(value)
      I18n.transliterate(value.to_s).strip.squeeze(' ').upcase
    end

    def normalize_gender(value)
      code = value.to_s.strip.upcase
      return 'M' if code.start_with?('M')
      return 'F' if code.start_with?('F')
      return 'X' if code.start_with?('X')

      nil
    end

    def skip_reason(identity, scope)
      {
        scope: scope,
        swimmer: identity[:key],
        reason: 'missing_year_gender_or_meeting_date'
      }
    end

    def replace_source_atomically(source_data)
      temporary_path = "#{source_path}.tmp-#{Process.pid}-#{SecureRandom.hex(6)}"
      backup_path = next_backup_path
      source_moved = false

      begin
        File.write(temporary_path, JSON.pretty_generate(source_data))
        File.rename(source_path, backup_path)
        source_moved = true
        File.rename(temporary_path, source_path)
        backup_path
      rescue StandardError
        FileUtils.rm_f(temporary_path)
        FileUtils.mv(backup_path, source_path) if source_moved && !File.exist?(source_path) && File.exist?(backup_path)
        raise
      end
    end

    def next_backup_path
      base = source_path.delete_suffix('.json')
      candidate = "#{base}.orig.json"
      return candidate unless File.exist?(candidate)

      index = 2
      loop do
        candidate = "#{base}.orig-#{index}.json"
        return candidate unless File.exist?(candidate)

        index += 1
      end
    end
  end
end

# frozen_string_literal: true

module DataFix
  # RelayNamesBuilder: rebuilds the relay leg swimmer name lookup from the
  # source JSON when relay-swimmer rows are missing from staging.
  class RelayNamesBuilder
    # @param source_resolver [SourceResolver] resolver instance holding the
    #   parsed source JSON memo for this request
    def initialize(source_resolver = SourceResolver.new)
      @source_resolver = source_resolver
    end

    # Build relay swimmer name lookup from source data
    # Returns: {mrr_import_key => {relay_order => {name: ..., key: ...}}}
    #
    # The staged keys are "<session>-<event code>-<category>-<gender>/<team>-<time>" (LT4: event code with the S / M
    # relay prefix, "#2", "#3"... appended to the second and later relays of a team with the same time and program),
    # LT2 keys have no prefix. A source relay is matched to the staged keys by event, team and time (never by
    # category or gender, which the build may have resolved differently from the source); the relays with the same
    # event, team and time take the matching keys in source order; a team printed two ways is matched under its
    # canonical name (F5, 0.20.36: DataFix::TeamAliases of the Phase 2 file). Display only.
    def build_from_source(source_path, relay_import_keys)
      return {} unless File.exist?(source_path)
      return {} if relay_import_keys.blank?

      source_data = @source_resolver.parsed_source_json(source_path)
      @team_aliases = team_aliases_for(source_path)
      result = {}
      claimed = Set.new

      source_relay_rows(source_data).each do |event_code, row|
        key = staged_key_for(relay_import_keys, claimed, event_code, row)
        next unless key

        claimed << key
        result[key] = leg_names(row)
      end

      result
    rescue StandardError => e
      Rails.logger.error("[DataFix::RelayNamesBuilder] Error building relay swimmer names: #{e.message}")
      {}
    end

    private

    # { alias key => canonical key } of the Phase 2 teams next to +source_path+ ({} without a Phase 2 file).
    def team_aliases_for(source_path)
      phase2_path = @source_resolver.default_phase_path_for(source_path, 2)
      return {} unless File.exist?(phase2_path)

      DataFix::TeamAliases.aliases(PhaseFileManager.new(phase2_path).data&.dig('teams'))
    end

    # [[normalized event code, relay row], ...] of the LT2 sections and the LT4 events, in source order.
    def source_relay_rows(source_data)
      rows = []
      Array(source_data['sections']).each do |section|
        code = event_code_of(section['event_length'] || section['distance'], section['event_stroke'] || section['stroke'])
        Array(section['rows']).each { |row| rows << [code, row] if row.is_a?(Hash) && row['relay'] && code }
      end
      Array(source_data['events']).each do |event|
        next unless event.is_a?(Hash) && event['relay'] == true

        code = event_code_of(event['distance'] || event['distanceInMeters'] || event['eventLength'],
                             event['stroke'] || event['style'] || event['eventStroke'])
        Array(event['results']).each { |row| rows << [code, row] if row.is_a?(Hash) && code }
      end
      rows
    end

    def event_code_of(distance, stroke)
      return nil if distance.blank? || stroke.blank?

      "#{distance}#{stroke}".upcase.gsub(/[^A-Z0-9]/, '')
    end

    # The first not yet claimed staged key (base key before its "#n" suffix) of the same event, team and time.
    def staged_key_for(relay_import_keys, claimed, event_code, row)
      team = (row['team'] || row['team_name'] || row['teamName']).to_s.strip
      team = (@team_aliases || {}).fetch(team, team)
      tail = "/#{team}-#{row['timing'] || '0'}"
      event_pattern = /\A\d+-[SM]?#{Regexp.escape(event_code)}-/
      relay_import_keys.select { |key| claimed.exclude?(key) && key.match?(event_pattern) && key.sub(/#\d+\z/, '').end_with?(tail) }
                       .min_by { |key| key[/#(\d+)\z/, 1].to_i }
    end

    # {relay_order => {'name', 'key'}} of the legs of a source relay row.
    def leg_names(row)
      Array(row['laps']).each_with_index.with_object({}) do |(lap, idx), names|
        parts = (lap['swimmer'] || '').split('|')
        if parts.size >= 5
          last_name, first_name, year = parts[1..3]
        elsif parts.size >= 4
          last_name, first_name, year = parts[0..2]
        else
          next
        end
        names[idx + 1] = { 'name' => "#{first_name} #{last_name}".strip, 'key' => "#{last_name}|#{first_name}|#{year}" }
      end
    end
  end
end

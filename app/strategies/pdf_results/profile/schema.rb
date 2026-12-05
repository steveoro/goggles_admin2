# frozen_string_literal: true

module PdfResults
  class Profile
    #
    # = PdfResults::Profile::Schema
    #
    # The closed schema of a layout profile (see Profile): every key a profile may hold, with its type. A key the schema
    # does not list, a value of the wrong type, a regexp that does not compile or a missing required key raises
    # Profile::Invalid naming the key path ('header.labels.POS.colour').
    #
    # Node types: a Hash (closed object: key => node), [:list, node], [:enum, values], :string, :integer (positive),
    # :regexp (a String compiling to a Regexp), :field (one of FIELDS), :fields (a field or a list of fields),
    # :labels (label => field, or label => { field:, align: }), :section ({ match: 'event_title' | regexp }).
    #
    module Schema
      FIELDS = %w[rank lane heat heat_rank name relay_name team year nation category nation_or_category timing score
                  badge_code ignore].freeze

      TREE = {
        'id' => :string, 'name' => :string, 'version' => :integer,
        'detect' => { 'header_labels' => [:list, :string], 'page_text' => [:list, :regexp], 'footer_text' => [:list, :regexp] },
        'meeting' => { 'name_lines' => :integer, 'pool' => :regexp, 'place_date' => :regexp },
        'header' => { 'labels' => :labels, 'lap_labels' => :regexp },
        'sections' => { 'event' => :section, 'category' => :section, 'heat' => :section, 'unranked' => :section },
        'ignore' => [:list, :regexp],
        'record' => {
          'anchor' => :fields, 'status_in' => :fields,
          'continuation' => { 'laps' => [:enum, %w[delta_row]], 'text' => [:enum, %w[append]], 'note' => [:enum, %w[dsq_reason]] }
        },
        'relay' => { 'when' => { 'header_has' => :string }, 'swimmer_rows' => { 'count' => :integer, 'fields' => :fields } },
        'defaults' => {
          'gender' => [:enum, %w[from_event_or_category from_category none]],
          'category' => [:enum, %w[from_row_or_section from_row none]]
        }
      }.freeze

      REQUIRED = %w[id name version detect header record].freeze
      LABEL_KEYS = %w[field align].freeze
      ALIGNS = %w[left right].freeze

      module_function

      # Raises Profile::Invalid unless +hash+ (string or symbol keys) fits the schema; returns it with string keys.
      def validate!(hash)
        data = stringify(hash)
        raise Invalid, 'a profile must be a mapping' unless data.is_a?(Hash)

        missing = REQUIRED - data.keys
        raise Invalid, "missing key(s): #{missing.join(', ')}" if missing.any?

        check(data, TREE, [])
        data
      end

      def stringify(value)
        case value
        when Hash then value.to_h { |key, item| [key.to_s, stringify(item)] }
        when Array then value.map { |item| stringify(item) }
        when Symbol then value.to_s
        else value
        end
      end

      def check(value, node, path)
        case node
        when Hash then check_object(value, node, path)
        when Array then node.first == :list ? check_list(value, node.last, path) : check_enum(value, node.last, path)
        else send(:"check_#{node}", value, path)
        end
      end

      def check_object(value, node, path)
        fail!(path, 'must be a mapping') unless value.is_a?(Hash)
        value.each do |key, item|
          fail!(path + [key], 'is not a profile key') unless node.key?(key)
          check(item, node[key], path + [key])
        end
      end

      def check_list(value, node, path)
        fail!(path, 'must be a list') unless value.is_a?(Array)
        value.each_with_index { |item, index| check(item, node, path + [index.to_s]) }
      end

      def check_enum(value, values, path)
        fail!(path, "must be one of #{values.join(', ')}") unless values.include?(value)
      end

      def check_string(value, path)
        fail!(path, 'must be a non-empty string') unless value.is_a?(String) && !value.strip.empty?
      end

      def check_integer(value, path)
        fail!(path, 'must be a positive integer') unless value.is_a?(Integer) && value.positive?
      end

      def check_regexp(value, path)
        check_string(value, path)
        Regexp.new(value)
      rescue RegexpError => e
        fail!(path, "is not a valid regexp (#{e.message})")
      end

      def check_field(value, path)
        fail!(path, "must be one of the fields #{FIELDS.join(', ')}") unless FIELDS.include?(value)
      end

      def check_fields(value, path)
        value.is_a?(Array) ? check_list(value, :field, path) : check_field(value, path)
      end

      def check_labels(value, path)
        fail!(path, 'must be a non-empty mapping') unless value.is_a?(Hash) && value.any?
        value.each do |label, spec|
          next check_field(spec, path + [label]) unless spec.is_a?(Hash)

          unknown = (spec.keys - LABEL_KEYS).first
          fail!(path + [label, unknown], 'is not a profile key') if unknown
          check_field(spec['field'], path + [label, 'field'])
          check_enum(spec['align'], ALIGNS, path + [label, 'align']) if spec.key?('align')
        end
      end

      def check_section(value, path)
        fail!(path, 'must be a mapping with a match') unless value.is_a?(Hash) && value.key?('match')
        fail!(path + [(value.keys - ['match']).first], 'is not a profile key') if value.keys != ['match']
        check_regexp(value['match'], path + ['match']) unless value['match'] == 'event_title'
      end

      def fail!(path, message)
        raise Invalid, "#{path.empty? ? 'profile' : "'#{path.join('.')}'"} #{message}"
      end

      private_class_method :stringify, :check, :check_object, :check_list, :check_enum, :check_string, :check_integer,
                           :check_regexp, :check_field, :check_fields, :check_labels, :check_section, :fail!
    end
  end
end

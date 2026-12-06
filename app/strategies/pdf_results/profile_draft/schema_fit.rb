# frozen_string_literal: true

module PdfResults
  class ProfileDraft
    #
    # = PdfResults::ProfileDraft::SchemaFit
    #
    # Keeps of a draft only what the profile schema (Profile::Schema::TREE, FIELDS, the enum values) accepts today, so
    # that the draft follows the schema as it grows or changes instead of copying its lists: an unknown key, a field
    # outside FIELDS, an enum value the schema does not list or an empty branch is dropped (and named in +dropped+).
    #
    module SchemaFit
      module_function

      # The fitted copy of +hash+ (string keys); +dropped+ collects the key paths left out.
      def call(hash, dropped = [])
        fit(JSON.parse(hash.to_json), Profile::Schema::TREE, [], dropped)
      end

      # The first value of +values+ the enum at +path+ (key list) of the schema lists, or nil.
      def enum_value(path, *values)
        node = Profile::Schema::TREE.dig(*path)
        allowed = node.is_a?(Array) && node.first == :enum ? node.last : []
        values.find { |value| allowed.include?(value) }
      end

      def fit(value, node, path, dropped)
        case node
        when Hash then fit_object(value, node, path, dropped)
        when Array then node.first == :enum ? fit_enum(value, node.last, path, dropped) : value
        when :field then fit_field(value, path, dropped)
        when :fields then fit_fields(value, path, dropped)
        when :labels then fit_labels(value, path, dropped)
        else value
        end
      end

      def fit_object(value, node, path, dropped)
        return drop(path, dropped) unless value.is_a?(Hash)

        value.each_with_object({}) do |(key, item), result|
          next dropped << (path + [key]).join('.') unless node.key?(key)

          fitted = fit(item, node[key], path + [key], dropped)
          result[key] = fitted unless fitted.nil? || (fitted.respond_to?(:empty?) && fitted.empty?)
        end
      end

      def fit_enum(value, values, path, dropped) = values.include?(value) ? value : drop(path, dropped)

      def fit_field(value, path, dropped) = Profile::Schema::FIELDS.include?(value.to_s) ? value.to_s : drop(path, dropped)

      def fit_fields(value, path, dropped)
        fields = Array(value).map(&:to_s).select { |field| Profile::Schema::FIELDS.include?(field) }
        drop(path, dropped) if fields.size < Array(value).size
        fields.size == 1 && !value.is_a?(Array) ? fields.first : fields
      end

      def fit_labels(value, path, dropped)
        value.each_with_object({}) do |(label, spec), result|
          field = spec.is_a?(Hash) ? spec['field'] : spec
          next drop(path + [label], dropped) unless Profile::Schema::FIELDS.include?(field.to_s)

          result[label] = spec
        end
      end

      def drop(path, dropped)
        dropped << path.join('.')
        nil
      end

      private_class_method :fit, :fit_object, :fit_enum, :fit_field, :fit_fields, :fit_labels, :drop
    end
  end
end

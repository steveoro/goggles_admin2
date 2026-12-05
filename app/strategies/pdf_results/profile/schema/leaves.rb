# frozen_string_literal: true

module PdfResults
  class Profile
    module Schema
      #
      # = PdfResults::Profile::Schema::Leaves
      #
      # The checks of the leaf node types of Schema (enum, string, integer, regexp, field), extended into Schema: each
      # raises Profile::Invalid naming the key path (+path+, an Array of keys) through #fail!.
      #
      module Leaves
        private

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

        def check_label_field(value, path, fields)
          fail!(path, "must be one of the fields #{fields.join(', ')}") unless fields.include?(value)
        end

        def fail!(path, message)
          raise Invalid, "#{path.empty? ? 'profile' : "'#{path.join('.')}'"} #{message}"
        end
      end
    end
  end
end

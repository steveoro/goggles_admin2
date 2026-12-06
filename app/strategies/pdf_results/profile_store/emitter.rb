# frozen_string_literal: true

module PdfResults
  class ProfileStore
    #
    # = PdfResults::ProfileStore::Emitter
    #
    # Writes a validated profile Hash as the compact YAML of the shipped profiles: the top keys in the order of
    # Profile::Schema::TREE, a Hash of scalars (a header label) on one line ('POS: {field: rank}'), a list of scalars on
    # one line when it fits LINE_WIDTH (else one item per line), every string single-quoted unless it is a plain word.
    # The caller checks the round trip (YAML.safe_load of the text gives the Hash back).
    #
    module Emitter
      LINE_WIDTH = 120
      PLAIN = /\A[A-Za-z_][A-Za-z0-9_]*\z/
      # Plain words YAML would read as something else than a String.
      RESERVED = /\A(?:y|n|yes|no|true|false|on|off|null)\z/i

      module_function

      # The YAML text of +hash+ (string keys), with +comment+ lines (Array<String>) on top.
      def call(hash, comment: [])
        lines = comment.map { |text| "# #{text}".rstrip }
        ordered(hash, Profile::Schema::TREE).each { |key, value| lines.concat(node(key, value, 0)) }
        "#{lines.join("\n")}\n"
      end

      # The keys of +hash+ in the order of the schema +tree+ (unknown keys last, as given).
      def ordered(hash, tree)
        return hash.to_a unless tree.is_a?(Hash)

        known = tree.keys.filter_map { |key| [key, hash[key]] if hash.key?(key) }
        known + hash.except(*tree.keys).to_a
      end

      def node(key, value, depth)
        indent = '  ' * depth
        head = "#{indent}#{scalar(key)}:"
        case value
        when Hash then hash_node(head, key, value, depth)
        when Array then list_node(head, value, depth)
        else ["#{head} #{scalar(value)}"]
        end
      end

      def hash_node(head, key, value, depth)
        return ["#{head} #{flow(value)}"] if value.values.all? { |item| scalar?(item) || scalar_list?(item) } && depth.positive? && key != 'labels'

        subtree = depth.zero? ? Profile::Schema::TREE[key] : nil
        [head] + ordered(value, subtree).flat_map { |child, item| node(child, item, depth + 1) }
      end

      def list_node(head, value, depth)
        line = "#{head} #{flow(value)}"
        return [line] if scalar_list?(value) && line.size <= LINE_WIDTH

        [head] + value.map { |item| "#{'  ' * depth}- #{scalar?(item) ? scalar(item) : flow(item)}" }
      end

      def flow(value)
        case value
        when Hash then "{#{value.map { |key, item| "#{scalar(key)}: #{flow(item)}" }.join(', ')}}"
        when Array then "[#{value.map { |item| flow(item) }.join(', ')}]"
        else scalar(value)
        end
      end

      def scalar?(value) = !value.is_a?(Hash) && !value.is_a?(Array)

      def scalar_list?(value) = value.is_a?(Array) && value.all? { |item| scalar?(item) }

      def scalar(value)
        return value.to_s if value.is_a?(Integer) || value == true || value == false
        return 'null' if value.nil?

        text = value.to_s
        return text if text.match?(PLAIN) && !text.match?(RESERVED)
        return text.to_json if text.match?(/[[:cntrl:]]/)

        "'#{text.gsub("'", "''")}'"
      end
    end
  end
end

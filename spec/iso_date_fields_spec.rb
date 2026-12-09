# frozen_string_literal: true

require 'rails_helper'

# = Native date inputs guard (0.20.7) =
#
# The native <input type="date|datetime-local"> fields format their value by the browser language (Chrome ignores
# the page lang): operators got 'mm/dd/yyyy'. Every date or date + time field goes through IsoDateFieldComponent
# ('YYYY-MM-DD', 'YYYY-MM-DD HH:MM'), which is the only place allowed to render the native input (its hidden picker).
RSpec.describe 'Native date inputs' do # rubocop:disable RSpec/DescribeClass
  let(:allowed) { %w[app/components/iso_date_field_component.rb app/components/iso_date_field_component.html.haml] }
  let(:native_date_input) do
    /\b(?:date_field_tag|datetime_field_tag|datetime_local_field_tag|date_field|datetime_field|datetime_local_field)\b|
     type:\s*['"]?(?:date|datetime-local)\b|type=['"](?:date|datetime-local)['"]/x
  end

  it 'renders no native date / datetime input outside IsoDateFieldComponent' do
    offenders = Rails.root.glob('app/{views,components,helpers}/**/*.{haml,erb,rb}').filter_map do |path|
      relative = path.relative_path_from(Rails.root).to_s
      next if allowed.include?(relative)

      lines = path.readlines.each_with_index.filter_map { |line, index| "#{relative}:#{index + 1}" if native_date_input.match?(line) }
      lines.presence
    end
    expect(offenders.flatten).to be_empty, "use IsoDateFieldComponent instead:\n#{offenders.flatten.join("\n")}"
  end
end

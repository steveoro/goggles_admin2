# frozen_string_literal: true

#
# = IsoDateFieldComponent
#
# A date (or date + time) input that always shows and submits ISO values, whatever the browser locale (0.20.7):
# 'YYYY-MM-DD', or 'YYYY-MM-DD HH:MM' (24 h) with +time+. The native <tt>type="date"</tt> / <tt>"datetime-local"</tt>
# inputs format their value by the browser language (Chrome ignores the page +lang+), so operators got 'mm/dd/yyyy'.
#
# Renders a text input (the submitted field: same name and id as the native field it replaces) with an ISO pattern,
# plus a calendar button opening the browser's own picker (a hidden native input without name, see
# iso_date_controller.js, which also normalizes what is typed: '2026-1-5' => '2026-01-05').
#
# == Params:
# - name: field name; id: DOM id (default: the name, sanitized as the Rails tag helpers do)
# - value: a Date, Time, DateTime or String (an ISO String with 'T', seconds or a zone offset is shown as
#   'YYYY-MM-DD HH:MM', the wall clock time as written); nil for an empty field
# - input_class: CSS classes of the text input (String or Array); 'form-control-sm' makes the whole group small,
#   'is-invalid' also marks the wrapper so the caller's sibling '.invalid-feedback' shows
# - time: true for a date + time field
# - required, disabled, autofocus: as the tag helpers
# - data: data attributes of the text input (e.g. Stimulus targets of the caller)
#
class IsoDateFieldComponent < ViewComponent::Base
  DATE_PATTERN = '\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])'
  TIME_PATTERN = "#{DATE_PATTERN} ([01]\\d|2[0-3]):[0-5]\\d".freeze

  # ISO date, optionally followed by a time (separator 'T' or space), seconds, fraction and zone (ignored).
  ISO_VALUE = /\A(?<date>\d{4}-\d{2}-\d{2})(?:[T ](?<hm>\d{2}:\d{2})(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?\z/

  def initialize(name:, value: nil, id: nil, input_class: 'form-control', time: false, required: false, # rubocop:disable Metrics/ParameterLists
                 disabled: false, autofocus: false, data: {})
    super()
    @name = name.to_s
    @value = value
    @id = id
    @input_classes = Array(input_class).flat_map { |css| css.to_s.split }.compact_blank
    @time = time
    @required = required
    @disabled = disabled
    @autofocus = autofocus
    @data = data || {}
  end

  # The value as shown in the field: 'YYYY-MM-DD' or 'YYYY-MM-DD HH:MM' (+time+); unknown Strings stay as they are.
  def display_value
    case @value
    when nil then nil
    when DateTime, Time, ActiveSupport::TimeWithZone then @time ? @value.strftime('%Y-%m-%d %H:%M') : @value.strftime('%Y-%m-%d')
    when Date then @time ? "#{@value.iso8601} 00:00" : @value.iso8601
    else format_string(@value.to_s.strip)
    end
  end

  protected

  attr_reader :name, :time, :required, :disabled, :autofocus

  def field_id
    @id.presence || name.delete(']').gsub(/[^-a-zA-Z0-9:.]/, '_')
  end

  def wrapper_classes
    ['iso-date-field', 'position-relative', ('is-invalid' if @input_classes.include?('is-invalid'))].compact
  end

  def group_classes
    ['input-group', 'flex-nowrap', ('input-group-sm' if @input_classes.include?('form-control-sm'))].compact
  end

  def input_classes = @input_classes.presence || ['form-control']

  def pattern = time ? TIME_PATTERN : DATE_PATTERN

  def max_length = time ? 16 : 10

  def picker_type = time ? 'datetime-local' : 'date'

  def placeholder = t(time ? 'forms.iso_date.placeholder_time' : 'forms.iso_date.placeholder')

  def format_hint = t(time ? 'forms.iso_date.format_hint_time' : 'forms.iso_date.format_hint')

  # Options of the submitted text field.
  def text_field_options
    { id: field_id, class: input_classes, required:, disabled:, autofocus:, placeholder:, pattern:, maxlength: max_length,
      inputmode: 'numeric', autocomplete: 'off', title: format_hint, data: input_data }
  end

  def calendar_button_attributes
    label = t('forms.iso_date.open_calendar')
    { type: 'button', title: label, 'aria-label': label, data: { action: 'iso-date#open' } }
  end

  # The hidden native picker: no name (never submitted), out of the tab order.
  def picker_attributes
    { type: picker_type, tabindex: '-1', 'aria-hidden': 'true', data: { 'iso-date-target': 'picker', action: 'change->iso-date#pick' } }
  end

  # Caller data + the text target and the normalize action (after the caller's own actions, if any).
  def input_data
    data = @data.to_h.transform_keys(&:to_sym)
    data.merge('iso-date-target': 'text', action: [data[:action], 'change->iso-date#normalize'].compact_blank.join(' '))
  end

  private

  def format_string(text)
    match = ISO_VALUE.match(text)
    return text unless match
    return match[:date] unless time

    "#{match[:date]} #{match[:hm] || '00:00'}"
  end
end

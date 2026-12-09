# frozen_string_literal: true

require 'rails_helper'

RSpec.describe IsoDateFieldComponent, type: :component do
  subject(:wrapper) { render_inline(described_class.new(**params)).at_css('.iso-date-field') }

  let(:params) { { name: :header_date, value: '2026-12-09', id: 'meeting_header_date' } }
  let(:text_field) { wrapper.at_css('input[data-iso-date-target="text"]') }
  let(:picker) { wrapper.at_css('input.iso-date-picker') }

  it 'binds the wrapper to the iso-date controller (date only)' do
    expect(wrapper['data-controller']).to eq('iso-date')
    expect(wrapper['data-iso-date-time-value']).to eq('false')
  end

  it 'renders an ISO text field with the given name, id and value' do
    expect(text_field['type']).to eq('text')
    expect(text_field['name']).to eq('header_date')
    expect(text_field['id']).to eq('meeting_header_date')
    expect(text_field['value']).to eq('2026-12-09')
    expect(text_field['pattern']).to eq(described_class::DATE_PATTERN)
    expect(text_field['placeholder']).to eq(I18n.t('forms.iso_date.placeholder'))
    expect(text_field['maxlength']).to eq('10')
    expect(text_field['data-action']).to eq('change->iso-date#normalize')
  end

  it 'adds a calendar button and a hidden native picker that is never submitted' do
    expect(wrapper.at_css('button[data-action="iso-date#open"]')['type']).to eq('button')
    expect(picker['type']).to eq('date')
    expect(picker['name']).to be_nil
    expect(picker['tabindex']).to eq('-1')
    expect(picker['data-action']).to eq('change->iso-date#pick')
  end

  it 'derives the id from the name as the Rails tag helpers do' do
    wrapper = render_inline(described_class.new(name: 'training[training_date]', time: true)).at_css('.iso-date-field')
    expect(wrapper.at_css('input[type="text"]')['id']).to eq('training_training_date')
  end

  context 'with a small, invalid field and caller data' do
    let(:params) do
      { name: :scheduled_date, input_class: ['form-control form-control-sm', 'is-invalid'], required: true,
        data: { 'goggles-cup-target': 'endDateField', action: 'input->other#go' } }
    end

    it 'sizes the group, marks the wrapper invalid and merges the data attributes' do
      expect(wrapper['class']).to include('is-invalid')
      expect(wrapper.at_css('.input-group')['class']).to include('input-group-sm')
      expect(text_field['class']).to include('form-control-sm', 'is-invalid')
      expect(text_field['required']).to be_present
      expect(text_field['data-goggles-cup-target']).to eq('endDateField')
      expect(text_field['data-action']).to eq('input->other#go change->iso-date#normalize')
    end
  end

  context 'with time' do
    let(:params) { { name: 'training[training_date]', value: '2026-10-03T09:30:00.000+01:00', time: true } }

    it 'shows the wall clock time as written, with the date-time pattern and a datetime-local picker' do
      expect(wrapper['data-iso-date-time-value']).to eq('true')
      expect(text_field['value']).to eq('2026-10-03 09:30')
      expect(text_field['pattern']).to eq(described_class::TIME_PATTERN)
      expect(text_field['maxlength']).to eq('16')
      expect(picker['type']).to eq('datetime-local')
    end
  end

  it 'when disabled, renders no calendar button nor picker' do
    wrapper = render_inline(described_class.new(name: :created_at, time: true, disabled: true)).at_css('.iso-date-field')
    expect(wrapper.at_css('input[type="text"]')['disabled']).to be_present
    expect(wrapper.at_css('button')).to be_nil
    expect(wrapper.at_css('.iso-date-picker')).to be_nil
  end

  describe '#display_value' do
    {
      [Date.new(2026, 1, 5), false] => '2026-01-05',
      [Date.new(2026, 1, 5), true] => '2026-01-05 00:00',
      [Time.zone.local(2026, 12, 9, 18, 30, 15), true] => '2026-12-09 18:30',
      [Time.zone.local(2026, 12, 9, 18, 30, 15), false] => '2026-12-09',
      ['2026-12-09T18:30', true] => '2026-12-09 18:30',
      ['2026-12-09 18:30:00Z', true] => '2026-12-09 18:30',
      ['2026-12-09T18:30:00Z', false] => '2026-12-09',
      ['2026-12-09', true] => '2026-12-09 00:00',
      ['09/12/2026', false] => '09/12/2026',
      [nil, false] => nil
    }.each do |(value, time), expected|
      it "shows #{value.inspect} (time: #{time}) as #{expected.inspect}" do
        expect(described_class.new(name: :d, value:, time:).display_value).to eq(expected)
      end
    end
  end
end

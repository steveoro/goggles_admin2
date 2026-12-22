# frozen_string_literal: true

require 'rails_helper'

# (0.20.53) A result PDF of a past season ('<YYYY-MM-DD>-<name>-res.pdf') placed on its meeting: by date, then by a
# shared name word among the meetings of the same date. Never a guess: an unplaced PDF is left alone.
RSpec.describe SeasonBoard::CatchUp::PdfPlacement do
  let(:day) { Date.new(2024, 2, 10) }

  def meeting(id, description, date: day, mir_count: 0, cancelled: false)
    SeasonBoard::DbIndex::MeetingInfo.new(id:, description:, code: "m#{id}", header_date: date, cancelled:, results_acquired: false, manifest: false,
                                          mir_count:, mrr_count: 0)
  end

  # Options: date (default: the day), meeting, fin_event_id, cancelled.
  def calendar(id, name, **options)
    date = options.fetch(:date, day)
    meeting = options[:meeting]
    SeasonBoard::DbIndex::CalendarInfo.new(id:, fin_event_id: options[:fin_event_id], meeting_id: meeting&.id, meeting_code: meeting&.code, meeting_name: name,
                                           meeting_place: nil, scheduled_date: date.iso8601, year: date.year.to_s, month: date.month.to_s,
                                           cancelled: options.fetch(:cancelled, false), results_link: nil, meeting:)
  end

  def place(name, calendars: [], meetings: [])
    db_index = instance_double(SeasonBoard::DbIndex, calendars:, meetings_without_calendar: meetings)
    described_class.new(db_index:).meeting_for("/data/pdfs/232/#{name}")
  end

  it 'places a PDF on the only meeting of its date' do
    lombardia = calendar(1, 'Campionato Regionale Master Lombardia', meeting: meeting(19_001, 'Campionato Regionale Lombardia'), fin_event_id: '150001')
    expect(place('2024-02-10-Campionato_Regionale_Master_Lombardia-res.pdf', calendars: [lombardia]))
      .to eq(meeting_id: 19_001, results: false, cancelled: false, fin_event_id: '150001')
    expect(place('2024-02-10-Trofeo_Sconosciuto-res.pdf', meetings: [meeting(19_002, 'Trofeo Città', mir_count: 120)]))
      .to eq(meeting_id: 19_002, results: true, cancelled: false, fin_event_id: nil)
  end

  it 'places it on a calendar row not imported yet, cancelled ones included (the caller decides)' do
    expect(place('2024-02-10-Regionali_Marche-res.pdf', calendars: [calendar(2, 'Regionali Marche', fin_event_id: '150002', cancelled: true)]))
      .to eq(meeting_id: nil, results: false, cancelled: true, fin_event_id: '150002')
  end

  it 'places it by a shared name word among meetings of the same date' do
    calendars = [calendar(1, 'Campionato Regionale Master Lombardia', fin_event_id: '150001'),
                 calendar(2, 'Campionato Regionale Master Marche', fin_event_id: '150002')]
    expect(place('2024-02-10-Campionato_Regionale_Master_Marche-res.pdf', calendars:)).to include(fin_event_id: '150002')
    expect(place('2024-02-10-Campionato_Regionale_Master_Lombardia-res.pdf', calendars:, meetings: [meeting(19_003, 'Trofeo Nuoto Città')]))
      .to include(fin_event_id: '150001')
  end

  it 'counts a meeting with two calendar rows once' do
    shared = meeting(19_001, 'Campionato Regionale Lombardia')
    expect(place('2024-02-10-Regionali-res.pdf', calendars: [calendar(1, 'Regionali', meeting: shared), calendar(2, 'Regionali', meeting: shared)]))
      .to include(meeting_id: 19_001)
  end

  it 'leaves a PDF it cannot place (no meeting that day, or no shared word)' do
    calendars = [calendar(1, 'Campionato Regionale Master Lombardia'), calendar(2, 'Campionato Regionale Master Marche')]
    expect(place('2024-02-11-Campionato_Regionale_Master_Lombardia-res.pdf', calendars:)).to be_nil
    expect(place('2024-02-10-Trofeo_Master_Campionato-res.pdf', calendars:)).to be_nil
    expect(place('2024-02-10-Lombardia_Marche-res.pdf', calendars:)).to be_nil
    expect(place('Regionali_Lombardia-res.pdf', calendars:)).to be_nil
  end
end

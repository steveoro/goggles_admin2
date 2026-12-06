# frozen_string_literal: true

# = PdfRecordsHelpers
#
# Builders of hand-made PdfResults::Records structures for the LT4 writer / validation specs (include the module
# explicitly). Every value is a String as printed; +grounded: true+ gives a result the Geometry::Word list of all its
# printed values, so that the 'ungrounded' check passes.
module PdfRecordsHelpers
  R = PdfResults::Records

  def pdf_word(text, page: 1, left: 0, top: 0)
    PdfResults::Geometry::Word.new(page:, left:, top:, width: 10, height: 8, text:)
  end

  # Laps from [length, cumulative, delta] triples (nil for a value not printed).
  def pdf_laps(*triples)
    triples.map { |length, timing, delta| R::Lap.new(length:, timing:, delta:) }
  end

  def pdf_member(name, year, gender: nil, category: nil, nation: nil)
    R::RelaySwimmer.new(name:, year:, gender:, category:, nation:)
  end

  def pdf_result(grounded: false, **attrs)
    result = R::Result.new(page: 1, laps: [], swimmers: [], words: [], flags: [], **attrs)
    result.words = pdf_words_for(result) if grounded
    result
  end

  # The words of every printed value of +result+ (one word per whitespace-separated token).
  def pdf_words_for(result)
    printed_values(result).compact.flat_map { |value| value.to_s.split }.each_with_index.map do |text, idx|
      pdf_word(text, page: result.page, left: idx * 12)
    end
  end

  def printed_values(result)
    values = %i[rank status dsq_reason name relay_name year gender nation category team timing score lane heat
                heat_rank badge_code].map { |field| result[field] }
    values += Array(result.laps).flat_map { |lap| [lap.length.to_s, lap.timing, lap.delta] }
    values + Array(result.swimmers).flat_map { |member| [member.name, member.year, member.nation] }
  end

  # An event from its printed title (distance, stroke, gender and relay from PdfResults::Titles.event unless given).
  def pdf_event(title, results, **attrs)
    parsed = PdfResults::Titles.event(title) || {}
    R::Event.new(title:, length: parsed[:length], stroke: parsed[:stroke], gender: parsed[:gender],
                 relay: parsed.fetch(:relay, false), results:, **attrs)
  end

  # +attrs+: any other Records::Document member (meeting, team_rankings, pages, profile_id, profile_version, flags).
  def pdf_document(events:, **attrs)
    defaults = {
      meeting: R::Meeting.new(name: 'Trofeo di Prova', date: '15 marzo 2025', place: 'Nowhere', pool_length: '25'),
      team_rankings: [], pages: [], profile_id: 'test_profile', profile_version: 1, flags: []
    }
    R::Document.new(events:, **defaults, **attrs)
  end

  # A Records::PageStat (100 words, all assigned, 10 anchors and records, profile 'test_profile' unless given).
  def pdf_page(page, **attrs)
    R::PageStat.new(page:, profile_id: 'test_profile', words: 100, assigned_words: 100, anchors: 10, records: 10,
                    **attrs.transform_keys { |key| key == :assigned ? :assigned_words : key })
  end
end

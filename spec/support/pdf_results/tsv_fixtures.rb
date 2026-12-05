# frozen_string_literal: true

# = PdfTsvFixtures
#
# Readers of the pdftotext TSV fixtures (spec/fixtures/pdf_results/tsv, written by `rake pdf_results:fixture`) for the
# RecordReader specs of one PDF family (include the module explicitly). Several names read as one document, in order.
module PdfTsvFixtures
  # The pages (Arrays of Geometry::Word) of the fixtures +names+.
  def tsv_pages(*names)
    names.flat_map { |name| PdfResults::Geometry::WordSource.parse_tsv(Rails.root.join("spec/fixtures/pdf_results/tsv/#{name}.tsv").read) }
  end

  def tsv_lines(name) = PdfResults::Geometry::LineBuilder.call(tsv_pages(name).flatten)

  # The Records::Document of the fixtures +names+ (+options+: RecordReader.call options).
  def tsv_document(*names, **options) = PdfResults::RecordReader.call(tsv_pages(*names), **options)

  def tsv_results(document) = document.events.flat_map(&:results)

  # The result whose swimmer name, relay name or (relay) team is +name+.
  def tsv_result(document, name) = tsv_results(document).find { |result| [result.name, result.relay_name, result.team].include?(name) }

  # [[length, timing, delta, solved], ...]
  def tsv_laps(result) = result.laps.map { |lap| [lap.length, lap.timing, lap.delta, lap.solved] }

  # The LT4 Hash of +document+ (season 242 of the test DB, its categories).
  def tsv_lt4(document)
    season = GogglesDb::Season.find(242)
    PdfResults::Lt4Writer.call(document, season_id: season.id, categories: PdfResults::CategoriesCache.cached_for(season), fallback_date: '2025-03-15')
  end
end

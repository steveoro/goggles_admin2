# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::CrawlComparison
  #
  # Read-only report "PDF against crawl" (rake pdf_results:compare_crawl): the results of a PDF LT4 compared with a crawl
  # LT4 of the same meeting, on PdfResults::Scoring (the PDF the candidate, the crawl the truth: results paired by
  # swimmer name prefix and year, relays by relay name or team, events by code alone).
  #
  # Report:
  # - +rows+: { 'Individual results' / 'Relays' => { pdf:, crawl:, paired:, only_pdf:, only_crawl: } };
  # - +fields+: { label => { compared:, equal:, different:, crawl_empty: } } over the pairs (+crawl_empty+: the crawl has
  #   no value where the PDF has one: not compared);
  # - +differences+: [{ field:, who:, item:, pdf:, crawl: }] (+item+: the lap, "lap 100", for a lap; times as printed);
  # - +only_pdf+, +only_crawl+: the labels of the rows of one side only;
  # - +notes+: a field the crawl leaves empty in every pair, the event codes whose genders differ (the FICR crawl files
  #   a mixed event as 'X' where the PDF prints one event per gender).
  #
  class CrawlComparison
    # The Scoring measures shown as fields, by label (name prefix, the pairing rule, and DSQ recall, a part of DSQ, left
    # out).
    FIELDS = { final_time: 'time', category: 'category', rank: 'rank', gender: 'gender', team: 'team', name_exact: 'name',
               dsq: 'DSQ', laps: 'laps', relay_time: 'relay time' }.freeze
    # A crawl lap the PDF lacks (laps recall) is a lap difference.
    DIFFERENCE_FIELDS = FIELDS.merge(laps_recall: 'laps').freeze
    ROWS = { 'Individual results' => %i[result_recall extra_results], 'Relays' => %i[relay_recall relay_extra] }.freeze

    Report = Data.define(:rows, :fields, :differences, :only_pdf, :only_crawl, :notes)

    # +pdf_lt4+, +crawl_lt4+: parsed LT4 hashes (string keys).
    def self.call(pdf_lt4, crawl_lt4) = new(pdf_lt4, crawl_lt4).call

    def initialize(pdf_lt4, crawl_lt4)
      @pdf = pdf_lt4
      @crawl = crawl_lt4
    end

    def call
      scoring = Scoring.call(@pdf, @crawl, limit: nil)
      fields = FIELDS.to_h { |measure, label| [label, field_stat(scoring[:measures][measure])] }
      Report.new(rows: rows(scoring[:measures]), fields:, differences: differences(scoring[:mismatches]),
                 only_pdf: scoring[:extra], only_crawl: scoring[:missing], notes: empty_notes(fields) + gender_notes)
    end

    private

    def rows(measures)
      ROWS.transform_values do |(recall, extra)|
        paired = measures[recall][:matched]
        crawl = measures[recall][:total]
        { pdf: measures[extra][:total], crawl:, paired:, only_pdf: measures[extra][:matched], only_crawl: crawl - paired }
      end
    end

    def field_stat(stat)
      { compared: stat[:total], equal: stat[:matched], different: stat[:total] - stat[:matched], crawl_empty: stat[:no_truth] }
    end

    def differences(mismatches)
      mismatches.filter_map do |mismatch|
        field = DIFFERENCE_FIELDS[mismatch[:measure]]
        next unless field

        item = mismatch[:field] if mismatch[:field].start_with?('lap ')
        { field:, who: mismatch[:who], item:, pdf: shown(mismatch[:candidate], mismatch[:field]),
          crawl: shown(mismatch[:truth], mismatch[:field]) }
      end
    end

    # A time (hundredths, Scoring::Entries.norm_timing) as printed: "18'00.01", "34.20"; any other value as it is.
    def shown(value, field)
      return value unless value.is_a?(Integer) && (field == 'timing' || field.start_with?('lap '))

      minutes, rest = value.divmod(6000)
      seconds, hundredths = rest.divmod(100)
      return format('%<seconds>d.%<hundredths>02d', seconds:, hundredths:) if minutes.zero?

      format("%<minutes>d'%<seconds>02d.%<hundredths>02d", minutes:, seconds:, hundredths:)
    end

    def empty_notes(fields)
      fields.filter_map do |label, stat|
        "#{label}: the crawl has none in any pair (the PDF has one in #{stat[:crawl_empty]})" if stat[:compared].zero? && stat[:crawl_empty].positive?
      end
    end

    def gender_notes
      pdf = genders(@pdf)
      crawl = genders(@crawl)
      (pdf.keys & crawl.keys).filter_map do |code|
        "#{code}: PDF #{pdf[code].join(', ')} / crawl #{crawl[code].join(', ')}" if pdf[code] != crawl[code]
      end
    end

    # { event code => the genders of its events, sorted } (codes as Scoring::Entries.event_code reads them).
    def genders(lt4)
      Array(lt4['events']).group_by { |event| Scoring::Entries.event_code(event) }
                          .transform_values { |events| events.map { |event| event['eventGender'].to_s.strip.upcase }.uniq.sort }
    end
  end
end

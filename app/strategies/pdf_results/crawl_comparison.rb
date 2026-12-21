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
  # - +fields+: { label => { compared:, equal:, different:, pdf_empty:, crawl_empty: } } over the pairs (+compared+: both
  #   sides have a value; +pdf_empty+ / +crawl_empty+: only the other side has one, not compared: a FICR riepilogo prints
  #   no category rank, a FICR crawl no rank at all; laps count laps, not pairs, a lap of one side only included);
  #   two names equal by DbComparison::Names.match_one (a FICR name cut at 15+ characters, or on a word boundary) are
  #   equal;
  # - +differences+: [{ field:, who:, item:, pdf:, crawl: }], the pairs compared that differ (+item+: the lap, "lap 100",
  #   for a lap; times as m'ss.hh);
  # - +only_pdf+, +only_crawl+: the labels of the rows of one side only;
  # - +notes+: a field one side leaves empty in every pair, the event codes whose genders differ (the FICR crawl files
  #   a mixed event as 'X' where the PDF prints one event per gender; events with results only, a code noted only
  #   when both sides print a gender).
  #
  # The crawl must hold results (.results?): pdf_results:compare_crawl refuses a manifest LT4 or an LT2 file.
  #
  class CrawlComparison
    # The Scoring measures shown as fields, by label (name prefix, the pairing rule, and DSQ recall, a part of DSQ, left
    # out).
    FIELDS = { final_time: 'time', category: 'category', rank: 'rank', gender: 'gender', team: 'team', name_exact: 'name',
               dsq: 'DSQ', laps: 'laps', relay_time: 'relay time' }.freeze
    # A crawl lap the PDF lacks (laps recall: never in the laps measure) counts as a lap the PDF leaves empty.
    PDF_EMPTY_ALSO = { laps: :laps_recall }.freeze
    ROWS = { 'Individual results' => %i[result_recall extra_results], 'Relays' => %i[relay_recall relay_extra] }.freeze

    Report = Data.define(:rows, :fields, :differences, :only_pdf, :only_crawl, :notes)
    # Raised with every change of what the report counts: the Step 1 card (DataFix::CrawlComparisonSummary) caches the
    # report under it. 2: 0.20.37 (cut names equal, laps of the PDF only counted, gender notes); 3: 0.20.45 (the laps
    # note, raised in 0.20.50).
    REPORT_VERSION = 3

    # +pdf_lt4+, +crawl_lt4+: parsed LT4 hashes (string keys).
    def self.call(pdf_lt4, crawl_lt4) = new(pdf_lt4, crawl_lt4).call

    # True when +lt4+ (parsed JSON) is an LT4 with at least one result, individual or relay.
    def self.results?(lt4)
      lt4.is_a?(Hash) && Array(lt4['events']).any? { |event| event.is_a?(Hash) && Array(event['results']).any? }
    end

    def initialize(pdf_lt4, crawl_lt4)
      @pdf = pdf_lt4
      @crawl = crawl_lt4
    end

    def call
      scoring = Scoring.call(@pdf, @crawl, limit: nil)
      compared = compared_mismatches(scoring[:mismatches])
      fields = FIELDS.to_h { |measure, label| [label, field_stat(measure, scoring[:measures][measure])] }
      Report.new(rows: rows(scoring[:measures]), fields:, differences: differences(compared),
                 only_pdf: scoring[:extra], only_crawl: scoring[:missing], notes: empty_notes(fields) + gender_notes)
    end

    private

    # The mismatches that are differences: the cut names (counted in @same_names) and the ones whose PDF side is
    # empty (counted per measure in @pdf_empty) are taken out.
    def compared_mismatches(mismatches)
      same_names, rest = mismatches.partition { |mismatch| same_name?(mismatch) }
      @same_names = same_names.size
      blank, compared = rest.partition { |mismatch| blank?(mismatch[:candidate]) }
      @pdf_empty = blank.pluck(:measure).tally
      compared
    end

    def rows(measures)
      ROWS.transform_values do |(recall, extra)|
        paired = measures[recall][:matched]
        crawl = measures[recall][:total]
        { pdf: measures[extra][:total], crawl:, paired:, only_pdf: measures[extra][:matched], only_crawl: crawl - paired }
      end
    end

    def blank?(value) = value.nil? || value == ''

    # A name pair Scoring counts as different (exact) that compare_db would count as the same
    # (DbComparison::Names.match_one: a cut name, or two names equal apart from spaces, "DE LUCA" / "DELUCA").
    def same_name?(mismatch)
      mismatch[:measure] == :name_exact && !DbComparison::Names.match_one(mismatch[:truth], mismatch[:candidate]).nil?
    end

    # The stat of a field; the pairs whose PDF side is empty (Scoring counts them as mismatches) are taken out of it.
    def field_stat(measure, stat)
      own = @pdf_empty.fetch(measure, 0)
      compared = stat[:total] - own
      equal = stat[:matched] + (measure == :name_exact ? @same_names : 0)
      { compared:, equal:, different: compared - equal,
        pdf_empty: own + @pdf_empty.fetch(PDF_EMPTY_ALSO[measure], 0), crawl_empty: stat[:no_truth] }
    end

    def differences(mismatches)
      mismatches.filter_map do |mismatch|
        field = FIELDS[mismatch[:measure]]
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
      fields.select { |_label, stat| stat[:compared].zero? }.flat_map do |label, stat|
        { 'crawl' => [stat[:crawl_empty], 'PDF'], 'PDF' => [stat[:pdf_empty], 'crawl'] }.filter_map do |side, (count, other)|
          "#{label}: the #{side} has none in any pair (the #{other} has #{counted(label, count)})" if count.positive?
        end
      end
    end

    # (0.20.45) "one in <n>" pairs; for the laps, which count laps, "<n> lap(s)".
    def counted(label, count) = label == FIELDS[:laps] ? "#{count} #{'lap'.pluralize(count)}" : "one in #{count}"

    # The codes whose printed genders differ, among those both sides print a gender for (a FIN or FICR riepilogo prints
    # none).
    def gender_notes
      pdf = genders(@pdf)
      crawl = genders(@crawl)
      (pdf.keys & crawl.keys).filter_map do |code|
        next if pdf[code].empty? || crawl[code].empty? || pdf[code] == crawl[code]

        "#{code}: PDF #{pdf[code].join(', ')} / crawl #{crawl[code].join(', ')}"
      end
    end

    # { event code => the genders printed on its events with results, sorted } (codes as Scoring::Entries.event_code
    # reads them).
    def genders(lt4)
      Array(lt4['events']).select { |event| Array(event['results']).any? }
                          .group_by { |event| Scoring::Entries.event_code(event) }
                          .transform_values { |events| events.map { |event| event['eventGender'].to_s.strip.upcase }.reject(&:empty?).uniq.sort }
    end
  end
end

# frozen_string_literal: true

module PdfResults
  class ProfileDraft
    #
    # = PdfResults::ProfileDraft::Furniture
    #
    # The page furniture of a PDF and what the draft makes of it:
    # - furniture: a line printed (modulo its numbers: Patterns.key) on at least MIN_PAGE_SHARE of the pages (two at
    #   least), once per page, above the table header or below the last result row of the page;
    # - detect: +footer_text+ from the furniture line with a page number ('Page 1', 'Foglio n. 9'), else one naming the
    #   software ('Elaborazione dati a cura...', its first words only: its end may name the meeting), else the first
    #   words of such a credit line of the first page; +page_text+ from a
    #   furniture line naming the page ('Risultati', 'Riepilogo'). A line that a known profile already detects is never
    #   used (it would not tell the two families apart);
    # - meeting: the name lines (the first lines of page 1 above the header that are nothing else, two at most) and the
    #   place and date line (the first line of page 1, or furniture line, where Titles.meeting_date reads a date, cut
    #   at its separator);
    # - ignore: the other furniture lines, the noise lines (Noise: publication stamps, page numbers, legends) and the
    #   credit and page-name lines of page 1, each as an anchored regexp modulo its numbers.
    #
    class Furniture
      MIN_PAGE_SHARE = 0.5
      ONCE_SHARE = 0.8
      MAX_NAME_LINES = 2
      SEPARATORS = [' | ', ' --- ', ', ', ' - ', ' / '].freeze

      Scan = Data.define(:detect, :meeting, :ignore, :notes)

      # - lines_by_page: Array<Array<Geometry::Line>>; header_lines: the header lines (HeaderScan);
      # - other: a predicate telling a line read by a section rule or as an event title;
      # - known_profiles: the profiles whose detection patterns must not be reused.
      def initialize(lines_by_page, header_lines:, other:, known_profiles: [])
        @lines_by_page = lines_by_page
        @headers = header_lines.to_set
        @other = other
        @known = known_profiles.flat_map { |profile| profile.footer_text + profile.page_text }
      end

      def call
        notes = []
        furniture = furniture_keys
        footer = footer_source(furniture)
        notes << 'no footer or credit line found: detection relies on the page text and the header labels' unless footer
        page_text = page_text_source(furniture)
        place = place_date(furniture)
        names = name_lines(place&.last)
        detect = { 'footer_text' => [footer].compact, 'page_text' => [page_text].compact }.compact_blank
        meeting = { 'name_lines' => names.size, 'pool' => pool_source, 'place_date' => place&.first }.compact_blank
        Scan.new(detect:, meeting:, ignore: ignore_sources(furniture, names, place&.last), notes:)
      end

      private

      def pages = @lines_by_page.size

      def first_page = @lines_by_page.first || []

      # Lines that are never furniture: headers, result rows, sections and titles, lines with a timing or a year (but
      # the place and date line, +dated+).
      def candidate?(line, dated: false)
        !(@headers.include?(line) || RankLines.row?(line) || @other.call(line) ||
          line.words.any? { |word| (dated ? %i[timing] : %i[timing year]).include?(Tokens.type_of(word.text)) })
      end

      # { key => [Line, ...] } of the furniture lines (one sample line per page).
      def furniture_keys
        return {} if pages < 2

        found = Hash.new { |hash, key| hash[key] = [] }
        @lines_by_page.each do |lines|
          margin_lines(lines).group_by { |line| Patterns.key(line.text) }.each { |key, group| found[key] << group }
        end
        found.select { |_key, groups| furniture?(groups) }.transform_values { |groups| groups.map(&:first) }
      end

      def furniture?(groups)
        groups.size >= [2, (MIN_PAGE_SHARE * pages).ceil].max && groups.count { |group| group.size == 1 } >= ONCE_SHARE * groups.size
      end

      # The candidate lines of a page above its first header line or below its last result row.
      def margin_lines(lines)
        candidates = lines.select { |line| candidate?(line) }
        band = table_band(lines)
        band ? candidates.reject { |line| line.center_y.between?(*band) } : candidates
      end

      # [top, bottom] of the table of a page (its first header line, its last result row), or nil.
      def table_band(lines)
        top = lines.select { |line| @headers.include?(line) }.map(&:center_y).min
        bottom = lines.select { |line| RankLines.row?(line) }.map(&:center_y).max
        [top, bottom] if top && bottom
      end

      # The footer signature: a furniture line with a page number, else a credit line (furniture first, then page 1).
      def footer_source(furniture)
        lines = furniture.values.map(&:first).reject { |line| known?(line.text) }
        numbered = lines.select { |line| line.text.match?(Dictionary::PAGE_NUMBER_WORDS) }.max_by(&:center_y)
        return Patterns.line(numbered.text) if numbered

        credit = credit_line(lines)
        credit && Patterns.prefix(credit.text)
      end

      # The lowest credit line among the furniture +lines+, else the first credit line of page 1 no known profile reads.
      def credit_line(lines)
        lines.select { |line| credit?(line) }.max_by(&:center_y) ||
          first_page.find { |line| candidate?(line) && credit?(line) && !known?(line.text) }
      end

      def credit?(line) = line.text.match?(Dictionary::CREDIT_WORDS)

      def page_text_source(furniture)
        line = furniture.values.map(&:first).find { |sample| sample.text.match?(Dictionary::PAGE_WORDS) && !known?(sample.text) }
        line && Patterns.line(line.text)
      end

      def known?(text) = @known.any? { |pattern| Profile.match(pattern, text) }

      # [regexp source, the line] of the place and date line, or nil: a line of page 1, else a furniture line (never a
      # line of another page, where a row printed over the furniture may read as one: Flegreo), with a date (its year
      # may be missing: 'Centro Federale di Napoli | 22 Novembre').
      def place_date(furniture)
        (first_page + furniture.values.map(&:first)).uniq.each do |line|
          separator = place_separator(line)
          next unless separator

          source = "^(?<place>[^#{Patterns.escape(separator.strip[0])}]+?)#{Patterns.escape(separator)}(?<date>.*\\d.*)$"
          return safe_place?(source) ? [source, line] : nil
        end
        nil
      end

      # The separator between the place and the date of +line+, or nil when it is no place and date line.
      def place_separator(line)
        return unless candidate?(line, dated: true) && !skipped_top?(line) && dated?(line.text)

        SEPARATORS.find { |separator| line.text.include?(separator) }
      end

      def dated?(text) = Titles.meeting_date(text) || Titles.meeting_date("#{text} #{Date.current.year}")

      # The place regexp may match furniture only, never a row or a header line.
      def safe_place?(source)
        regexp = Regexp.new(source)
        @lines_by_page.flatten.none? { |line| !candidate?(line, dated: true) && regexp.match?(line.text) }
      end

      # The pool length regexp source (one of Dictionary::POOL_SOURCES) matching a line of page 1, or nil.
      def pool_source
        Dictionary::POOL_SOURCES.find { |source| first_page.any? { |line| Regexp.new(source).match?(line.text) } }
      end

      # The meeting name lines of page 1: the first lines above the header that are nothing else (two at most).
      def name_lines(place)
        names = []
        first_page.each do |line|
          break if @headers.include?(line) || RankLines.row?(line) || line == place || names.size == MAX_NAME_LINES
          next if !candidate?(line, dated: true) || skipped_top?(line)

          names << line
        end
        names
      end

      def skipped_top?(line)
        line.text.match?(Dictionary::PAGE_WORDS) || credit?(line) || line.text.match?(Dictionary::PAGE_NUMBER_WORDS) ||
          line.text.match?(Dictionary::NOISE_WORDS) || line.text.match?(%r{\A[\d/.:\s-]+\z})
      end

      # Ignored lines: furniture (but the meeting lines), noise lines, page 1 credit / page-name / date-only lines.
      def ignore_sources(furniture, names, place)
        kept = (names + [place]).compact.map { |line| Patterns.key(line.text) }
        noise = Noise.lines(@lines_by_page.flatten.select { |line| candidate?(line) })
        lines = furniture.except(*kept).values.map(&:first) + noise + top_lines(names, place)
        lines.map { |line| Patterns.line(line.text) }.uniq + Noise.legend_sources(@lines_by_page.flatten, headers: @headers)
      end

      # The credit, page-name and date-only lines of page 1 (the meeting lines apart).
      def top_lines(names, place)
        first_page.select { |line| candidate?(line) && names.exclude?(line) && line != place && skipped_top?(line) }
      end
    end
  end
end

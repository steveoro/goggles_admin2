# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::SourceProbe
  #
  # Reads the facts the Season board needs from a JSON source file:
  # FIN event id (from the top-level 'meetingURL'/'manifestURL'), 'meeting_only' flag and
  # whether the file carries results.
  #
  # Files up to FULL_PARSE_MAX_BYTES are parsed in full when +full+ is requested (using
  # DataFix::SourceResolver#parsed_source_json & #source_result_free?); otherwise, only
  # bounded head/tail reads are used (URLs are near the top, '_meta' near the bottom),
  # and a large file is assumed to carry results unless flagged as 'meeting_only'
  # (a result-free source is never that large).
  #
  # 0.10.104: two more facts for the clean-ups (SeasonBoard::RedundantFiles never moves such a file), the others are
  # left as they were (the board states of these files do not change):
  # - unparsable: the full parse failed (a truncated or half-written file): its FIN id still comes from the head, but
  #   whether it carries results is unknown (has_results stays false, as before);
  # - pdf_derived: an LT2 written by the PDF scan (PdfResults::L2Converter): some section carries its 'ranking' or
  #   'stats' flag (its 'meetingURL' is empty, so it has a FIN id only when someone typed one in); or an LT4 written by
  #   the coordinate-based extraction (PdfResults::Extraction: '_meta.source' == 'pdf_profile', found in the tail of a
  #   large file).
  #
  # 0.20.30: a provider crawl (FICR, Go&Swim) started for a board row carries the row's FIN event id as
  # '_meta.fin_event_id' (written by the crawler, or by Sources::CrawlLink): it is the FIN id of the file when its URLs
  # carry none (found in the head or in the tail of a large file). provider: the site of its 'meetingURL'
  # (Sources::CrawlKinds.provider_of: 'fin_meeting', 'microplus', 'ficr', 'goandswim'), nil when unknown.
  #
  class SourceProbe
    FULL_PARSE_MAX_BYTES = 1024 * 1024
    CHUNK_BYTES = 64 * 1024

    URL_REGEXP_TEMPLATE = '"%s"\s*:\s*"((?:[^"\\\\]|\\\\.)*)"'
    MEETING_ONLY_REGEXP = /"meeting_only"\s*:\s*true/
    PDF_PROFILE_REGEXP = /"source"\s*:\s*"#{PdfResults::Lt4Writer::SOURCE}"/
    LINKED_ID_REGEXP = /"fin_event_id"\s*:\s*"?(\d+)"?/
    EMPTY_FACTS = { fin_event_id: nil, meeting_only: false, has_results: false, unparsable: false, pdf_derived: false, provider: nil }.freeze

    def initialize(source_resolver: DataFix::SourceResolver.new)
      @source_resolver = source_resolver
    end

    # Layout type detected from the content (2 when unknown).
    def layout_type(path)
      @source_resolver.detect_layout_type_from_content(path)
    end

    # Returns { fin_event_id: String|nil, meeting_only: bool, has_results: bool, unparsable: bool, pdf_derived: bool,
    # provider: String|nil }.
    # With full: false, has_results is always false (not inspected).
    def call(path, full:)
      size = File.size(path)
      return probe_parsed(path) if full && size <= FULL_PARSE_MAX_BYTES

      head, tail = read_head_and_tail(path, size)
      meeting_only = MEETING_ONLY_REGEXP.match?(tail)
      meeting_url = extract_url(head, 'meetingURL')
      {
        fin_event_id: FINEventId.parse_any(meeting_url, extract_url(head, 'manifestURL')) || linked_id(head, tail),
        meeting_only:,
        has_results: full && !meeting_only, unparsable: false, pdf_derived: PDF_PROFILE_REGEXP.match?(tail),
        provider: Sources::CrawlKinds.provider_of(meeting_url)
      }
    rescue StandardError => e
      Rails.logger.warn("[SeasonBoard::SourceProbe] unreadable source #{path}: #{e.message}")
      EMPTY_FACTS.dup
    end

    private

    def probe_parsed(path)
      data = @source_resolver.parsed_source_json(path)
      return EMPTY_FACTS.dup unless data.is_a?(Hash)

      {
        fin_event_id: FINEventId.parse_any(data['meetingURL'], data['manifestURL']) || linked_id_of(data),
        meeting_only: data.dig('_meta', 'meeting_only') == true,
        has_results: !@source_resolver.source_result_free?(path), unparsable: false,
        pdf_derived: pdf_derived?(data), provider: Sources::CrawlKinds.provider_of(data['meetingURL'])
      }
    rescue JSON::ParserError
      call(path, full: false).merge(unparsable: true)
    end

    # The FIN event id a provider crawl carries ('_meta.fin_event_id'), or nil.
    def linked_id_of(data)
      data['_meta'].is_a?(Hash) ? FINEventId.digits(data['_meta']['fin_event_id']) : nil
    end

    def linked_id(head, tail)
      FINEventId.digits(head[LINKED_ID_REGEXP, 1] || tail[LINKED_ID_REGEXP, 1])
    end

    def pdf_derived?(data)
      return true if data['_meta'].is_a?(Hash) && data['_meta']['source'] == PdfResults::Lt4Writer::SOURCE

      Array(data['sections']).any? { |section| section.is_a?(Hash) && (section['ranking'] || section['stats']) }
    end

    def read_head_and_tail(path, size)
      File.open(path, 'rb') do |file|
        head = file.read(CHUNK_BYTES).to_s
        next [head, head] if size <= CHUNK_BYTES

        file.seek(-[CHUNK_BYTES, size - CHUNK_BYTES].min, IO::SEEK_END)
        [head, file.read.to_s]
      end
    end

    def extract_url(chunk, key)
      raw = chunk[Regexp.new(format(URL_REGEXP_TEMPLATE, key)), 1]
      return nil if raw.blank?

      JSON.parse(%("#{raw.dup.force_encoding(Encoding::UTF_8)}"))
    rescue JSON::ParserError
      nil
    end
  end
end

# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::Lt4Writer
  #
  # Turns a PdfResults::Records::Document (built by the record reader from the word coordinates of a result PDF) into
  # a native layoutType-4 Hash with string keys, ready for JSON.pretty_generate, that the Data-Fix pipeline reads
  # without the losses of the old LT2 -> LT4 path (relay swimmers and relay laps, standard points, lane / heat, DSQ
  # label, gender-less keys instead of a default 'M').
  #
  # == Usage
  #   report = PdfResults::Validation.call(document)   # (first: its flags become '_meta.warnings' lines)
  #   lt4 = PdfResults::Lt4Writer.call(document, season_id: 262, link: PdfResults::SourceLink.call(pdf_path:, data_root:),
  #                                              pdf_sha256: Digest::SHA256.file(pdf_path).hexdigest)
  #
  # - <tt>link</tt>: the crawled FIN data of the PDF (PdfResults::SourceLink): it wins over the printed header;
  # - <tt>categories</tt>: a PdfResults::CategoriesCache of the season (default: built lazily from +season_id+);
  # - <tt>fallback_date</tt>: "YYYY-MM-DD" used for 'dates' when neither the link nor the PDF gives one (the date in
  #   the PDF file name, see PdfResults::Extraction).
  #
  # == Root keys (each one read by a Data-Fix consumer, see the helpers for the details)
  # 'layoutType' (4), the header (Lt4Writer::Header), 'seasonId', 'swimmers' (Lt4Writer::Swimmers), 'teams'
  # ({ name => { 'name' } }), 'events' (Lt4Writer::Events), 'teamRankings' (rows { 'pos', 'team', 'overall_score' }
  # read by Import::TeamScoreExtractor; always present, so that no other source is read for the ranking) and '_meta'
  # ({ 'source' => 'pdf_profile', 'writer_version', 'profile', 'profile_version', 'pdf_sha256', 'generated_at', 'warnings' }; never
  # 'meeting_only'). Dictionaries are sorted by key, events and results follow the document: the same document always
  # gives the same output (but for 'generated_at').
  #
  class Lt4Writer
    SOURCE = 'pdf_profile'
    # Version of the written shape, stored as '_meta.writer_version'. 2: every row carries the printed outcome marker
    # ('status'), which Import::ResultOutcome needs to tell a no-show from a retired swimmer. A file written by an
    # older version is refused by Import::CommitPreflight ('pdf_extraction_outdated'): extract the PDF again.
    WRITER_VERSION = 2

    # True when +meta+ (the '_meta' of a source) is the one of an output of this writer older than WRITER_VERSION:
    # the PDF must be extracted again (Import::CommitPreflight, the Sources PDF page, DataFix::PdfReextractComponent).
    def self.outdated?(meta) = meta.is_a?(Hash) && meta['source'] == SOURCE && meta['writer_version'].to_i < WRITER_VERSION

    def self.call(document, season_id:, link: {}, pdf_sha256: nil, categories: nil, fallback_date: nil) # rubocop:disable Metrics/ParameterLists
      new(document, season_id:, link:, pdf_sha256:, categories:, fallback_date:).call
    end

    def initialize(document, season_id:, link: {}, pdf_sha256: nil, categories: nil, fallback_date: nil) # rubocop:disable Metrics/ParameterLists
      @document = document
      @season_id = season_id.to_i
      @link = (link || {}).to_h.transform_keys(&:to_s)
      @pdf_sha256 = pdf_sha256
      @categories = categories
      @fallback_date = fallback_date
    end

    def call
      warnings = Warnings.new
      Array(@document.flags).each { |flag| warnings.flag(flag) }
      header = Header.new(@document.meeting, @link, fallback_date: @fallback_date).to_h
      context = Context.new(season_id: @season_id, meeting_date: header['dates']&.split(',')&.first, categories: @categories)
      swimmers = Swimmers.new
      teams = {}
      events = Events.new(document: @document, context:, swimmers:, teams:, warnings:).build
      rankings = team_rankings(teams)

      { 'layoutType' => 4 }.merge(header).merge(
        'seasonId' => @season_id, 'swimmers' => swimmers.to_h, 'teams' => teams.sort.to_h, 'events' => events,
        'teamRankings' => rankings, '_meta' => meta(warnings)
      )
    end

    private

    # Rows of the overall team ranking in the shape Import::TeamScoreExtractor reads (the score as printed: the
    # extractor parses it, thousands separators included); their teams join the 'teams' dictionary.
    def team_rankings(teams)
      Array(@document.team_rankings).filter_map do |rank|
        team = Values.text(rank.team)
        next unless team

        teams[team] ||= { 'name' => team }
        { 'pos' => Tokens.rank(rank.rank), 'team' => team, 'overall_score' => Values.text(rank.score) }.compact
      end
    end

    # (the warnings first: 'source' then stays in the last bytes of the file, where SeasonBoard::SourceProbe reads it
    # without parsing a large file)
    def meta(warnings)
      {
        'warnings' => warnings.to_a, 'source' => SOURCE, 'writer_version' => WRITER_VERSION, 'profile' => @document.profile_id,
        'profile_version' => @document.profile_version, 'pdf_sha256' => @pdf_sha256, 'generated_at' => Time.now.utc.iso8601
      }.compact
    end
  end
end

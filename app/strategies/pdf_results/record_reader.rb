# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::RecordReader
  #
  # Turns the pages of a result PDF (what Geometry::WordSource.call returns: one Array of Geometry::Word per page) into a
  # Records::Document, driven by a layout Profile. Deterministic: no LLM, no DB access; bad content never raises, it is
  # flagged.
  #
  #   pages = PdfResults::Geometry::WordSource.call(pdf_path)
  #   document = PdfResults::RecordReader.call(pages)                  # profile detected page by page
  #   document = PdfResults::RecordReader.call(pages, profile: 'fin')  # or forced (id or Profile)
  #
  # Per page: lines (Geometry::LineBuilder), the profile (forced, else ProfileRegistry.detect, else the one of the page
  # before), nothing more for a page its +skip_pages+ name (0.20.45: one holding no results), else a PagePlan (lines
  # known by their text, header blocks with refined bands), then a PageWalker (sections, titles, anchors, records built
  # by RecordBuilder into the EventBook). The bands, the context (event, category, heat, unranked section) and an
  # incomplete record carry over to the next page; a change of profile resets them. The meeting header comes from the
  # first page read (MeetingReader).
  #
  # Bookkeeping: every Result keeps its page and the words it was built from; every page gets a Records::PageStat
  # (words, assigned words: those of records, headers, sections, titles, ignored and meeting lines; anchors; records).
  # Document flags: :no_profile (error), :unknown_line, :no_event, :heat_ranks; result flags: see Assembler and
  # LapSolver. Two passes over the whole document settle what one page cannot: NameOrTeam (a name or team wrapped
  # over lines) and FiftySplits (0.20.41: a time printed on a 50 m swim of a meeting whose splits are every 50 m).
  #
  class RecordReader
    State = Struct.new(:profile, :bands, :record, :context, :book, :meeting, :stats, :flags, :rankings, :ranking_bands, keyword_init: true)

    def self.call(pages, profile: nil) = new(pages, profile:).call

    # +profile+: a Profile, a profile id, or nil to detect the profile of each page.
    def initialize(pages, profile: nil)
      @pages = Array(pages)
      @forced = profile.nil? || profile.is_a?(Profile) ? profile : ProfileRegistry.find(profile)
      @state = State.new(context: Context.new, book: EventBook.new, stats: {}, flags: [], rankings: [], ranking_bands: {}.compare_by_identity)
      @used = Hash.new(0)
    end

    def call
      page_number = 0
      stats = @pages.map do |words|
        page_number = words.first&.page || (page_number + 1)
        read_page(Array(words), page_number)
      end
      PageWalker.close(@state)
      events = settle(@state.book.finish.events)
      Records::Document.new(meeting: @state.meeting&.meeting || Records::Meeting.new, events:,
                            team_rankings: @state.rankings, pages: stats, profile_id: main_profile&.id, profile_version: main_profile&.version,
                            flags: @state.flags + @state.book.flags)
    end

    private

    # The passes over the whole document (see the class comment).
    def settle(events) = FiftySplits.settle(NameOrTeam.settle(events), flags: @state.flags)

    def read_page(words, page)
      lines = Geometry::LineBuilder.call(words)
      profile = @forced || ProfileRegistry.detect(lines) || @state.profile
      return no_profile(words, page) unless profile

      switch_to(profile)
      @used[profile] += 1
      skipped = skipped_line(lines, profile)
      return skip_page(lines, skipped, profile:, page:) if skipped

      PageWalker.new(lines, plan: plan_for(lines, profile), profile:, state: @state, page:).call
    end

    # (0.20.45) The first line of +lines+ a +skip_pages+ pattern of +profile+ matches (a page holding no results), or nil.
    def skipped_line(lines, profile)
      return if profile.skip_pages.empty?

      lines.find { |line| profile.skip_pages.any? { |pattern| Profile.match(pattern, line.text) } }
    end

    # A page holding no results: read as nothing (its words count as read), noted with a 'skipped' warning naming
    # +line+ ("page skipped: <line>", 0.20.50). The open record is closed there (0.20.50: a line at the top of the next
    # page never continues it); the bands and the context go on as if the page were not there; the meeting header comes
    # from the next page read.
    def skip_page(lines, line, profile:, page:)
      PageWalker.close(@state)
      @state.flags << Records::Flag.new(code: :skipped, message: "page skipped: #{line.text}", page:, severity: :warn)
      words = lines.sum { |each_line| each_line.words.size }
      Records::PageStat.new(page:, profile_id: profile.id, words:, assigned_words: words, anchors: 0, records: 0)
    end

    # The PagePlan of the page; the first page also gives the meeting header.
    def plan_for(lines, profile)
      plan = RecordReader::PagePlan.new(lines, profile:, meeting_texts: @state.meeting&.texts || [])
      @state.meeting ||= MeetingReader.new(lines, profile:, first_header: plan.kinds.index { |kind| kind&.type == :header })
      plan.meeting!(@state.meeting.texts)
      plan
    end

    # A new profile closes the open record and resets the bands and the context.
    def switch_to(profile)
      return if @state.profile == profile

      PageWalker.close(@state)
      @state.bands = nil
      @state.context = Context.new if @state.profile
      @state.profile = profile
    end

    def no_profile(words, page)
      PageWalker.close(@state)
      @state.flags << Records::Flag.new(code: :no_profile, message: 'no layout profile matches this page', page:, severity: :error)
      Records::PageStat.new(page:, profile_id: nil, words: words.size, assigned_words: 0, anchors: 0, records: 0)
    end

    def main_profile = @forced || @used.max_by(&:last)&.first
  end
end

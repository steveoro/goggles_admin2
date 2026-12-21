# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::PageWalker
    #
    # Reads the lines of one page, top to bottom, against the reader State:
    #
    # 1. a header block sets the bands in force (they stay until the next header, on the next pages too);
    # 2. ignored lines, sections (category, heat, unranked) and meeting lines are taken whole;
    # 3. an anchor line (a value of the right type in an anchor band: a rank, a lane, a status, '-'; or a lane printed
    #    left of the first text band where the header has no column for it) starts a record;
    # 4. a line that is not an anchor is an event title when Titles.event reads it (+sections.event+); a category heading
    #    that is also an event title opens the event and sets its category (Go&Swim); a title wrapped to the next line
    #    (Go&Swim ". 4X50 STILE LIBERO STAFFETTA MASTER 100-119" / "MASCHILE - Serie") takes that line when the two
    #    read together give it a gender or a category heading it has not alone, and the line is no anchor nor a line
    #    of a known kind (#title_tail);
    # 5. any other line continues the open record when it follows it closely (CONTINUATION_GAP median word heights,
    #    one more per lap row of the header while the record has no timing nor status: Niagara prints the final time of
    #    a 1500 m without laps on the line of the FINALE label, the lap rows above it left blank; see
    #    Geometry::ColumnBands#lap_row) with no other line in between, or when it is the first line of a page and the
    #    record is incomplete (a relay with fewer swimmer rows than the profile says, a record with no timing and no
    #    status yet), or when it holds only packed lap tokens (Profile#lap_token); else it is an unknown line (flagged,
    #    its words unassigned);
    # 6. with relay members on one line (+relay.swimmer_rows.separator+, DBMEETING), the rest of a leg time wrapped to
    #    the next line ("... (00" / "26 10)") continues the record, never starts one, even with a rank-like number under
    #    the rank column (#bracket_wrap?): its first bracket closes one the line it continues leaves open, and it prints
    #    no timing (0.20.52: a relay row "3) ... 02.05.72" after a member line left open is a row); across a page break
    #    the line it continues is the open record's last one (0.20.50).
    #
    # An unranked section ends at the next category, heat or event heading, and at the first anchor line printing a rank
    # and a lane (Anchor#ranked?: a ranked row; FIN prints relay heats with no heading between them).
    #
    # A record ends at the next anchor, section, title or unknown line, or at the end of the document; a header, an
    # ignored line or a footer do not end it, so a record broken by a page break goes on on the next page. Nor does the
    # title of its own event or the heading of its own category printed again, when the first line read after the
    # lines taken whole that follow goes on with the record (DBMEETING prints the title, the category heading and the
    # header again at the top of a page, then the packed laps of the record broken by the page break, or, 0.20.50, the
    # rest of a leg time it left open: #resumed?).
    #
    # A record read under the header of a team ranking table (PagePlan#ranking_at?) becomes a Records::TeamRank.
    #
    # Under a skip heading (+sections.skip+: a table holding no results, FICR "Punteggio Master", FIN "Classifica
    # società") the lines SkipRule names are read as nothing (their words count as read); the header block of a results
    # table (one with a timing column), an event title or a team ranking title ends the skipping. The header printed by
    # the skipped table itself (FIN "POS CODICE SOCIETA' ... PUNTI": no timing column) sets the bands but does not end
    # it. Each skip heading is noted with a 'skipped' flag (warning) naming it.
    #
    class PageWalker # rubocop:disable Metrics/ClassLength
      CONTINUATION_GAP = 2.5

      TAKEN_WHOLE = %i[header ignore section].freeze

      # Builds the open record of +state+ (if any) into its event; returns the Records::Result or nil.
      def self.close(state)
        entries = state.record
        return unless entries

        state.record = nil
        result = RecordBuilder.call(entries, profile: state.profile, context: state.context, page: entries.first.first.page)
        file(state, result, entries.first.last)
        count(state.stats, result)
        result
      end

      # Files +result+ (read under +bands+) into the team rankings or into its event.
      def self.file(state, result, bands)
        return state.rankings << Records::TeamRank.new(rank: result.rank, team: result.team, score: result.score) if state.ranking_bands.key?(bands)

        state.book.add(state.context.event, result, summary: summary?(bands))
      end

      # Counts a record on the page of its anchor, its words on their own pages.
      def self.count(stats, result)
        stats[result.page].records += 1
        result.words.group_by(&:page).each { |page, words| stats[page] && (stats[page].assigned_words += words.size) }
      end

      # A summary listing (the FIN "riepilogo"): a header with a heat or heat-position column, or with no lane column (a
      # heat sheet always prints the lane).
      def self.summary?(bands)
        fields = bands.label_bands.map(&:field)
        fields.intersect?(%i[heat heat_rank]) || fields.exclude?(:lane)
      end

      # State: +bands+ in force, +record+ (open record: [line, bands] pairs), +context+, +book+ (EventBook), +meeting+
      # (MeetingReader), +stats+ (page => Records::PageStat), +flags+, +rankings+ (Records::TeamRank list),
      # +ranking_bands+ (identity Hash: the bands of the team ranking headers).
      def initialize(lines, plan:, profile:, state:, page:)
        @lines = lines
        @plan = plan
        @profile = profile
        @state = state
        @page = page
        @gap = CONTINUATION_GAP * Geometry::LineBuilder.median_height(lines.flat_map(&:words))
        @interrupted = true
        @stat = state.stats[page] = Records::PageStat.new(page:, profile_id: profile.id, words: lines.sum { |line| line.words.size },
                                                          assigned_words: 0, anchors: 0, records: 0)
      end

      # Walks the page; returns its Records::PageStat (completed when the open record is closed).
      def call
        @lines.each_with_index do |line, index|
          enter_bands(index)
          kind = @plan.kinds[index]
          @index = index
          next skip(line) if @tail_taken == index
          next skip(line) if @state.context.skipping && SkipRule.skipped?(line, kind) { event_title(line) }

          next take_title_and_category(line, kind) if title_with_category?(line, kind)

          TAKEN_WHOLE.include?(kind&.type) ? take(line, kind) : read(line, kind)
        end
        @stat
      end

      private

      # The column bands of the header block starting at line +index+, if one does (the header of a results table ends
      # a skipped table).
      def enter_bands(index)
        bands = @plan.bands_at(index)
        return unless bands

        @state.bands = bands
        @state.context.skipping = false if bands.label_bands.any? { |band| band.field == :timing }
        @state.ranking_bands[bands] = true if @plan.ranking_at?(index)
      end

      def skip(line)
        @stat.assigned_words += line.words.size
      end

      def read(line, kind)
        return start(line) if @state.bands && !bracket_wrap? && Anchor.new(@state.bands, @profile, @state.context).anchor?(line)
        return take(line, kind) if kind

        info = event_title(line)
        return take_wrapped_title(line, info) || take_title(line, info) if info
        return continue(line) if continues?(line)

        close
        @state.flags << Records::Flag.new(code: :unknown_line, message: line.text, page: @page, severity: :warn)
      end

      # A line taken whole: a section ends the open record, a header, an ignored or a meeting line only interrupt it (so
      # does the heading of the current category printed again over an open record).
      def take(line, kind)
        section = kind.type == :section && !repeated_category?(kind)
        section ? close : (@interrupted = true)
        @stat.assigned_words += line.words.size
        case kind.type
        when :section then enter_section(line, kind) if section
        when :place then @state.meeting.place!(kind.match)
        end
      end

      def enter_section(line, kind)
        @state.context.enter(kind.rule.kind, section_value(kind))
        return unless kind.rule.kind == :skip

        @state.flags << Records::Flag.new(code: :skipped, message: line.text, page: @page, severity: :warn)
      end

      # A title ends the open record, unless it is the title of the current event printed again over it (see #resumed?).
      def take_title(line, info)
        @stat.assigned_words += line.words.size
        return @interrupted = true if @state.book.same_event?(@state.context.event, info) && resumed?

        close
        @state.context.enter_event(@state.book.open(line.text, info))
      end

      # The title +line+ (read as +info+) wrapped to the next line, taken with it (see the class notes): the event opens
      # with the text of both, its category set when the two lines make a category heading; nil when the next line is
      # no such tail.
      def take_wrapped_title(line, info)
        text = title_tail(line, info)
        return unless text

        @tail_taken = @index + 1
        @stat.assigned_words += line.words.size
        close
        @state.context.enter_event(@state.book.open(text, Titles.event(text)))
        category = @profile.section(:category)&.pattern&.then { |pattern| Profile.match(pattern, text) }
        @state.context.enter(:category, category.names.include?('cat') ? category[:cat] : category[0]) if category
        true
      end

      def title_tail(line, info)
        tail = tail_line
        text = tail && "#{line.text} #{tail.text}"
        text if text && reads_more?(text, line.text, info)
      end

      # The line after the current one when it may end a title: no line of a known kind, no anchor; else nil.
      def tail_line
        tail = @lines[@index + 1]
        return if tail.nil? || @plan.kinds[@index + 1]

        tail unless @state.bands && Anchor.new(@state.bands, @profile, @state.context).anchor?(tail)
      end

      # True when +text+ (the title +title+ and the line below it) reads as the same event as the title alone (+info+),
      # with a gender or a category heading the title alone lacks.
      def reads_more?(text, title, info)
        joined = Titles.event(text)
        return false unless joined && joined.values_at(:length, :stroke) == info.values_at(:length, :stroke)

        (joined[:gender] && !info[:gender]) || (category_heading?(text) && !category_heading?(title))
      end

      def category_heading?(text) = !!@profile.section(:category)&.pattern&.then { |pattern| Profile.match(pattern, text) }

      # A category heading that is also an event title (Go&Swim prints the category in the title: ". 50 STILE LIBERO
      # MASTER 80 FEMMINILE - Serie"): the line opens the event, then sets its category.
      def title_with_category?(line, kind)
        kind&.type == :section && kind.rule.kind == :category && !event_title(line).nil?
      end

      def take_title_and_category(line, kind)
        take_title(line, event_title(line))
        @state.context.enter(:category, section_value(kind))
      end

      def repeated_category?(kind)
        kind.rule.kind == :category && @state.context.category == section_value(kind) && resumed?
      end

      # True when a record is open and the first line after the current one that is not taken whole by its text (nor a
      # title) goes on with it: a line of packed lap tokens, or (0.20.50) the rest of a leg time the record's last line
      # leaves open (a time wrapped across a page break, under the title printed again).
      def resumed?
        return false unless @state.record

        following = next_open_line
        !following.nil? && (packed_laps?(following) || leg_tail?(following, open_record_text))
      end

      # The first line after the current one that is not taken whole by its text (nor a title), or nil.
      def next_open_line
        @lines[(@index + 1)..].each_with_index.find do |line, offset|
          kind = @plan.kinds[@index + 1 + offset]
          !(TAKEN_WHOLE.include?(kind&.type) || kind || event_title(line))
        end&.first
      end

      # The text of the last line of the open record, or nil.
      def open_record_text
        entries = @state.record
        entries && entries.last.first.text
      end

      # (0.20.47) True when the line above the current one opens a bracket it does not close, with relay members on one
      # line (+relay.swimmer_rows.separator+): the current line is the rest of a wrapped leg time (DBMEETING "... (00" /
      # "26 10)"), never a record of its own, even with a rank-like number under the rank column (and also when the relay
      # row above opened no record: Toscana 2020 ranks a guest relay "0)"). (0.20.50) The current line's first bracket
      # closes (a row after a line ending on a points cell "(657,31" is a row), and under the page header the line
      # continued is the open record's last one (a time wrapped across a page break).
      def bracket_wrap? = leg_tail?(@lines[@index], wrapped_head_text)

      # True when +line+ is the rest of a leg time that +head_text+ (the line it would continue) leaves open, in separator
      # mode: +head_text+ opens a bracket it does not close, and the first bracket of +line+ closes. (0.20.52) A line
      # printing a timing never is: it is a row ("3) <code> TEAM ... 02.05.72", its rank closing a bracket), also when
      # the member line above it was left open with no rest printed.
      def leg_tail?(line, head_text)
        return false unless @profile.relay_swimmer_separator && line.text[/[()]/] == ')'
        return false if line.words.any? { |word| Tokens.timing?(word.text) }

        !head_text.nil? && head_text.count('(') > head_text.count(')')
      end

      # The text of the line a wrapped leg time would continue: the line above, else (the line above is the page header,
      # or the page starts) the last line of the open record.
      def wrapped_head_text
        above = @index - 1
        return @lines[above].text if above >= 0 && @plan.kinds[above]&.type != :header

        open_record_text
      end

      def continues?(line)
        record = @state.record
        return false unless record
        return true if bracket_wrap? # (0.20.50: also after the page header)
        return true if packed_laps?(line)
        return within_gap?(record, line) unless @interrupted

        record.last.first.page != @page && incomplete?(record)
      end

      # True when +line+ lies within the continuation gap of the last line of +record+: one gap, one more per lap row of
      # the header while the record has no timing nor status.
      def within_gap?(record, line)
        distance = line.center_y - record.last.first.center_y
        return true if distance <= @gap

        rows = record.first.last.lap_rows
        rows.positive? && distance <= @gap * (rows + 1) && incomplete?(record)
      end

      def continue(line)
        @interrupted = false
        @state.record << [line, @state.bands]
      end

      # True when every word of +line+ is a packed lap token.
      def packed_laps?(line) = !@profile.lap_token.nil? && line.words.all? { |word| @profile.lap_token_match(word.text) }

      # True when the record built so far lacks swimmer rows (relay) or a timing and a status.
      def incomplete?(record)
        result = RecordBuilder.call(record, profile: @profile, context: @state.context, page: @page)
        return result.swimmers.size < @profile.relay_swimmer_count if result.relay_name || result.swimmers.any?

        result.timing.nil? && result.status.nil?
      end

      def section_value(kind)
        names = kind.match.names
        case kind.rule.kind
        when :category then names.include?('cat') ? kind.match[:cat] : kind.match[0]
        when :heat then names.include?('heat') ? kind.match[:heat] : kind.match[0]
        when :unranked then Tokens.status(kind.match[0]) || 'NC'
        end
      end

      def event_title(line)
        rule = @profile.section(:event)
        return unless rule
        return if rule.pattern && !Profile.match(rule.pattern, line.text)

        Titles.event(line.text)
      end

      def start(line)
        close
        @state.context.end_unranked! if @state.context.unranked && Anchor.new(@state.bands, @profile, @state.context).ranked?(line)
        @stat.anchors += 1
        @interrupted = false
        @state.record = [[line, @state.bands]]
      end

      def close = self.class.close(@state)
    end
  end
end

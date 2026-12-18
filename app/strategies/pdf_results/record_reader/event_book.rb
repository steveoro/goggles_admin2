# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::EventBook
    #
    # The events of a document, in order of appearance, and their results.
    #
    # - An event title printed again (same length, stroke, gender and relay flag: a continuation page, or the
    #   "riepilogo" summary printed after the heat sheets) goes on filling the same Records::Event.
    # - A result of a later listing of an event that matches exactly one result of an earlier listing (same name, or
    #   the name cut short as FICR heat sheets print it, Tokens.same_or_cut_name?, the whole name kept, and same year;
    #   or same relay name, possibly cut short too, and the same timing or status, and the same lap timings for every length both print,
    #   in order for the laps of unknown length: two relays of one club may end in the same time) is merged into it
    #   rather than added twice: a summary
    #   listing (a header with a heat or heat-position column; or a later listing printing without a heat a swim an
    #   earlier one placed in a heat, as FICR's riepilogo, whose header has the lane and no heat column like its heat
    #   sheets) gives the rank, heat, lane, heat position and points, the
    #   heat sheet keeps its laps and category (its position in the heat becomes the heat position when the summary
    #   prints none); every other field is filled where empty. A result whose heading tells the swimmer's gender (F or M)
    #   gives its category and gender to a match whose heading does not (a mixed group: FICR's "M80 Master Misti 80 -
    #   99", printed on the page before its "M85 Master Maschi 85 - 89").
    # - A result repeating a result of the same listing (same name and year, or same relay name, and the same timing
    #   or status) is the same swim printed again under another heading (FICR lists its over-80 swimmers of both genders
    #   once more under "M80 Master Misti 80 - 99"): one copy is kept, the first one unless only the later one tells
    #   the swimmer's gender, F or M (a single-gender category heading), the other is left out (flag :repeated).
    # - Flags: :no_event (results before any event title), :heat_ranks (results of several heats with no summary
    #   listing: their ranks are positions within each heat), :repeated.
    #
    class EventBook
      SUMMARY_FIELDS = %i[rank heat lane heat_rank score].freeze
      OWN_FIELDS = %i[page words flags laps swimmers].freeze
      GENDERS = %w[F M].freeze

      attr_reader :events, :flags

      def initialize
        @events = []
        @flags = []
        @listing = {}.compare_by_identity
        @merged = {}.compare_by_identity
        @summarised = {}.compare_by_identity
        @from_summary = {}.compare_by_identity
      end

      # The event for a title (+info+: Titles.event) printed on +line_text+; starts a new listing of it.
      def open(line_text, info)
        event = @events.find { |known| same_event?(known, info) }
        event ||= Records::Event.new(title: line_text, length: info[:length], stroke: info[:stroke], gender: info[:gender],
                                     relay: info[:relay], results: []).tap { |created| @events << created }
        @listing[event] = event.results.size
        event
      end

      # True when +event+ (a Records::Event or nil) is the event of the title +info+ (same length, stroke, gender and
      # relay flag).
      def same_event?(event, info)
        !event.nil? && [event.length, event.stroke, event.gender, event.relay] == [info[:length], info[:stroke], info[:gender], info[:relay]]
      end

      # Adds +result+ to +event+ (or to a placeholder event when nil); +summary+: it comes from a summary listing.
      def add(event, result, summary:)
        event ||= orphan_event(result.page)
        @summarised[event] = true if summary
        repeated = repeat_of(event, result)
        return keep_one(event, repeated, result) if repeated

        match = earlier_match(event, result)
        @from_summary[match || result] = true if summary
        match ? merge_listing(event, match, result, summary) : event.results << result
      end

      # The :heat_ranks flags (call once, after the last page).
      def finish
        @events.each do |event|
          heats = event.results.filter_map(&:heat).uniq
          next if heats.size < 2 || @summarised[event]

          @flags << Records::Flag.new(code: :heat_ranks, message: "#{event.title}: ranks are positions within #{heats.size} heats",
                                      page: event.results.first.page, severity: :warn)
        end
        self
      end

      private

      def orphan_event(page)
        @orphan_event ||= begin
          @flags << Records::Flag.new(code: :no_event, message: 'results before any event title', page:, severity: :error)
          Records::Event.new(title: nil, results: []).tap { |event| @events.unshift(event) && (@listing[event] = 0) }
        end
      end

      # The result of the current listing of +event+ that +result+ repeats, or nil.
      def repeat_of(event, result)
        key = SwimKey.key_of(result)
        key && event.results.drop(@listing.fetch(event, 0)).find { |other| SwimKey.same_swim?(other, result, key) }
      end

      # Keeps +existing+, or +incoming+ in its place when only the latter tells the gender (F or M); flags the copy left
      # out.
      def keep_one(event, existing, incoming)
        dropped = incoming
        if GENDERS.exclude?(existing.gender) && GENDERS.include?(incoming.gender)
          event.results[event.results.index { |other| other.equal?(existing) }] = incoming
          dropped = existing
        end
        who = dropped.name || dropped.relay_name || dropped.team
        @flags << Records::Flag.new(code: :repeated, message: "#{event.title}: #{who} printed again (#{dropped.category || 'no heading'}), left out",
                                    page: dropped.page, severity: :warn)
      end

      # The one result of an earlier listing +result+ repeats: the one not merged yet, else the only one when they share a
      # time or a lane (a swim printed in three listings: Lombardia 2026 prints its relay riepilogo twice, then the heat
      # sheets; two no-show relays of one club, Lazio 2026, have only their lanes to tell them apart).
      def earlier_match(event, result)
        key = SwimKey.key_of(result)
        return unless key

        found = event.results.first(@listing.fetch(event, 0)).select { |other| SwimKey.same_swim?(other, result, key) }
        fresh = found.reject { |other| @merged[other] }
        return fresh.first if fresh.size == 1

        found.first if found.size == 1 && (SwimKey.timed?(key) || SwimKey.same_lane?(found.first, result))
      end

      # Merges +incoming+ into +existing+, its copy in an earlier listing of +event+.
      def merge_listing(event, existing, incoming, summary)
        summary ||= summary_of_heats?(existing, incoming)
        @summarised[event] = true if summary
        merge(existing, incoming, summary)
      end

      # +incoming+ prints without a heat the swim +existing+ has in a heat: its listing ranks the swims across the heats
      # (never when +existing+ comes from a summary listing itself: a heat sheet printed after it).
      def summary_of_heats?(existing, incoming) = !@from_summary[existing] && existing.heat.present? && incoming.heat.nil?

      def merge(existing, incoming, summary)
        @merged[existing] = true
        whole_name(existing, incoming)
        gendered_heading(existing, incoming)
        summary ? take_summary(existing, incoming) : existing.heat_rank ||= incoming.rank
        (Records::Result.members - OWN_FIELDS).each { |field| existing[field] = incoming[field] if existing[field].nil? }
        %i[laps swimmers].each { |field| existing[field] = incoming[field] if existing[field].blank? }
        existing.words += incoming.words
        existing.flags += incoming.flags
      end

      # The whole names (swimmer, relay, team) where one copy prints them cut short (see the class notes): what the longer
      # form adds inside the last word of the shorter is the rest of a cut word ("... NUOTO 200" / "... NUOTO 2006 S.S.D.",
      # "... SPO" / "... SPORT"); after a space, it is the rest of the name only when made of words (#name_tail?), else
      # something glued to the cell and the shorter form is kept (a category code "81M", an "FC" marker, a heading).
      def whole_name(existing, incoming)
        %i[name relay_name team].each do |field|
          mine = existing[field].to_s.squish
          theirs = incoming[field].to_s.squish
          next if mine.empty? || theirs.empty? || mine == theirs || !Tokens.same_or_cut_name?(mine, theirs)

          existing[field] = whole_of(mine, theirs)
        end
      end

      # The whole form of two names of one swim, one the start of the other (see #whole_name): after a cut inside a word,
      # the rest of that word and the words after it that read as a name ("... MG" / "... MGM S frazionista" give
      # "... MGM S").
      def whole_of(name, other)
        shorter, longer = [name, other].sort_by(&:size)
        tail = longer[shorter.size..]
        upper = !shorter.match?(/[[:lower:]]/)
        return (name_tail?(tail, upper:) ? longer : shorter) if tail.start_with?(' ')

        rest, *words = tail.split
        [shorter + rest.to_s, *words.take_while { |word| name_tail?(word, upper:) }].join(' ')
      end

      # True when +tail+ (what a longer name adds) is made of letters only (dots, apostrophes and hyphens allowed), with
      # no out-of-race marker or status in it, and in capitals after a name in capitals (+upper+: a lower-case word
      # there is a label glued to the cell, "... SSD frazionista").
      def name_tail?(tail, upper:)
        return false if upper && tail.match?(/[[:lower:]]/)

        tail.split.all? { |word| word.match?(/\A[[:alpha:]'’.-]+\z/) && !Tokens.out_of_race?(word) && Tokens.status(word).nil? }
      end

      # The category and gender of +incoming+ when only its heading tells the gender (see the class notes).
      def gendered_heading(existing, incoming)
        return unless GENDERS.exclude?(existing.gender) && GENDERS.include?(incoming.gender)

        existing.category = incoming.category
        existing.gender = incoming.gender
      end

      # The summary gives rank, heat, lane, heat position and points; the heat-sheet rank becomes the heat position.
      def take_summary(existing, incoming)
        heat_position = existing.rank
        SUMMARY_FIELDS.each { |field| existing[field] = incoming[field] unless incoming[field].nil? }
        existing.heat_rank ||= heat_position
      end
    end
  end
end

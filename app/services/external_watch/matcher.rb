# frozen_string_literal: true

module ExternalWatch
  #
  # = ExternalWatch::Matcher
  #
  # Matches one Listing with the FIN rows of the season (rows with a FIN event id; any object answering
  # fin_event_id, first_date, last_date, name, place: SeasonBoard::Snapshot::Row). The candidates are the rows whose
  # dates overlap the event's, one day of margin either side. Signals per candidate (ExternalWatch::Names):
  # - town: a common word of the event's town and the row's place (FICR only: the Go&Swim list has no place);
  # - word: a common distinctive word of the names (when the event has a town, the town words of both sides do not
  #   count: the town is a signal of its own), or a common seasonal word next to the same edition;
  # - edition: the same edition number on both sides; two different editions rule the row out ('3° Winter Cup' is
  #   never 'XVIII° Memorial Brunelleschi', even on the same day in the same town).
  # Verdicts: :sure (one row with a word and the town or the same edition, or with the town and the same edition),
  # :probable (one row with a word or the town), :ambiguous (several rows fit equally well; candidates lists them),
  # :unmatched (none). Never sure (0.20.32 review): a youth, lifesaving or para meeting (Names.not_masters?) and an
  # event longer than MAX_SURE_DAYS (a season-long circuit); those are probable at most. Two listings of one site on
  # one row are a matter for ExternalWatch::Run (it turns them probable).
  #
  class Matcher
    MARGIN = 1
    # Longest event (days between the first and the last date) that can be sure.
    MAX_SURE_DAYS = 4

    Match = Data.define(:verdict, :fin_event_id, :candidates)
    Signals = Data.define(:fin_event_id, :town, :word, :edition, :conflict) do
      def strong? = !conflict && ((word && (town || edition)) || (town && edition))
      def weak? = !conflict && (word || town)
    end

    def initialize(rows)
      @rows = rows.select { |row| row.fin_event_id.present? && row.first_date }
    end

    # True when there is a FIN row to match with (ExternalWatch::Run re-scores the stored listings only then).
    def rows? = @rows.any?

    def call(listing)
      signals = @rows.select { |row| overlap?(listing, row) }.map { |row| signals_of(listing, row) }
      strong = sure_possible?(listing) ? signals.select(&:strong?) : []
      return verdict(strong, :sure) if strong.any?

      verdict(signals.select(&:weak?), :probable)
    end

    private

    def verdict(fitting, single)
      ids = fitting.map(&:fin_event_id).uniq
      case ids.size
      when 0 then Match.new(verdict: :unmatched, fin_event_id: nil, candidates: [])
      when 1 then Match.new(verdict: single, fin_event_id: ids.first, candidates: ids)
      else Match.new(verdict: :ambiguous, fin_event_id: nil, candidates: ids)
      end
    end

    def sure_possible?(listing)
      (listing.last_date - listing.first_date).to_i <= MAX_SURE_DAYS && !Names.not_masters?(listing.title)
    end

    def overlap?(listing, row)
      row.first_date <= listing.last_date + MARGIN && (row.last_date || row.first_date) >= listing.first_date - MARGIN
    end

    def signals_of(listing, row)
      editions = [Names.edition(listing.title), Names.edition(row.name)]
      both = editions.none?(&:nil?)
      same_edition = both && editions.uniq.size == 1
      town = town?(listing, row)
      Signals.new(fin_event_id: row.fin_event_id.to_s, town:, edition: same_edition, conflict: both && !same_edition,
                  word: word?(listing, row, same_edition))
    end

    def town?(listing, row)
      listing.town.present? && Names.town_words(listing.town).intersect?(Names.town_words(row.place))
    end

    # A common distinctive word (the town words aside when the event has a town), or a common seasonal word next to
    # the same edition.
    def word?(listing, row, same_edition)
      town_words = listing.town.present? ? Names.town_words(listing.town) | Names.town_words(row.place) : []
      return true if (Names.words(listing.title) - town_words).intersect?(Names.words(row.name) - town_words)

      same_edition && Names.seasonal_words(listing.title).intersect?(Names.seasonal_words(row.name))
    end
  end
end

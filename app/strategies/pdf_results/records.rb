# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::Records
  #
  # Plain value structs shared by the profile engine (which produces them) and the LT4 writer (which consumes them).
  # All values are strings exactly as printed on the page (wrapped cells already joined with one space);
  # normalisation happens in the writer. +Result#words+ holds every Geometry::Word the record was built from, so the
  # grounding check can prove each value comes from the page.
  #
  # +Result#category+ is the code printed for the row or its section, or nil; +gender+ is nil when the PDF doesn't say.
  #
  module Records
    # rubocop:disable Lint/StructNewOverride
    # severity: :warn | :error
    Flag = Struct.new(:code, :message, :page, :severity, keyword_init: true)
    # length in metres; raw strings as printed
    Lap = Struct.new(:length, :timing, :delta, :solved, keyword_init: true)
    RelaySwimmer = Struct.new(:name, :year, :gender, :category, :nation, keyword_init: true)
    # (+status+: the canonical outcome, 'DSQ' | 'DNS' | 'DNF' | 'NC'; +status_text+: the token it was read from, as
    # printed, nil when the row prints none)
    Result = Struct.new(:page, :rank, :status, :dsq_reason, :name, :relay_name, :year, :gender, :nation,
                        :category, :team, :timing, :score, :lane, :heat, :heat_rank, :badge_code,
                        :laps, :swimmers, :words, :flags, :status_text, keyword_init: true)
    Event = Struct.new(:title, :length, :stroke, :gender, :relay, :results, keyword_init: true)
    Meeting = Struct.new(:name, :date, :place, :pool_length, keyword_init: true)
    PageStat = Struct.new(:page, :profile_id, :words, :assigned_words, :anchors, :records, keyword_init: true)
    TeamRank = Struct.new(:rank, :team, :score, keyword_init: true)
    Document = Struct.new(:meeting, :events, :team_rankings, :pages, :profile_id, :profile_version, :flags, keyword_init: true)
    # rubocop:enable Lint/StructNewOverride
  end
end

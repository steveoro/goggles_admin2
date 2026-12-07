# frozen_string_literal: true

module Import
  #
  # = Import::ResultOutcome
  #
  # The one rule deciding how Data-Fix stores the outcome of a result row of a source file (an individual result or a
  # relay, LT4 keys): the 'disqualified' flag, the disqualification code and the note kept in 'disqualification_notes'
  # (staged in the 'notes' column of the data_import_* rows). Used by the Phase 5 staging (Import::Phase5Populator,
  # Import::Phase5Steps::RelayStager) and by the PDF against DB comparison (PdfResults::DbComparison::PdfRows), so that
  # the report compares the DB with what a re-import stores.
  #
  # == Rule
  # A row is disqualified only when the source states a disqualification:
  # - an explicit 'disqualified' => true, a 'disqualification_code' or a 'disqualification_notes' text;
  # - a printed marker read as 'DSQ' (SQ, Squalificato, DSQ...) or 'DNF' (RT, RIT, Ritirato: the federation's own
  #   disqualification codes include "did not finish") by PdfResults::Tokens.status;
  # - a non-numeric rank that is no known marker ('unknown', e.g. "*"): flagged as before this rule.
  # A row that did not start ('DNS': NP, Non partito, ASS, Assente, Absent, DNS) or not classified ('NC') is NOT
  # disqualified, nor is a row without a time and without any marker. The rank rule does not change: every row not
  # valid for ranking (disqualified, out of race or without a time) has rank 0 (Recompute::CompetitionRanking).
  #
  # == Markers
  # Read from, in this order: 'status' (the printed marker the PDF extraction writes, PdfResults::Lt4Writer), the rank
  # ('ranking', 'rank', 'position', 'pos': the FIN crawls print "NP" / "SQ" / "RT" there), the timing when it holds no
  # time, and 'heat_position' (Microplus prints the marker in the rank, the timing and the heat position). When they
  # disagree the most severe one wins: DSQ, then DNF, then DNS / NC, then an unknown rank.
  #
  # == Code
  # The source's 'disqualification_code' of a disqualified row when it gives one. A retired individual result ('DNF')
  # without one gets the federation's "did not finish" code (DNF_CODE, 'GK' "Non ha terminato la gara"), staged as its
  # id; the code table has no such entry for relays, which keep only the note.
  #
  # == Note
  # The source's text ('disqualification_notes', e.g. "Partenza anticipata") when it has one; else the printed marker
  # ("NP", "Assente", "RT") of a row that is not a plain disqualification (DNF, DNS, NC); else nil. A disqualified row
  # without a text keeps the note already stored on a re-import (Import::Committers::ResultUpdateRules).
  #
  # == Out of race
  # The source's 'out_of_race' flag; also a DNS / NC marker on a row that carries a time anyway (the PDF extraction's
  # rule for a "fuori gara" swim with a time): its time is kept, never ranked, never flagged as disqualified.
  #
  # @author Steve A.
  #
  class ResultOutcome
    # The canonical outcomes, most severe first ('unknown': a non-numeric rank no table knows).
    SEVERITY = %w[DSQ DNF DNS NC unknown].freeze
    # The outcomes stored as disqualified.
    DISQUALIFYING = %w[DSQ DNF unknown].freeze
    # The outcomes that keep their printed marker as the note.
    MARKER_NOTE = %w[DNF DNS NC].freeze
    # The outcomes of a swimmer that did not swim (a time carried anyway makes the row out of race).
    NOT_SWUM = %w[DNS NC].freeze
    RANK_KEYS = %w[ranking rank position pos].freeze
    # Code of GogglesDb::DisqualificationCodeType for a result that did not finish (individual results only).
    DNF_CODE = 'GK'
    # Size of the 'notes' column of the staging tables.
    NOTES_LIMIT = 500

    attr_reader :status, :marker

    # == Params
    # - result: the source row (String keys);
    # - timed: true when the row carries a time above zero (as the caller parsed it);
    # - relay: true for a relay result (no "did not finish" code).
    def initialize(result, timed:, relay: false)
      @result = result.is_a?(Hash) ? result : {}
      @timed = timed == true
      @relay = relay == true
      @status, @marker = classify
    end

    # True when the row is stored as disqualified (see the class comment).
    def disqualified?
      stated_disqualification? || DISQUALIFYING.include?(status)
    end

    # True when the row is stored as out of race (see the class comment).
    def out_of_race?
      ActiveModel::Type::Boolean.new.cast(@result['out_of_race']) == true || (@timed && NOT_SWUM.include?(status) && !disqualified?)
    end

    # The id (as staged: a String) of the "did not finish" disqualification code; nil when the table lacks it.
    def self.dnf_code_id
      @dnf_code_id ||= GogglesDb::DisqualificationCodeType.where(code: DNF_CODE, relay: false).pick(:id)&.to_s
    end

    # The disqualification code of a disqualified row (see the class comment); nil otherwise.
    def code
      return unless disqualified?

      @result['disqualification_code'].presence || (self.class.dnf_code_id if status == 'DNF' && !@relay)
    end

    # The note to store (see the class comment), at most NOTES_LIMIT characters; nil when none.
    def notes
      text = source_notes || (marker if MARKER_NOTE.include?(status))
      text&.truncate(NOTES_LIMIT)
    end

    private

    def source_notes
      @result['disqualification_notes'].to_s.squish.presence
    end

    def stated_disqualification?
      ActiveModel::Type::Boolean.new.cast(@result['disqualified']) == true || @result['disqualification_code'].present? || source_notes.present?
    end

    # [status, printed marker] of the most severe marker found (see the class comment); [nil, nil] when none.
    def classify
      found = candidates.filter_map { |text| (code = PdfResults::Tokens.status(text)) && [code, text] }
      found << ['unknown', nil] if unknown_rank?
      found.min_by { |code, _text| SEVERITY.index(code) } || [nil, nil]
    end

    # The printed texts that may hold a marker, in reading order.
    def candidates
      timing = @result['timing'].to_s.squish
      list = [@result['status'], printed_rank, (timing unless PdfResults::Tokens.timing?(timing)), @result['heat_position']]
      list.filter_map { |value| value.to_s.squish.presence }
    end

    def printed_rank
      RANK_KEYS.lazy.map { |key| @result[key] }.find { |value| !value.nil? }
    end

    # True when the printed rank is neither a number nor a known marker.
    def unknown_rank?
      rank = printed_rank.to_s.squish
      rank.present? && !rank.match?(/\A\d+\z/) && PdfResults::Tokens.status(rank).nil?
    end
  end
end

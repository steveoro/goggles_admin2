# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::RowFlags
  #
  # Computes the informational flags of a Season board row (Row#flags):
  #
  # - :busy                         crawl/extraction queued or running (ActivityLog)
  # - :crawl_failed/:extract_failed latest attempt of that kind failed (:extract_failed: a manifest extraction)
  # - :pdf_extract_failed           latest extraction attempt failed and was an automatic result-PDF one (P11b, the
  #                                 'pdf' marker of its ActivityLog entry)
  # - :manifest_pdf_pending         a manifest PDF is pending but the state doesn't ask to extract it
  #                                 (e.g. the meeting is already linked)
  # - :redundant_result_free_source a result-free crawl output sits in results.new for an already linked meeting
  # - :missing_meeting              the calendar points to a meeting id that doesn't exist
  # - :duplicate_calendar           more than one season calendar has this FIN id
  # - :multiple_sources             more than one source base is pending in results.new
  # - :pushed                       at least one SQL batch for the FIN id is in results.sent
  # - :outside_season               the row dates fall outside the season begin/end dates
  # - :unparsable_date              the row date text couldn't be parsed
  # - :possible_unlinked_meeting    :link_not_crawled row whose dates include the date of a link candidate
  #                                 calendar (no FIN id yet): a local meeting (e.g. imported from FICR) may
  #                                 just need linking; automatic crawls skip these rows
  # - :prepare_held                 the operator held the row's source (no automatic prepare, phase 10)
  # - :newer_crawl                  the LT2 crawl file is newer than the LT4 working copy the Data-Fix steps read
  #                                 (0.10.99: informational only; the steps and their checks ignore the LT2 then)
  # - :link_adopted                 the row has no URL on the FIN summary page: its link comes from the FIN 'Eventi'
  #                                 calendar (SeasonBoard::CalendarIndex, 0.10.102)
  # - :removed_from_fin             FIN removed the row from the summary page (not a rename), while something local
  #                                 exists for its FIN id (Builder, 0.10.103): no crawl action, never crawled
  #                                 automatically, unless also :eventi_listed
  # - :eventi_listed                (0.20.8) a :removed_from_fin row the FIN 'Eventi' calendar still lists: its link
  #                                 comes from there (CalendarIndex#eventi_url_for) and it keeps its crawl actions and
  #                                 the results re-check
  # - :results_arrived              (0.20.9) the source in review is result-free (header or manifest) while results of the
  #                                 FIN id are on disk (SeasonBoard::ResultsHandover.candidate): the planner hands it over
  #                                 by itself unless steps were edited; otherwise the board button "Switch to the results"
  #
  class RowFlags
    FLAGS = %i[
      busy crawl_failed extract_failed pdf_extract_failed manifest_pdf_pending redundant_result_free_source missing_meeting
      duplicate_calendar multiple_sources pushed outside_season unparsable_date possible_unlinked_meeting prepare_held
      newer_crawl link_adopted removed_from_fin eventi_listed results_arrived crawl_fallback crawl_offered pdf_turned_good
    ].freeze

    # Localized tooltip of a row flag (i18n 'season_board.flag_tooltips'): :link_adopted names the date of the 'Eventi'
    # calendar file the link comes from (+row+: a Row, or anything else, e.g. a Snapshot::Row, which gives '?').
    def self.tooltip(flag, row)
      date = row.adopted_link&.calendar_date if flag.to_s == 'link_adopted' && row.respond_to?(:adopted_link)
      I18n.t("season_board.flag_tooltips.#{flag}", date: date ? date.strftime('%d/%m/%Y') : '?')
    end

    def initialize(season:, db_index:)
      @season = season
      @db_index = db_index
    end

    # FIN ids used by more than one season calendar (Set, memoized).
    def duplicate_fin_event_ids
      @duplicate_fin_event_ids ||= @db_index.duplicate_fin_event_ids.to_set
    end

    # Returns the Array of flags (Symbols, in FLAGS order) for the row facts
    # (StateResolver::Facts), its resolved state, its activity Hash & busy overlay.
    # +unlinked_dates+: dates (Date) of the season link candidate calendars (Builder.link_candidates);
    # +link_adopted+: true when the row's URL comes from the FIN 'Eventi' calendar (Builder, CalendarIndex);
    # +removed+: true for a row FIN removed from the summary page (Builder, 0.10.103); +eventi_listed+: a removed row
    # still listed by the FIN 'Eventi' calendar (0.20.8).
    def call(facts, state, activity, busy, unlinked_dates: [], link_adopted: false, removed: false, eventi_listed: false) # rubocop:disable Metrics/ParameterLists
      flags = {
        busy: busy, link_adopted: link_adopted, removed_from_fin: removed, eventi_listed: removed && eventi_listed,
        possible_unlinked_meeting: state == :link_not_crawled && unlinked_date_within?(facts.row_date, unlinked_dates),
        crawl_failed: activity[:crawl]&.failed?,
        unparsable_date: !facts.row_date.valid?,
        outside_season: facts.row_date.valid? && !within_season?(facts.row_date),
        prepare_held: facts.pipeline&.held?
      }.merge(extract_flags(activity[:extract]), link_flags(facts), disk_flags(facts.disk, facts.meeting, state), review_flags(facts))
      FLAGS.select { |flag| flags[flag] }
    end

    private

    # :results_arrived (0.20.9, SeasonBoard::ResultsHandover) or (0.20.31) :pdf_turned_good (its :pdf_good kind), and
    # else :newer_crawl (the results flag says more); with the flags of the source rule (#choice_flags).
    def review_flags(facts)
      candidate = ResultsHandover.candidate(facts.disk, facts.meeting)
      pdf_good = candidate&.kind == :pdf_good
      { results_arrived: candidate.present? && !pdf_good, pdf_turned_good: pdf_good, newer_crawl: candidate.nil? && newer_crawl?(facts) }
        .merge(choice_flags(facts))
    end

    # (0.20.31) The source rule of a row holding a linked provider crawl (DataFix::SourceChoice on the disk entry):
    # :crawl_fallback (the crawl stands in for the result PDF) or :crawl_offered (not chosen: the PDF is not read yet,
    # or the provider did not pass the parity measure). None once the meeting has results.
    def choice_flags(facts)
      choice = facts.disk&.source_choice
      return {} if choice.nil? || facts.meeting&.results?

      { crawl_fallback: choice.crawl?, crawl_offered: choice.none? }
    end

    # A failed latest extraction: a manifest one, or (P11b, its 'pdf' marker) an automatic result-PDF one.
    def extract_flags(entry)
      return {} unless entry&.failed?

      entry.pdf_extraction? ? { pdf_extract_failed: true } : { extract_failed: true }
    end

    def link_flags(facts)
      {
        missing_meeting: facts.calendar&.meeting_id && facts.meeting.nil?,
        duplicate_calendar: facts.fin_event_id && duplicate_fin_event_ids.include?(facts.fin_event_id)
      }
    end

    def disk_flags(disk, meeting, state)
      return {} unless disk

      {
        manifest_pdf_pending: disk.manifest_pending? && state != :manifest_pending,
        redundant_result_free_source: meeting && disk.result_free_source,
        multiple_sources: disk.sources.many?(&:files?),
        pushed: disk.sql_sent_paths.any?
      }
    end

    # The active source has an LT4 working copy (PipelineIndex.working_copy) and its LT2 is newer than it.
    def newer_crawl?(facts)
      source = PipelineIndex.active_source(facts.disk)
      return false unless source&.lt2_path && source.lt4_path

      working = PipelineIndex.working_copy(facts.pipeline&.source_path, source)
      return false if working.to_s == source.lt2_path.to_s

      File.mtime(source.lt2_path) > File.mtime(working) + PipelineIndex::FRESH_TOLERANCE
    rescue SystemCallError
      false
    end

    def unlinked_date_within?(row_date, dates)
      row_date.valid? && dates.any? { |date| date.between?(row_date.first_date, row_date.last_date) }
    end

    def within_season?(row_date)
      return true if @season.begin_date.blank? || @season.end_date.blank?

      row_date.first_date >= @season.begin_date && row_date.last_date <= @season.end_date
    end
  end
end

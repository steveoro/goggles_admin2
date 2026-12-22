# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::SeasonRows
  #
  # (0.20.48) The rows (SeasonRow) of a season of a year pair other than the board's FIN season, built live from the same
  # per-season indexes as the board (DbIndex, DiskIndex, PipelineIndex); nothing is stored and nothing automatic acts on
  # them. One row per calendar row (its date: Builder.calendar_date) and per meeting no calendar row links (its header
  # date); a FINA / LEN season with neither gets one :season row (its start date). A source waiting in results.new joins
  # a row only through a stored link: its FIN id equal to the calendar row's, else the meeting id its Phase 1 resolved
  # (PhaseOneMeeting); otherwise it is a :source row of its own, listed after the dated rows.
  # Status, first match: cancelled (calendar row or meeting) > pending (a source joined) > in (results in the DB) >
  # upcoming (dated after today) > missing.
  #
  class SeasonRows
    # PipelineIndex state => row detail.
    # (0.20.53) the stages of the catch-up of a year pair, in this order (PipelineIndex::Facts predicates): stopped after
    # Phase 1 as already in the DB, Phase 5 waiting for the commit of another source, ready up to step 4.
    CATCH_UP_DETAILS = %i[already_imported collision_wait awaiting_turn].freeze
    BUSY_STATES = %i[preparing prepare_queued].freeze
    PIPELINE_DETAILS = { preparing: :preparing, prepare_queued: :preparing, prepare_failed: :prepare_failed,
                         needs_review: :needs_review, ready_to_commit: :ready_to_commit }.freeze

    def initialize(season:, today: Date.current, data_dir: DiskIndex.default_data_dir, db_index: nil, disk_index: nil, # rubocop:disable Metrics/ParameterLists
                   pipeline_index: nil)
      @season = season
      @today = today
      @db_index = db_index || DbIndex.new(season_id: season.id)
      @disk_index = disk_index || DiskIndex.new(season_id: season.id, data_dir:)
      @pipeline_index = pipeline_index || PipelineIndex.new(season_id: season.id)
    end

    # Array of SeasonRow: the dated rows by date (then key), the rows without a date after them, the :source rows last.
    def call
      drafts = calendar_drafts + meeting_drafts
      drafts << season_draft if drafts.empty? && YearPairs.championship?(@season)
      loose = join_sources(drafts)
      drafts.sort_by { |draft| [draft[:date] ? 0 : 1, draft[:date] || Date.new(0), draft[:key]] }.map { |draft| build(draft) } +
        loose.map { |draft| build(draft) }
    end

    private

    def prefix = "#{@season.id}-"

    def calendar_drafts
      @db_index.calendars.map do |cal|
        meeting = cal.meeting
        { kind: :calendar, key: "#{prefix}c#{cal.id}", date: Builder.calendar_date(cal), name: cal.meeting_name.presence || meeting&.description,
          place: cal.meeting_place, calendar_id: cal.id, fin_event_id: cal.fin_event_id, cancelled: cal.cancelled? || meeting&.cancelled? }
          .merge(meeting_facts(meeting))
      end
    end

    def meeting_drafts
      @db_index.meetings_without_calendar.map do |info|
        { kind: :meeting, key: "#{prefix}m#{info.id}", date: info.header_date, name: info.description, cancelled: info.cancelled? }
          .merge(meeting_facts(info))
      end
    end

    def meeting_facts(info)
      return {} unless info

      { meeting_id: info.id, mir_count: info.mir_count, mrr_count: info.mrr_count, results: info.results? }
    end

    def season_draft = { kind: :season, key: "#{prefix}s", date: @season.begin_date, name: @season.description }

    # Ties each pending disk entry to its row (the row's :entry); returns the :source drafts of the others, a second
    # entry tied to a row already holding one included, naming that row (0.20.49: a row shows one waiting file, nothing
    # is hidden). The FIN id is the row's own link: those entries take their rows first, then the Phase 1 ones.
    def join_sources(drafts)
      by_meeting = first_by(drafts, :meeting_id)
      fin_claims(drafts).filter_map do |entry, source, fin_target|
        tie(entry, source, fin_target || by_meeting[phase_one_meeting_id(source)])
      end
    end

    # [entry, active source, row of its FIN id] of every pending entry, the rows of a FIN id already holding their entry.
    def fin_claims(drafts)
      by_fin = fin_targets(drafts)
      pending_entries.map { |entry| [entry, PipelineIndex.active_source(entry), by_fin[entry.fin_event_id&.to_s]] }
                     .each { |entry, _source, target| target[:entry] ||= entry if target }
    end

    # Ties +entry+ to the +target+ row: nil when the row holds it or takes it, else the entry's :source draft (naming the
    # row when the row already shows another file).
    def tie(entry, source, target)
      return source_draft(entry, source) unless target
      return if target[:entry].equal?(entry)
      return source_draft(entry, source, tied_to: target[:name]) if target[:entry]

      target[:entry] = entry
      nil
    end

    # FIN event id => the calendar draft, by the rule of DbIndex#calendars_by_fin_id (of two calendar rows sharing a
    # FIN id, the one linked to a meeting, then the lowest id; 0.20.49).
    def fin_targets(drafts)
      by_calendar = drafts.select { |draft| draft[:kind] == :calendar }.index_by { |draft| draft[:calendar_id] }
      @db_index.calendars_by_fin_id.transform_values { |cal| by_calendar[cal.id] }.compact
    end

    # Hash of the non-nil values of +field+ => the first draft having it.
    def first_by(drafts, field)
      drafts.each_with_object({}) { |draft, hash| hash[draft[field]] ||= draft if draft[field] }
    end

    # The meeting id of the source's Phase 1: the file named after its working copy, else the one DiskIndex found
    # (phase files named after the LT2 of an LT2 + LT4 pair; 0.20.49).
    def phase_one_meeting_id(source)
      return unless source

      PhaseOneMeeting.id_for(PipelineIndex.working_copy(nil, source)) || PhaseOneMeeting.id_in(source.phase_paths[1])
    end

    def source_draft(entry, source, tied_to: nil)
      base = source&.base || entry.bases.first
      { kind: :source, key: "#{prefix}src-#{base}", date: nil, name: base, entry:, tied_to: }
    end

    # Disk entries with a source or a commit SQL waiting; a manifest PDF waiting alone is left out (manifests are extracted
    # for the board's FIN season only: a past season keeps dozens of them, never extracted).
    def pending_entries
      (@disk_index.entries.values + @disk_index.unmatched).select { |entry| entry.sources.any? || entry.sql_pending? }
                                                          .uniq.sort_by { |entry| entry.bases.first.to_s }
    end

    def build(draft)
      entry = draft[:entry]
      source = entry && PipelineIndex.active_source(entry)
      facts = entry && @pipeline_index.for_entry(entry)
      SeasonRow.new(
        season_id: @season.id, season_type_code: @season.season_type&.code, **draft.slice(:kind, :key, :date, :name, :place, :calendar_id),
        meeting_id: draft[:meeting_id], mir_count: draft[:mir_count].to_i, mrr_count: draft[:mrr_count].to_i,
        status: status_for(draft, entry), detail: entry && detail_for(entry, source, facts), source_path: source&.review_path,
        review_phase: facts ? facts.review_step : source&.phase, tied_to: draft[:tied_to]
      )
    end

    def status_for(draft, entry)
      return :cancelled if draft[:cancelled]
      return :pending if entry
      return :in if draft[:results]

      draft[:date] && draft[:date] > @today ? :upcoming : :missing
    end

    def detail_for(entry, source, facts)
      pipeline_detail(facts) || file_detail(entry, source)
    end

    # (0.20.53) a job at work first, then the stages of the catch-up of a year pair (SeasonBoard::CatchUp), then the
    # pipeline state (nil without one).
    def pipeline_detail(facts)
      return nil unless facts

      state = facts.state_and_detail&.first
      return PIPELINE_DETAILS[state] if BUSY_STATES.include?(state)

      CATCH_UP_DETAILS.find { |detail| facts.public_send(:"#{detail}?") } || PIPELINE_DETAILS[state]
    end

    def file_detail(entry, source)
      return :sql_pending if source.nil? && entry.sql_pending?
      return :in_review if source&.in_review?

      :waiting
    end
  end
end

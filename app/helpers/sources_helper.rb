# frozen_string_literal: true

#
# = SourcesHelper
#
# View helpers of the Sources area (phase 15). The templates call these instead of naming the Sources::* constants:
# inside an ActionView template a bare 'Sources' resolves to ActionView::Template::Sources.
#
module SourcesHelper
  # The tabs of the Sources area for the season shown.
  def sources_tabs(active)
    render(Sources::TabsComponent.new(active:, season_id:))
  end

  # The season selector reloading +path+.
  def sources_season_selector(path)
    render(Sources::SeasonSelectorComponent.new(season_id:, options: season_options, path:))
  end

  # A Sources::FileTableComponent (see its params).
  def sources_file_table(**options)
    render(Sources::FileTableComponent.new(**options))
  end

  # The stored outcome of the last scan of a PDF.
  def sources_scan_result(scan, pdf_path)
    render(Sources::PdfScanResultComponent.new(scan:, pdf_path:))
  end

  # The report card of the last extraction of a PDF (an extraction PdfResults::ScanState or nil).
  def sources_extraction_report(extraction, pdf_path)
    draft = PdfResults::ProfileDraftState.read(pdf_path) if extraction&.no_profile?
    render(Sources::PdfExtractionReportComponent.new(state: extraction, relative: file_guard.relative(pdf_path), draft:))
  end

  # True when Sources::FilePolicy allows +action+ (:edit, :rename, :delete) on a Sources::FolderListing::Entry.
  # The "Draft a layout profile" form of a PDF (+draft+: its last ProfileDraftState, nil when never drafted).
  def sources_pdf_profile_draft_form(relative, draft)
    render(Sources::PdfProfileDraftFormComponent.new(relative:, busy: draft&.pending?, again: draft.present?))
  end

  # The trial card of a layout profile (the stored proposal, or the edited text when +tried+).
  def sources_pdf_profile_trial(trial, tried: false)
    render(Sources::PdfProfileTrialComponent.new(trial:, tried:))
  end

  def sources_file_allowed?(action, entry)
    Sources::FilePolicy.allowed?(action, entry.relative_path, size: entry.size.to_i)
  end

  def sources_read_only_folder?(relative_path) = Sources::FilePolicy.read_only_folder?(relative_path)

  # The confirmation of an Archive / Move back button (a Sources::Archive::Buttons::Button): the files (the first ten,
  # then their count) and the folder.
  def sources_archive_confirm(button)
    names = button.group.files.map { |file| File.basename(file) }
    files = names.first(10).join(', ')
    files += " #{t('sources.files.archive_more', count: names.size - 10)}" if names.size > 10
    note = button.direction == :archive ? t("sources.files.archive_notes.#{button.group.kind}") : nil
    t("sources.files.#{button.direction}_confirm", files:, folder: button.destination, count: names.size, note:)
  end

  # True for a '.done' folder whose files can only be moved back from here (pdfs.done/<season>).
  def sources_move_back_only_folder?(relative_path)
    Sources::Archive.working_folder_for("#{relative_path}/x").present? && sources_read_only_folder?(relative_path)
  end

  # == Crawler tab (Sources::CrawlKinds)

  def sources_url_kinds = Sources::CrawlKinds::URL_KINDS

  def sources_calendar_sub_menus = Sources::CrawlKinds::CALENDAR_SUB_MENUS

  def sources_crawl_example(kind) = Sources::CrawlKinds::EXAMPLES[kind]

  # [label, value] options of the pool length of a Microplus crawl.
  def sources_pool_lengths = Sources::CrawlKinds::POOL_LENGTHS.map { |length| ["#{length} m", length] }

  # (0.20.30) True for a crawl kind whose LT4 can carry the board row it belongs to (FICR, Go&Swim).
  def sources_crawl_linkable?(kind) = Sources::CrawlLink::PROVIDERS.include?(kind)

  # (0.20.30) [label, FIN event id] options of the board rows a provider crawl can be linked to ('<first day> <name> (<id>)').
  def sources_board_row_options(rows)
    rows.map { |row| [[row.first_date&.iso8601, row.name, "(#{row.fin_event_id})"].compact.join(' '), row.fin_event_id] }
  end

  def sources_crawl_site_link(kind) = Sources::CrawlKinds::SITE_LINKS[kind]

  def sources_year_text(season) = Sources::CrawlKinds.year_text_for(season)

  # == Other constants of the pages

  def sources_calendar_groups = Sources::Index::Calendars::GROUPS

  def sources_manifest_batch_size = Sources::ManifestsController::BATCH_SIZE

  def sources_folder_max_entries = Sources::FolderListing::MAX_ENTRIES

  def sources_pdf_scan_ping_id = PdfScanJob::NOTIFY_DOM_ID
end

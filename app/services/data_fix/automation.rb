# frozen_string_literal: true

module DataFix
  #
  # = DataFix::Automation
  #
  # The kill switches of the pipeline automation (phase 10), read by SeasonBoard::PipelinePlanner before every enqueue,
  # by the crawl planners and by the jobs at start when they run for an automatic request:
  #
  # - :enabled      ('automation.enabled', master): automatic crawls, extractions and prepares;
  # - :auto_extract ('automation.auto_extract'): unattended manifest extraction (LLM engine);
  # - :auto_prepare ('automation.auto_prepare'): unattended Data-Fix prepares (phases 1-5, never a commit);
  # - :auto_calendar ('automation.auto_calendar', 0.10.103): the unattended crawl of the FIN 'Eventi' calendar after a
  #   FIN change and once a day (SeasonBoard::CalendarPlanner, through SeasonBoard::Scheduler.calendar_crawl!);
  # - :auto_pdf_extract ('automation.auto_pdf_extract', P11b): the unattended extraction of the result PDFs with a
  #   layout profile (SeasonBoard::PdfExtractPlanner, through SeasonBoard::Scheduler.pdf_extract!). OPT-IN: off by
  #   default (OPT_IN).
  # - :auto_crawl_fallback ('automation.auto_crawl_fallback', 0.20.30): the unattended prepare of a provider crawl
  #   (FICR, Go&Swim) linked to a board row (SeasonBoard::PipelinePlanner, DataFixPrepareJob), the fallback of a row
  #   whose result PDF is not read. OPT-IN: off until the provider passes its parity check
  #   (docs/plans/ficr-crawl-fallback-design.md, K5).
  # - :auto_external_watch ('automation.auto_external_watch', 0.20.32): the daily check of the FICR and Go&Swim event
  #   lists (ExternalWatchJob, origin 'auto'). OPT-IN: with it off the app sends no request to those sites by itself
  #   (the board's Check button does).
  # - :auto_external_crawl ('automation.auto_external_crawl', 0.20.34): the automatic crawl of the sure FICR / Go&Swim
  #   matches of ended meetings without results (ExternalWatch::CrawlPlanner, SourceCrawlJob origin 'auto'). OPT-IN:
  #   with it off only the board's "Crawl from ..." buttons crawl a listing.
  #
  # Every switch but the OPT_IN ones defaults to on (Ops::Setting keys, values true/false); an OPT_IN switch is on only
  # once stored true. The environment variable ADMIN2_AUTOMATION=0 (also 'false' / 'off') forces all of them off,
  # without touching the stored values. Without the ops DB (not configured / not migrated) the master switch keeps its
  # default (the automatic crawls work as before), while the sub-switches are off: their attempt counts, leases, run
  # rows, states and attempt times live in the ops DB.
  #
  # Fail closed: a switch that cannot be READ (e.g. a locked ops SQLite DB, any error after one retry) counts as OFF,
  # so a stored "off" can never be read as "on" by automatic work. The operator buttons do not read the switches.
  #
  # == Usage
  #   DataFix::Automation.enabled?                 # => master switch
  #   DataFix::Automation.enabled?(:auto_prepare)  # => master AND auto_prepare
  #   DataFix::Automation.store!(:auto_extract, false, user_id: current_user.id)
  #
  module Automation
    SWITCHES = %i[
      enabled auto_extract auto_prepare auto_calendar auto_pdf_extract auto_crawl_fallback auto_external_watch auto_external_crawl
    ].freeze
    # Switches off until the operator turns them on (default false; not counted by #paused?).
    OPT_IN = %i[auto_pdf_extract auto_crawl_fallback auto_external_watch auto_external_crawl].freeze
    KEYS = SWITCHES.index_with { |switch| "automation.#{switch}" }.freeze
    ENV_KEY = 'ADMIN2_AUTOMATION'
    ENV_OFF_VALUES = %w[0 false off no].freeze
    EVENT_KIND = 'automation.switched'

    # One switch as shown by the UI: +stored+ is the stored value, +effective+ what the planner obeys.
    Switch = Data.define(:key, :stored, :effective) do
      # 'on', 'paused' (stored on, but off because of the master switch, the env override or the ops DB) or 'off'.
      def state
        if effective then 'on'
        elsif stored then 'paused'
        else 'off'
        end
      end
    end

    module_function

    # True when the switch is effectively on: the env override is not set, the master switch is on and (for a
    # sub-switch) the sub-switch is on too.
    def enabled?(switch = :enabled)
      switch = check!(switch)
      return false if env_off?
      return false unless stored(:enabled)
      return true if switch == :enabled

      Ops.available? && stored(switch)
    end

    # Stored value of the switch (default: true, false for an OPT_IN switch); without the ops DB the master switch is
    # true, the others false. An unreadable switch is false (fail closed, see the module notes).
    def stored(switch)
      switch = check!(switch)
      return switch == :enabled unless Ops.available?
      return read_setting(KEYS.fetch(switch), default: false) == true if OPT_IN.include?(switch)

      read_setting(KEYS.fetch(switch)) != false
    rescue StandardError => e
      Rails.logger.warn("[DataFix::Automation] switch #{switch} unreadable, counted as off: #{e.class}: #{e.message}")
      false
    end

    # The stored value (+default+ when never stored); raises when the ops DB cannot be read (one retry when busy).
    def read_setting(key, default: true)
      Ops::Setting.fetch(key, default)
    rescue ActiveRecord::StatementTimeout
      Ops::Setting.fetch(key, default)
    end

    # True when ADMIN2_AUTOMATION forces every switch off.
    def env_off?
      ENV_OFF_VALUES.include?(ENV.fetch(ENV_KEY, '').to_s.strip.downcase)
    end

    # The switches (Array of Switch), for the dashboard and the Season board header.
    def switches
      SWITCHES.map { |switch| Switch.new(key: switch, stored: stored(switch), effective: enabled?(switch)) }
    end

    # True when anything is off (master off, a sub-switch off, the env override, or the ops DB missing). An OPT_IN
    # switch left off is the normal state, not a pause.
    def paused?
      (SWITCHES - OPT_IN).any? { |switch| !enabled?(switch) }
    end

    # Stores the switch (true/false) and records an 'automation.switched' event. Returns the stored value, or nil
    # without the ops DB.
    def store!(switch, value, user_id: nil)
      switch = check!(switch)
      value = ActiveModel::Type::Boolean.new.cast(value) == true
      Ops.safely do
        next unless Ops.available?

        Ops::Setting.store!(KEYS.fetch(switch), value)
        Ops.record_event!(kind: EVENT_KIND, level: value ? 'info' : 'warning', actor: 'operator',
                          subject_type: 'setting', subject_key: KEYS.fetch(switch),
                          data: { 'switch' => switch.to_s, 'value' => value, 'user_id' => user_id }, link_path: '/#dashboard-system')
        value
      end
    end

    def check!(switch)
      sym = switch.to_s.to_sym
      raise ArgumentError, "unknown automation switch #{switch.inspect}" unless SWITCHES.include?(sym)

      sym
    end
  end
end

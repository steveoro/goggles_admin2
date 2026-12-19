# frozen_string_literal: true

module Import
  module Solvers
    # Phase1Solver: builds the minimal phase file for Step 1 (Sessions)
    # Entities handled:
    # - Season (resolved from path or param)
    # - Meeting (basic header, name/URL/dates)
    # - MeetingSession (>=1; based on dates)
    # - SwimmingPool (one per session, linked to City)
    # - City (optional, linked to SwimmingPool)
    #
    # Input sources:
    # - LT2 canonical header (preferred when present)
    # - LT4 header (meeting name, dates) + operator-fed fields in UI
    #
    # Output:
    # - <original>.phase1.json via PhaseFileManager, with only phase 1 payload
    #   and metadata (schema_version, created_at, source_path, checksums).
    #
    class Phase1Solver # rubocop:disable Metrics/ClassLength
      include SessionHashBuilder

      # (+progress+ is accepted for a uniform solver interface: the Phase 1 build reports no progress)
      def initialize(season:, logger: Rails.logger, progress: nil)
        @season = season
        @logger = logger
        @progress = progress || Import::Progress::Null.new
      end

      # Build and persist phase1 file
      #
      # opts:
      # - :source_path (String, required)
      # - :data_hash (Hash, optional; pre-loaded JSON)
      # - :lt_format (Integer, 2 or 4)
      # - :phase_path (String, optional custom output path)
      #
      # Returns: written payload (Hash)
      def build!(opts = {})
        source_path = opts.fetch(:source_path)
        lt_format = opts.fetch(:lt_format, 2).to_i
        data_hash = opts[:data_hash] || JSON.parse(File.read(source_path))
        meeting_name = extract_meeting_name(data_hash, lt_format)

        payload = {
          'season_id' => @season.id,
          'name' => meeting_name, # Form input
          'description' => meeting_name, # meeting.description field
          'meetingURL' => extract_meeting_url(data_hash, lt_format),
          'manifestURL' => data_hash['manifestURL'],
          'dateYear1' => nil,
          'dateMonth1' => nil,
          'dateDay1' => nil,
          'dateYear2' => nil,
          'dateMonth2' => nil,
          'dateDay2' => nil,

          # Needed for meeting creation:
          'header_date' => nil, # TODO: meeting.header_date field, ISO date from dateYear1, dateMonth1, dateDay1
          'code' => nil, # TODO: generate
          'header_year' => nil, # TODO: dateYear1
          'edition' => data_hash['edition'],
          'max_individual_events' => data_hash['maxIndividualEvents'],
          'max_individual_events_per_session' => data_hash['maxIndividualEventsPerSession'],

          # Pool fields and sessions:
          'venue1' => extract_venue(data_hash, lt_format),
          'address1' => extract_address(data_hash, lt_format),
          'poolLength' => extract_pool_length(data_hash, lt_format),
          'meeting_session' => [] # UI will add sessions/pools/cities
        }

        # Manifest-extracted sources create manifest-only meetings on commit:
        payload['manifest'] = true if data_hash.dig('_meta', 'meeting_only') == true
        # (0.20.30) The FIN event id a provider crawl (FICR, Go&Swim) carries for its board row, read as a FIN URL would be:
        linked_id = FINEventId.of_source(data_hash) unless FINEventId.parse_any(payload['meetingURL'], payload['manifestURL'])
        payload['fin_event_id'] = linked_id if linked_id

        # Dates
        set_dates!(payload, data_hash, lt_format)

        # Meeting already linked to the same FIN event (e.g. committed earlier from its
        # manifest): select it and reuse its curated data and sessions.
        fin_id = FINEventId.of_source(payload)
        linked_meeting = find_meeting_by_fin_event_id(fin_id)
        hydrate_from_meeting!(payload, linked_meeting, fin_id) if linked_meeting

        # Find potential meeting matches
        payload['meeting_fuzzy_matches'] = find_meeting_matches(payload)
        prepend_fuzzy_match!(payload, linked_meeting) if linked_meeting

        # Sessions from the linked DB meeting, or auto-filled from parsed date fields
        fill_sessions_from_meeting!(payload, linked_meeting) if linked_meeting
        auto_fill_sessions!(payload, data_hash) if payload['meeting_session'].blank?

        # Write phase file
        phase_path = opts[:phase_path] || default_phase_path_for(source_path, 1)
        pfm = PhaseFileManager.new(phase_path)
        meta = {
          'generator' => self.class.name,
          'source_path' => source_path,
          'generated_at' => Time.now.utc.iso8601,
          'season_id' => @season.id,
          'layoutType' => lt_format,
          'phase' => 1,
          'parent_checksum' => pfm.checksum(source_path)
        }
        # (0.20.31) The source rule of a linked provider crawl, or of a PDF's LT4 with a linked crawl (outside the digest):
        choice = DataFix::SourceChoiceLookup.call(source_path)
        meta['source_choice'] = choice.to_meta if choice
        pfm.write!(data: payload, meta: meta)
      end

      private

      def default_phase_path_for(source_path, phase_num)
        dir = File.dirname(source_path)
        base = File.basename(source_path, File.extname(source_path))
        File.join(dir, "#{base}-phase#{phase_num}.json")
      end

      def extract_meeting_name(hsh, layout_type)
        return hsh['name'] if layout_type == 2

        hsh['meetingName'].presence || hsh['title']
      end

      def extract_meeting_url(hsh, layout_type)
        return hsh['meetingURL'] if layout_type == 2

        hsh['meetingURL']
      end

      def extract_venue(hsh, layout_type)
        return hsh['venue1'] if layout_type == 2

        hsh['venueName'].presence || hsh['place']
      end

      def extract_address(hsh, layout_type)
        return hsh['address1'] if layout_type == 2

        hsh['venueAddress'].presence || hsh['place']
      end

      def extract_pool_length(hsh, _lt) # rubocop:disable Naming/MethodParameterName
        hsh['poolLength']
      end

      def set_dates!(out, hsh, layout_type)
        if layout_type == 2
          # Preserve LT2 date fields as-is
          out['dateYear1'] = hsh['dateYear1']
          out['dateMonth1'] = hsh['dateMonth1']
          out['dateDay1'] = hsh['dateDay1']
          out['dateYear2'] = hsh['dateYear2']
          out['dateMonth2'] = hsh['dateMonth2']
          out['dateDay2'] = hsh['dateDay2']
        elsif layout_type == 4
          if hsh['dates'].is_a?(String)
            parts = hsh['dates'].split(',')
            if parts[0]
              y, m, d = parts[0].split('-')
              assign_date_parts(out, '1', y, m, d)
            end
            if parts[1]
              y2, m2, d2 = parts[1].split('-')
              assign_date_parts(out, '2', y2, m2, d2)
            end
          end
        end
      end

      def assign_date_parts(out, idx, y, m, d) # rubocop:disable Naming/MethodParameterName
        return unless y && m && d

        out["dateYear#{idx}"]  = y
        out["dateMonth#{idx}"] = month_name(m.to_i)
        out["dateDay#{idx}"]   = d
      end

      def month_name(i) # rubocop:disable Naming/MethodParameterName
        %w[Gennaio Febbraio Marzo Aprile Maggio Giugno Luglio Agosto Settembre Ottobre Novembre Dicembre][i - 1]
      rescue StandardError
        nil
      end

      # Builds payload['meeting_session'] from the parsed date fields.
      # When the source carries an explicit 'manifestSessions' list (extracted
      # manifest pipeline), builds one session per listed date instead - this
      # also supports meetings spanning more than 2 days.
      # Fuzzy matches are stored as candidates only; meeting.id remains nil
      # until the user explicitly selects a match in the UI.
      def auto_fill_sessions!(payload, data_hash = nil)
        manifest_sessions = data_hash.is_a?(Hash) ? data_hash['manifestSessions'] : nil
        if manifest_sessions.is_a?(Array) && manifest_sessions.any?
          payload['meeting_session'] = manifest_sessions.map.with_index do |sess, idx|
            build_session_hash_from_fields(
              session_order: sess['session_order'].to_i.positive? ? sess['session_order'].to_i : idx + 1,
              scheduled_date: sess['date'],
              pool_name: payload['venue1'],
              address: payload['address1'],
              pool_length: payload['poolLength'],
              city_name: data_hash['cityName']
            )
          end
          payload['header_date'] ||= payload['meeting_session'].first['scheduled_date']
          return
        end

        sessions = []
        iso_date1 = parse_iso_date(payload['dateDay1'], payload['dateMonth1'], payload['dateYear1'])
        if iso_date1
          sessions << build_session_hash_from_fields(
            session_order: 1,
            scheduled_date: iso_date1,
            pool_name: payload['venue1'],
            address: payload['address1'],
            pool_length: payload['poolLength']
          )
          # Also set header_date from first session date when not already set
          payload['header_date'] ||= iso_date1
        end

        iso_date2 = parse_iso_date(payload['dateDay2'], payload['dateMonth2'], payload['dateYear2'])
        if iso_date2
          sessions << build_session_hash_from_fields(
            session_order: 2,
            scheduled_date: iso_date2,
            pool_name: payload['venue1'],
            address: payload['address1'],
            pool_length: payload['poolLength']
          )
        end

        payload['meeting_session'] = sessions
      end

      # Converts the legacy 3-field date (day, month-name, year) into an ISO string.
      # Returns nil when any required component is blank.
      def parse_iso_date(date_day, date_month, date_year)
        return if date_day.blank? || date_month.blank? || date_year.blank?

        Parser::SessionDate.from_l2_result(date_day, date_month, date_year)
      rescue StandardError
        nil
      end

      # Returns the Meeting linked to the most recent calendar row of the current season
      # having the given FIN event ID as results_code, or nil.
      def find_meeting_by_fin_event_id(fin_id)
        return if fin_id.blank?

        meeting_id = GogglesDb::Calendar.unscoped
                                        .where(season_id: @season.id, results_code: fin_id)
                                        .where.not(meeting_id: nil)
                                        .order(id: :desc)
                                        .pick(:meeting_id)
        return unless meeting_id

        GogglesDb::Meeting.includes(meeting_sessions: { swimming_pool: :city }).find_by(id: meeting_id)
      rescue StandardError => e
        @logger&.warn("Phase1Solver: error finding meeting by FIN event ID #{fin_id}: #{e.message}")
        nil
      end

      # Overwrites the crawled meeting header with the DB values, so that the commit
      # does not replace curated columns with the page text (mirrors the fields filled
      # by the meeting autocomplete in the Phase 1 form, plus the columns that
      # Import::Committers::Meeting would otherwise default: notes, autofilled, allows_under25).
      def hydrate_from_meeting!(payload, meeting, fin_id)
        payload.merge!(
          'id' => meeting.id,
          'name' => meeting.description,
          'description' => meeting.description,
          'code' => meeting.code,
          'header_date' => meeting.header_date&.iso8601,
          'header_year' => meeting.header_year,
          'edition' => meeting.edition,
          'edition_type_id' => meeting.edition_type_id,
          'timing_type_id' => meeting.timing_type_id,
          'cancelled' => meeting.cancelled,
          'confirmed' => meeting.confirmed,
          'max_individual_events' => meeting.max_individual_events,
          'max_individual_events_per_session' => meeting.max_individual_events_per_session,
          'notes' => meeting.notes,
          'autofilled' => meeting.autofilled,
          'allows_under25' => meeting.allows_under25,
          'meeting_match' => { 'source' => 'fin_event_id', 'fin_event_id' => fin_id, 'meeting_id' => meeting.id }
        )
        # An existing meeting keeps its own manifest flag (same as selecting it in the form):
        payload.delete('manifest')
      end

      def prepend_fuzzy_match!(payload, meeting)
        others = payload['meeting_fuzzy_matches'].reject { |match| match['id'] == meeting.id }
        payload['meeting_fuzzy_matches'] = [{ 'id' => meeting.id, 'description' => meeting.description }] + others
      end

      # Same as Phase1SessionRescanner#rebuild_sessions_from_meeting.
      def fill_sessions_from_meeting!(payload, meeting)
        payload['meeting_session'] = meeting.meeting_sessions.order(:session_order).map { |ms| build_session_hash(ms) }
      end

      # Find potential meeting matches by searching for meetings with similar description in the same season
      # Returns array of hashes with id and description
      def find_meeting_matches(payload)
        return [] unless payload['name'].present? && payload['season_id'].present?

        # Search for meetings with similar names in the same season
        search_term = payload['name'].to_s.strip
        GogglesDb::Meeting.where(season_id: payload['season_id'])
                          .where('description LIKE ?', "%#{search_term.split.first(3).join('%')}%")
                          .limit(10)
                          .map { |m| { 'id' => m.id, 'description' => m.description } }
      rescue StandardError => e
        @logger&.warn("Phase1Solver: error finding meeting matches: #{e.message}")
        []
      end
    end
  end
end

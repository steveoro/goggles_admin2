# frozen_string_literal: true

module PdfResults
  module Regress
    #
    # = PdfResults::Regress::Summary
    #
    # What pdf_results:regress keeps of one extraction (a PdfResults::Extraction::Result): a JSON-friendly Hash with
    # String keys.
    #
    #   { 'status' => 'ok' | 'no_profile' | 'failed' | ..., 'message' (only when not ok, PDF paths cut to their file name),
    #     'profile', 'profile_version',
    #     'counts' => { 'events', 'results', 'relays', 'errors', 'warnings' }, 'flags' => { code => count },
    #     'rows' => [row, ...] }
    #
    # One row per LT4 result, in the LT4 order, with the ROW_KEYS that have a value: the event code and gender (the
    # row's, else the event's), category, rank, heat and heat position, name ("<lastName> <firstName>" of the swimmer
    # dictionary; a relay's relay name, else its team) and year, team, timing, printed status, the disqualified and
    # out-of-race flags, the DSQ note, points, the number of laps and, for a relay, of its distinct swimmers, and a short
    # digest of the laps (distance, time, delta and, for a relay leg, its swimmer: a change of a lap time or of who swam
    # a leg shows on the row). The page of a result is not in the LT4, so not here.
    #
    module Summary
      ROW_KEYS = %w[event gender category rank heat heat_position name year team timing status disqualified out_of_race
                    notes points laps swimmers lap_digest].freeze
      LAP_KEYS = %w[distance timing delta swimmer].freeze
      COUNT_KEYS = %w[events results relays errors warnings].freeze
      # The absolute folder in front of a PDF file name ("/x/pdfs/242/a-res.pdf" => "a-res.pdf").
      PDF_FOLDER_RE = %r{(?<![\w.])(?:/[^/\s]+)+/(?=[^/]*?\.pdf\b)}i

      module_function

      # +result+: a PdfResults::Extraction::Result. => Hash (see the module notes)
      def call(result)
        status = result.status.to_s
        return { 'status' => status, 'message' => clean_message(result.message), 'rows' => [] } unless status == 'ok'

        lt4 = JSON.parse(File.read(result.lt4_path))
        report = result.report || {}
        meta = lt4['_meta'] || {}
        {
          'status' => status, 'profile' => meta['profile'] || result.profile_id, 'profile_version' => meta['profile_version'],
          'counts' => report.slice(*COUNT_KEYS), 'flags' => (report['flags'] || {}).sort.to_h, 'rows' => rows(lt4)
        }
      end

      # The message of an extraction not read, with each PDF path cut to its file name: the folder of a PDF (pdfs/ or
      # pdfs.done/, the data root) is no change of the reader.
      def clean_message(text) = text.to_s.gsub(PDF_FOLDER_RE, '')

      def rows(lt4)
        swimmers = lt4['swimmers'] || {}
        Array(lt4['events']).flat_map do |event|
          Array(event['results']).map { |row| row_of(event, row, swimmers) }
        end
      end

      def row_of(event, row, swimmers)
        relay = row['relay'] == true || event['relay'] == true
        {
          'event' => event['eventCode'], 'gender' => row['gender'].presence || event['eventGender'].presence,
          'category' => row['category'], 'rank' => row['ranking'], 'heat' => row['heat'], 'heat_position' => row['heat_position'],
          'team' => row['team'], 'timing' => row['timing'], 'status' => row['status'], 'disqualified' => row['disqualified'],
          'out_of_race' => row['out_of_race'], 'notes' => row['disqualification_notes'], 'points' => row['standard_points']
        }.merge(identity(row, relay, swimmers), lap_counts(row, relay)).compact.slice(*ROW_KEYS)
      end

      # 'laps' (count), 'lap_digest' and, for a relay, 'swimmers' (its distinct lap swimmers); nil when none.
      def lap_counts(row, relay)
        laps = Array(row['laps'])
        { 'laps' => laps.size.nonzero?, 'swimmers' => (laps.filter_map { |lap| lap['swimmer'] }.uniq.size.nonzero? if relay),
          'lap_digest' => lap_digest(laps) }
      end

      # The first 10 hex digits of the SHA1 of the laps' LAP_KEYS values; nil without laps.
      def lap_digest(laps)
        return if laps.empty?

        Digest::SHA1.hexdigest(laps.map { |lap| lap.values_at(*LAP_KEYS).join('|') }.join(';'))[0, 10]
      end

      # 'name' and 'year' of +row+: a relay's name or team; a swimmer's names and year from the dictionary.
      def identity(row, relay, swimmers)
        return { 'name' => row['relay_name'].presence || row['team'] } if relay

        swimmer = swimmers[row['swimmer']] || {}
        name = [swimmer['lastName'], swimmer['firstName']].compact.join(' ').presence || row['swimmer']
        { 'name' => name, 'year' => swimmer['year'] }
      end
    end
  end
end

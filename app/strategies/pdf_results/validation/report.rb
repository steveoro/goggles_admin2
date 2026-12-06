# frozen_string_literal: true

module PdfResults
  class Validation
    #
    # = PdfResults::Validation::Report
    #
    # The report Hash of PdfResults::Validation (string keys only, JSON-friendly; shape in the Validation notes),
    # built from the flags present on the document and on its results.
    #
    class Report
      Values = Lt4Writer::Values

      def initialize(document)
        @document = document
      end

      def to_h
        {
          'pages' => Array(@document.pages).size, 'events' => event_count, 'results' => results.size,
          'relays' => relays.size, 'relay_swimmers' => relays.sum { |result| named_members(result) },
          'rank_scopes' => rank_scopes, 'coverage' => coverage
        }.merge(flag_summary(flag_entries))
      end

      private

      def events
        Array(@document.events)
      end

      # 'flags', 'errors', 'warnings', 'ok' and 'flagged' (errors first, then in document order).
      def flag_summary(entries)
        errors = entries.count { |entry| entry['severity'] == 'error' }
        flagged = entries.each_with_index.sort_by { |entry, idx| [entry['severity'] == 'error' ? 0 : 1, idx] }
        {
          'flags' => entries.pluck('code').tally.sort.to_h, 'errors' => errors, 'warnings' => entries.size - errors,
          'ok' => errors.zero?, 'flagged' => flagged.first(FLAGGED_LIMIT).map(&:first)
        }
      end

      def results
        @results ||= events.flat_map { |event| Array(event.results).map { |result| [event, result] } }
      end

      def relays
        @relays ||= results.filter_map { |event, result| result if Values.event_info(event)&.dig(:relay) || event.relay == true }
      end

      def named_members(result)
        Array(result.swimmers).count { |member| Values.text(member.name) }
      end

      # Distinct events: code + title gender (the printed title when the code is unknown).
      def event_count
        events.map { |event| Values.event_label(event) }.uniq.size
      end

      # Events per RankScope ({ 'category' => n, 'heat' => n, 'event' => n }, scopes without events left out): the
      # :heat / :event ones get their ranks computed by Data-Fix Phase 5.
      def rank_scopes
        events.map { |event| RankScope.call(event).to_s }.tally.sort.to_h
      end

      def coverage
        stats = Array(@document.pages).select { |stat| stat.words.to_i.positive? }
        return { 'overall' => nil, 'worst_page' => nil } if stats.empty?

        overall = stats.sum { |stat| stat.assigned_words.to_i }.to_f / stats.sum { |stat| stat.words.to_i }
        worst = stats.min_by { |stat| PageChecks.ratio(stat) }
        { 'overall' => overall.round(4), 'worst_page' => { 'page' => worst.page, 'ratio' => PageChecks.ratio(worst).round(4) } }
      end

      def flag_entries
        list = Array(@document.flags).map { |flag| entry(flag, nil, nil) }
        results.each do |event, result|
          label = Values.event_label(event)
          name = Values.text(result.name) || Values.text(result.relay_name) || Values.text(result.team)
          Array(result.flags).each { |flag| list << entry(flag, label, name, result.page) }
        end
        list
      end

      def entry(flag, event, name, page = nil)
        {
          'page' => flag.page || page, 'event' => event, 'name' => name, 'code' => flag.code.to_s,
          'severity' => flag.severity.to_s == 'error' ? 'error' : 'warn', 'message' => flag.message.to_s
        }
      end
    end
  end
end

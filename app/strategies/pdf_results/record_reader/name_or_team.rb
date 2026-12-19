# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::NameOrTeam
    #
    # Settles the results flagged :name_or_team (Assembler, from FieldSheet#unsettled): a row whose name is stacked over
    # its team, printed with no value telling where the team starts (a GoAndSwim no-show prints no points), and whose
    # team text spans two lines or more. The flag's message is the text of the first of those lines: the end of a
    # wrapped name ("DOMENICA" / "EQUIPE SPORTIVA SRL SSD"), or the start of a wrapped team (GoAndSwim wraps long team
    # names too).
    #
    # When the team without that line is a team of the document (one of a result not so flagged) and the whole text is
    # none, the line goes to the end of the name; when the whole text is a team of the document and the rest is none,
    # it stays (a team wrapped over two lines). Either way the flag is dropped; else (both or neither) the result
    # stays as read, flagged (a warning: check the name and the team).
    #
    module NameOrTeam
      module_function

      # +events+: the Records::Event list of the document; => +events+, their results settled in place.
      def settle(events)
        results = events.flat_map(&:results)
        flagged = results.select { |result| flag_of(result) }
        return events if flagged.empty?

        teams = (results - flagged).filter_map(&:team).to_set
        flagged.each { |result| settle_one(result, teams) }
        events
      end

      def settle_one(result, teams)
        flag = flag_of(result)
        line = flag.message.to_s
        rest = result.team.to_s.delete_prefix("#{line} ")
        rest_known = rest != result.team.to_s && teams.include?(rest)
        return if rest_known == teams.include?(result.team)

        if rest_known
          result.name = [result.name, line].compact.join(' ')
          result.team = rest
        end
        result.flags.delete(flag)
      end

      def flag_of(result) = Array(result.flags).find { |flag| flag.code == :name_or_team }
    end
  end
end

# frozen_string_literal: true

module Import
  module Committers
    #
    # = ResultUpdateRules
    #
    # The update rules shared by the result committers (MeetingIndividualResult, MeetingRelayResult): the outcome
    # columns of a staged result and which of their blank values may clear a stored one
    # (LegacyPersistence#changes_for_update, +clearable:+). The source of a re-import is the truth for them:
    # - 'disqualified' always follows the source, back to false included (a no-show stored as disqualified by an
    #   older import is unflagged in place: Import::ResultOutcome);
    # - a row that is not disqualified has no DSQ code, and its notes follow the source: the staged note (the printed
    #   marker of a no-show, "NP", "Assente") is written, a stored note is cleared when the source carries none;
    # - a disqualified row keeps the stored code / notes when the source gives none (a crawler source prints no
    #   label);
    # - 'out_of_race' is cleared only when the source is a PDF extraction (+pdf_source+, '_meta.source' ==
    #   'pdf_profile'): the crawler files never state it and the staging column defaults to false;
    # - 'reaction_time' is written only when positive: a source without it never zeroes the stored value.
    #
    # The including class provides #pdf_source? and #positive_decimal_or_nil.
    #
    # @author Steve A.
    #
    module ResultUpdateRules
      # Written as the source gives them (a blank value clears the stored one) when the row is not disqualified.
      DSQ_DETAIL_COLUMNS = %w[disqualification_code_type_id disqualification_notes].freeze

      # The outcome columns of the staged +row+ (a DataImportMeetingIndividualResult or DataImportMeetingRelayResult):
      # a nil value is left out, except the DSQ details of a row that is not disqualified (no code; the staged note,
      # nil when the source has none).
      def outcome_attributes(row)
        disqualified = row.disqualified == true
        attributes = {
          'disqualified' => disqualified,
          'out_of_race' => row.out_of_race == true,
          'reaction_time' => positive_decimal_or_nil(row.reaction_time)
        }
        if disqualified
          attributes['disqualification_code_type_id'] = row.disqualification_code_type_id
          attributes['disqualification_notes'] = staged_disqualification_notes(row)
          return attributes.compact
        end

        attributes.compact.merge('disqualification_code_type_id' => nil, 'disqualification_notes' => staged_disqualification_notes(row))
      end

      # The columns of +attributes+ (see #outcome_attributes) whose blank value may clear the stored one.
      def clearable_columns(attributes)
        columns = ['disqualified']
        columns.concat(DSQ_DETAIL_COLUMNS) unless attributes['disqualified'] == true
        columns << 'out_of_race' if pdf_source?
        columns
      end

      # The note staged in 'notes' by Phase 5 (Import::ResultOutcome#notes: the printed DSQ label, or the marker of a
      # no-show), cut to the 255 characters of the destination column; nil otherwise.
      def staged_disqualification_notes(row)
        row.notes.to_s.squish.presence&.truncate(255)
      end
    end
  end
end

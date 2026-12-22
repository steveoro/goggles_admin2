# frozen_string_literal: true

module DataFix
  #
  # = DataFix::MeetingResults
  #
  # (0.20.53) Whether a meeting already holds results (an individual or a relay result, through its sessions): a source
  # of such a meeting is a re-import, which the catch-up of a year pair never prepares (DataFixPrepareJob
  # +stop_if_imported+).
  #
  module MeetingResults
    module_function

    # True when the meeting has an individual or a relay result; false for a blank id.
    def any?(meeting_id)
      return false if meeting_id.blank?

      [GogglesDb::MeetingIndividualResult, GogglesDb::MeetingRelayResult].any? do |klass|
        klass.joins(meeting_program: { meeting_event: :meeting_session }).exists?(meeting_sessions: { meeting_id: })
      end
    end
  end
end

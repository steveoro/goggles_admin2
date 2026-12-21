# frozen_string_literal: true

module Maintenance
  module RakeTasks
    #
    # = Maintenance::RakeTasks::RecomputeTasks
    #
    # 'recompute:ranks' => ranks.recompute (switched to Recompute::Ranks in phase 11; the script keeps its former name
    # '<season id>-recompute_ranks'). On a FINA/LEN target the operator types the operation's text first (0.20.43).
    #
    module RecomputeTasks
      # 'recompute:ranks'
      class Ranks < Base
        def call # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
          say("*** Task: recompute:ranks - season #{env.fetch('season', nil)} ***")
          season = GogglesDb::Season.joins(:meetings).includes(:meetings).find_by(id: env['season'].to_i)
          meeting = GogglesDb::Meeting.joins(:meeting_programs).includes(:meeting_programs).find_by(id: env['meeting'].to_i) if season.blank?
          if season.nil? && meeting.nil?
            say('You need a valid Season ID or Meeting ID to proceed.')
            stop!(0)
          end

          season_id = season&.id || meeting.season_id
          params = season ? { season_id: } : { meeting_id: meeting.id }
          name = "#{season_id}-recompute_ranks"
          file_name = "#{format('%04d', file_index)}-#{name}"
          say("\r\n#{'- SIMULATE'.ljust(25, '.')}: ✔") if simulate?
          say("- #{season ? season.meetings.joins(:meeting_programs).includes(:meeting_programs).count : 1} meetings found.")
          say('')

          # (a FINA/LEN target: a dry run first, the script only after the typed text, in both simulate modes)
          international = Recompute::International.season?(season_id)
          executor = simulate? && !international ? script_only('ranks.recompute', params, script_name: name) : preview('ranks.recompute', params)
          operation = operation_of(executor)
          write(operation.captured_output)
          raise_plan_exception!(operation)
          confirm_international!(operation)
          say("\r\nGenerating file '#{file_name}'...")
          executor = script_only('ranks.recompute', params, script_name: name) if simulate? && international
          executor = apply('ranks.recompute', params, preview: executor, script_name: name) unless simulate?
          report_script!(executor)
          say('Done.')
        end

        private

        # A FINA/LEN target (official places, re-ranked only by hand): the warning, then the typed text of the
        # operation; any other answer writes nothing (both simulate modes).
        def confirm_international!(operation)
          token = operation.typed_token
          return if token.blank?

          say("\r\n#{I18n.t('maintenance.operations.ranks_recompute.warnings.international', federation: operation.federation_code)}")
          return if typed?(token)

          say('Nothing written.')
          stop!(0)
        end
      end
    end
  end
end

# frozen_string_literal: true

#
# = SeasonBoardCatchUpJob
#
# (0.20.53) One press of the board's "Prepare all" button on a year pair: the catch-up pass of the pair's seasons other
# than the board's FIN season (SeasonBoard::CatchUp#call: PDF reads, prepares up to step 4, one staging, every job at
# SeasonBoard::Scheduler::CATCH_UP_PRIORITY), then its outcome in SeasonBoard::CatchUp::State (which frees the button).
# Queued only by SeasonBoard::CatchUpsController (an operator click); never a commit nor a push.
#
class SeasonBoardCatchUpJob < ApplicationJob
  queue_as :default

  # - year: the championship year of the pair (SeasonBoard::YearPairs).
  def perform(year:)
    plan = SeasonBoard::CatchUp.new(seasons: SeasonBoard::YearPairs.seasons(year)).call
    SeasonBoard::CatchUp::State.finish!(year, 'counts' => plan.counts.stringify_keys,
                                              'queued' => { 'pdfs' => plan.pdfs.size, 'prepares' => plan.prepares.size,
                                                            'staged' => plan.next_up&.item&.base })
    SeasonBoard::Notifier.ping
  rescue StandardError => e
    Rails.logger.error("[SeasonBoardCatchUpJob] pass of #{year} failed: #{e.class}: #{e.message}")
    SeasonBoard::CatchUp::State.finish!(year, 'error' => "#{e.class}: #{e.message}".truncate(300))
  end
end

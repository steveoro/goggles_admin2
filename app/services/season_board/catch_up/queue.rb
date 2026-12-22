# frozen_string_literal: true

module SeasonBoard
  class CatchUp
    #
    # = SeasonBoard::CatchUp::Queue
    #
    # (0.20.53) Queues a CatchUp::Plan, at Scheduler::CATCH_UP_PRIORITY and with origin operator (the press is the
    # operator's click): the staging first (Scheduler.prepare! with its request, +stop_if_imported+: a meeting committed
    # meanwhile from another file is a re-import, done by hand), then the PDF reads (the Sources PDF
    # page's path: PdfResults::ScanState.queue! + PdfExtractJob, with +prepare_up_to+) and the prepares up to step 4
    # (Scheduler.prepare!, +stop_if_imported+), in date order. A busy source or PDF met meanwhile is refused, never
    # queued twice. Returns the Plan of what was queued.
    #
    class Queue
      def initialize(plan)
        @plan = plan
        @skipped = plan.skipped.dup
      end

      def call
        next_up = @plan.next_up if @plan.next_up && stage(@plan.next_up)
        work = (@plan.pdfs.map { |item| [:pdf, item] } + @plan.prepares.map { |item| [:prepare, item] }).sort_by { |_kind, item| CatchUp.sort_key(item) }
        queued = work.select { |kind, item| kind == :pdf ? read(item) : prepare(item) }
        @plan.with(pdfs: items(queued, :pdf), prepares: items(queued, :prepare), next_up:, skipped: @skipped)
      end

      private

      def stage(next_up)
        request = next_up.request
        schedule(next_up.item, up_to: request.up_to, mode: request.mode, phases: request.phases, stop_if_imported: true)
      end

      def prepare(item) = schedule(item, up_to: PREPARE_UP_TO, stop_if_imported: true)

      def schedule(item, **options)
        run = Scheduler.prepare!(season_id: item.season_id, source_path: item.path, origin: :operator, **options, priority: Scheduler::CATCH_UP_PRIORITY)
        run.present? || refuse(item)
      rescue StandardError => e
        refuse(item, e)
      end

      def read(item)
        return refuse(item) if PdfResults::ScanState.read(item.path)&.pending?

        PdfResults::ScanState.queue!(item.path, {}, engine: 'profile')
        PdfExtractJob.set(priority: Scheduler::CATCH_UP_PRIORITY)
                     .perform_later(pdf_path: item.path, origin: 'operator', season_id: item.season_id, prepare_up_to: PREPARE_UP_TO)
        true
      rescue StandardError => e
        refuse(item, e)
      end

      # Notes the item as refused (nil: not queued).
      def refuse(item, error = nil)
        Rails.logger.error("[SeasonBoard::CatchUp] #{item.base} not queued: #{error.class}: #{error.message}") if error
        @skipped[item.base] = :refused
        nil
      end

      def items(queued, kind) = queued.filter_map { |queued_kind, item| item if queued_kind == kind }
    end
  end
end

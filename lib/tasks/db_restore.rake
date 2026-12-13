# frozen_string_literal: true

#
# = Guided local DB restore: terminal helpers (phase 14, see docs/db_restore.md)
#
#   The guided restore runs from the web wizard (/db_restore/new) or, end to end from the terminal, with
#   db_restore:rebuild (fetch + load + post-steps, through the wizard's own code). The other tasks only read the
#   ops DB, or release a lock left behind when the web UI is not usable: they never touch the MySQL DB.
#
#-- ---------------------------------------------------------------------------
#++

namespace :db_restore do
  desc <<~DESC
    Replaces the local development DB with a fresh production dump, in one go (docs/db_restore.md, "Terminal command"):
    the restore wizard's checks; 'cap production db:dump' + 'cap production db:dump[get]' in goggles_main; the
    download renamed production-<NNNN>-backup.sql.bz2 (NNNN: the last Outbox script applied on production; never
    overwrites a numbered dump) and copied as development.sql.bz2; inspection; one confirmation; the load and the
    post-steps (API URL and sign-in token kept, remote writes older than the dump acknowledged, DB sync check).
    Refused while Outbox scripts wait to be pushed, a commit or operation runs, or a Data-Fix review is open.

    Options: [from=<dump name or path>]  loads an existing dump instead of fetching one
             [yes=1]                     no confirmation prompt
             [discard_reviews=1]         goes on with Data-Fix reviews open (their staging rows are purged)
             [snapshot=1]                safety snapshot of the local DB before the load
             [resume=1]                  finishes an interrupted run (loads its dump again, then the post-steps)

    Usage:
      > bin/rails db_restore:rebuild
      > bin/rails db_restore:rebuild from=production-0545-backup
      > bin/rails db_restore:rebuild resume=1

  DESC
  task rebuild: :environment do
    abort('The ops DB is not available (bin/rails ops:prepare).') unless Ops.available?

    status = DbRestore::TerminalRebuild.new(env: ENV).call
    exit(status) unless status.zero?
  end

  desc <<~DESC
    Shows the guided-restore lock and the last restore runs (ops DB only).

    Usage:
      > bin/rails db_restore:status

  DESC
  task status: :environment do
    abort('The ops DB is not available (bin/rails ops:prepare).') unless Ops.available?

    run = DbRestore::Lock.current_run
    puts(run ? "- Lock held by run ##{run.id} (#{run.status}, step #{run.step}) since #{DbRestore::Lock.since}" : '- No restore in progress.')
    Ops::RestoreRun.recent.limit(10).each do |row|
      puts("  ##{row.id} #{row.created_at.localtime.strftime('%Y-%m-%d %H:%M')} #{row.status.ljust(12)} #{row.dump_basename}")
    end
  end

  desc <<~DESC
    Abandons the run holding the guided-restore lock (same as "Abandon" on the progress page): the run becomes
    'cancelled', the queues it paused are resumed and the lock is released. The local DB is left as it is: load the
    safety snapshot (or another dump) with db:rebuild afterwards when the load was interrupted.

    Usage:
      > bin/rails db_restore:abandon database=<target database name>

  DESC
  task abandon: :environment do
    abort('The ops DB is not available (bin/rails ops:prepare).') unless Ops.available?

    run = DbRestore::Lock.current_run
    abort('No restore run holds the lock.') unless run
    abort("Type the target database: database=#{run.target_database}") unless ENV['database'].to_s == run.target_database.to_s

    DbRestore::Restorer.abandon!(run, via: 'rake')
    puts("- Run ##{run.id} abandoned, lock released.")
    puts("- Safety snapshot: #{DbRestore::TerminalCommand.rebuild(run.snapshot_path)}") if run.snapshot_path.present?
  end
end

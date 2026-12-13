# frozen_string_literal: true

module DbRestore
  #
  # = DbRestore::DumpFetcher
  #
  # Fetches a fresh production dump for bin/rails db_restore:rebuild (DbRestore::TerminalRebuild), as the operator
  # used to do by hand in goggles_main:
  # 1. `bundle exec cap production db:dump` (the server writes /backups/production.sql.bz2);
  # 2. `bundle exec cap production db:dump[get]` (downloads it as goggles_main/db/dump/production.sql.bz2);
  # 3. renames the download 'production-<NNNN>-backup.sql.bz2', NNNN being the last Outbox script applied on the
  #    server (read after the download; with the Outbox queue empty, the last script pushed), with '-2', '-3', ...
  #    when the name is taken (a numbered dump is never overwritten);
  # 4. copies it as 'development.sql.bz2' (overwritten), so a bare `db:rebuild` in goggles_main still works.
  # A failed command stops before anything is renamed (a stale download stays as it is).
  #
  # == Usage
  #   path = DbRestore::DumpFetcher.new.call   # => ".../goggles_main/db/dump/production-0545-backup.sql.bz2"
  #
  class DumpFetcher
    CAP_DUMP = %w[bundle exec cap production db:dump].freeze
    CAP_GET = ['bundle', 'exec', 'cap', 'production', 'db:dump[get]'].freeze
    DOWNLOADED = 'production.sql.bz2'
    DEVELOPMENT_COPY = 'development.sql.bz2'
    NAME_FORMAT = 'production-%04d-backup'
    EXTENSION = '.sql.bz2'

    # Runs a command in +chdir+ with the operator's terminal attached (SSH prompts work), outside this app's bundle.
    module SystemRunner
      module_function

      # true when the command exited with 0.
      def call(argv, chdir:)
        Bundler.with_unbundled_env { system(*argv, chdir:) } == true
      end
    end

    # The goggles_main folder next to this app (same rule as DbRestore::DumpCatalog.default_dirs).
    def self.default_main_root
      Rails.root.join('../goggles_main').expand_path.to_s
    end

    # The highest sequence number of the Outbox scripts applied on the server (0 when none).
    def self.last_applied_seq
      Ops::SqlScript.in_state('applied', 'executed_unreported').maximum(:seq).to_i
    end

    # The first free dump name of +index+ in +dir+: 'production-0545-backup.sql.bz2', then '...-backup-2.sql.bz2', ...
    def self.numbered_name(dir, index)
      base = format(NAME_FORMAT, index.to_i)
      name = "#{base}#{EXTENSION}"
      suffix = 1
      name = "#{base}-#{suffix += 1}#{EXTENSION}" while File.exist?(File.join(dir, name))
      name
    end

    # == Params
    # - main_root: the goggles_main folder; runner: #call(argv, chdir:) -> Boolean; out: progress output;
    # - index_source: callable returning the dump index (default: .last_applied_seq).
    def initialize(main_root: self.class.default_main_root, runner: SystemRunner, out: $stdout,
                   index_source: -> { self.class.last_applied_seq })
      @main_root = main_root.to_s
      @runner = runner
      @out = out
      @index_source = index_source
    end

    # Returns the absolute path of the numbered dump. Raises DbRestore::Refused / DbRestore::CommandFailed.
    def call
      raise Refused, "No dump folder in goggles_main: #{dump_dir}" unless File.directory?(dump_dir)

      run!(CAP_DUMP)
      run!(CAP_GET)
      downloaded = File.join(dump_dir, DOWNLOADED)
      raise Refused, "The download is missing: #{downloaded}" unless File.file?(downloaded)

      path = File.join(dump_dir, self.class.numbered_name(dump_dir, @index_source.call))
      File.rename(downloaded, path)
      FileUtils.cp(path, File.join(dump_dir, DEVELOPMENT_COPY))
      @out.puts("- Fetched #{File.basename(path)} (copied as #{DEVELOPMENT_COPY})")
      path
    end

    private

    def dump_dir
      File.join(@main_root, 'db', 'dump')
    end

    def run!(argv)
      command = argv.join(' ')
      @out.puts("- Running '#{command}' in #{@main_root}...")
      raise CommandFailed, "'#{command}' failed (run in #{@main_root})" unless @runner.call(argv, chdir: @main_root)
    end
  end
end

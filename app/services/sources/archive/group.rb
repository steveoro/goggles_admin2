# frozen_string_literal: true

module Sources
  module Archive
    Group = Data.define(:kind, :base, :main, :files)

    #
    # = Sources::Archive::Group
    #
    # The files that move together when one file of a paired season folder is archived or moved back (#files: relative
    # paths to the data root, the clicked file (#main) first, the others by name; #base: the Data-Fix base of a results
    # set or leftover, else nil):
    #
    # - :results_set — a Data-Fix source of 'results.new/<s>' or 'results.done/<s>' (its crawled '<base>.json', its LT4
    #   working copy '<base>-lt4.json' or a native '<base>-res-lt4.json') with every file of the same base: phase files
    #   '<base>-lt4-phaseN.json', '.orig' / '.orig-N' / '.committed' copies, logs. The base is matched on the exact
    #   suffixes (NAME_RE), never on a bare prefix: 'X' and 'X-res' are two sets;
    # - :leftover — a backup copy or a log of 'results.new/<s>' whose set is no longer active there (no source and no
    #   phase file of its base left) and has its source in 'results.done/<s>': a commit leaves these behind. Alone;
    # - :manifest — a manifest PDF with its '.txt';
    # - :result_pdf — a result PDF with its '.txt' and '.log' (also the scan log named up to the first dot);
    # - :calendar — a calendar CSV, alone.
    #
    # .for answers nil (no Archive / Move back button) for anything else: a phase file, backup or log of an active set,
    # a TXT or LOG on its own, an SQL script, the crawler's 'downloads.json', a symlink, a missing file, a file outside
    # the paired season folders.
    #
    class Group
      NAME_RE = /\A(?<base>.+?)(?<lt4>-lt4)?(?<phase>-phase\d+)?(?<backup>\.orig(?:-\d+)?|\.committed)?\.(?<ext>json|log)\z/

      # True for the name of a Data-Fix source: a crawled LT2, an LT4 working copy or a native LT4 (a '.json' with no
      # phase and no backup suffix).
      def self.source_name?(name)
        match = NAME_RE.match(name.to_s)
        match.present? && source_match?(match)
      end

      def self.source_match?(match) = match[:ext] == 'json' && match[:phase].nil? && match[:backup].nil?

      # The group of the file at +relative+ (to +data_root+), or nil. +cache+: a Hash shared by the lookups of one page
      # (each folder is listed once).
      def self.for(relative, data_root:, cache: nil)
        top, season = Archive.season_parts(relative)
        return unless top && (PAIRS.key?(top) || PAIRS.value?(top))

        path = Pathname.new(data_root).join(relative.to_s)
        return unless path.file? && !path.symlink?
        return if path.extname.casecmp?('.sql')

        Finder.new(Pathname.new(data_root), top, season, path.basename.to_s, cache || {}).group
      end

      # (one lookup)
      class Finder
        def initialize(root, top, season, name, cache)
          @cache = cache
          @root = root
          @top = top
          @season = season
          @name = name
          @dir = root.join(top, season)
        end

        def group
          case @top
          when 'results.new', 'results.done' then results_group
          when 'manifests', 'manifests.done' then manifest_group
          when 'pdfs', 'pdfs.done' then pdf_group
          else calendar_group
          end
        end

        private

        def results_group
          match = NAME_RE.match(@name)
          return unless match

          base = match[:base]
          same_base = names_by_base.fetch(base, [])
          if Group.source_match?(match)
            build(:results_set, base, same_base)
          elsif leftover?(base, same_base)
            build(:leftover, base, [@name])
          end
        end

        # True when no source or phase file of the base is left in 'results.new' and its source is in 'results.done'.
        def leftover?(base, same_base)
          @top == 'results.new' && same_base.none? { |name| active?(NAME_RE.match(name)) } && done_source?(base)
        end

        # A source or a phase file: the set is still worked on in this folder.
        def active?(match) = match[:ext] == 'json' && match[:backup].nil?

        def done_source?(base)
          done = @root.join('results.done', @season)
          done.join("#{base}.json").file? || done.join("#{base}-lt4.json").file?
        end

        def manifest_group
          return unless pdf?

          build(:manifest, nil, [@name, "#{stem}.txt"])
        end

        def pdf_group
          return unless pdf?

          build(:result_pdf, nil, [@name, "#{stem}.txt", "#{stem}.log", "#{@name.split('.').first}.log"])
        end

        def calendar_group
          return unless File.extname(@name).casecmp?('.csv')

          build(:calendar, nil, [@name])
        end

        def pdf? = File.extname(@name).casecmp?('.pdf')

        def stem = File.basename(@name, File.extname(@name))

        # The clicked file first, then the other existing names (sorted), as paths relative to the data root.
        def build(kind, base, names)
          others = (names.uniq - [@name]).select { |name| @dir.join(name).file? }.sort
          Group.new(kind:, base:, main: relative(@name), files: ([@name] + others).map { |name| relative(name) })
        end

        def relative(name) = "#{@top}/#{@season}/#{name}"

        def file_names
          @cache[@dir.to_s] ||= @dir.children.select(&:file?).map { |path| path.basename.to_s }
        end

        # base => the names of the folder with that base (NAME_RE), built once per folder.
        def names_by_base
          @cache["#{@dir}:by_base"] ||= file_names.group_by { |name| NAME_RE.match(name)&.[](:base) }
        end
      end
      private_constant :Finder
    end
  end
end

# frozen_string_literal: true

require 'digest'

module Sources
  module Cleanup
    #
    # = Sources::Cleanup::Plan
    #
    # The dry run of the clean-up page (0.10.104): what would move, where, and why, for one season. Pure and read-only
    # (it reads the folders, the activity log, the crawler status, the ops DB and the season calendars of the DB;
    # it never writes anything).
    #
    # == Rules (Item#rule)
    # (a) :result_free_source   result-free LT2 of a locally linked meeting with no LT4 working copy and no phase files
    #                           (SeasonBoard::RedundantFiles) => moved to 'results.backup/<season>/cleanup-<timestamp>/'
    #                           (its protected siblings, a '.orig' copy, a commit log, an SQL script, are listed as kept);
    # (b) :pending_manifest     pending manifest PDF (+ '.txt') of a locally linked meeting (its row never asks for an
    #                           extraction then) => archived to manifests.done (PdfManifests::Extraction.archive);
    # (c) :calendar_superseded / :calendar_selection / :calendar_leftover => moved to calendar.done (Sources::CalendarTidy);
    # (d) :duplicate_bases      several sources (file bases) for one FIN id, and :result_pdf, the result PDFs of
    #                           'pdfs/<season>' => LISTED ONLY, never moved: which crawl to keep, and whether a PDF is
    #                           still needed, is the operator's call;
    # (e) :duplicate_pdf        result PDFs of 'pdfs/<season>' with identical content (size, then SHA-256): one copy is kept
    #                           (the one with scan state, then one with a '.txt' / '.log', then one with a JSON in
    #                           'results.new', then the one the crawler's downloads.json names, then the oldest), the
    #                           others move with their '.txt' / '.log' to '<run backup folder>/pdfs/'. The copy kept is
    #                           listed as a result PDF, as every PDF that stays.
    # (f) :duplicate_manifest   (0.20.18) manifest PDF of 'manifests/<season>' identical (size, then SHA-256) to one already
    #                           archived in 'manifests.done/<season>' under another name (FIN renamed the meeting) => moved
    #                           with its '.txt' to '<run backup folder>/duplicates/manifests/', linked meeting or not;
    #                           checked before rule (b);
    # (g) :committed_leftover   (0.20.18) a log or backup copy a commit left in 'results.new/<season>' (its set's source is
    #                           in 'results.done', no source or phase file of the base left: Sources::Archive::Group
    #                           :leftover) => moved next to its set in 'results.done/<season>';
    # (h) :committed_pdf        (0.20.18) result PDF of 'pdfs/<season>' whose extraction was committed ('<name>-lt4.json'
    #                           in 'results.done/<season>', none in 'results.new/<season>') from this very content (the
    #                           LT4's '_meta.pdf_sha256'; a PDF republished with corrections under its name, or an LT4 with
    #                           no hash, stays listed) => archived with its '.txt' / '.log' to 'pdfs.done/<season>';
    # (i) :duplicate_archived_pdf (0.20.18) result PDF identical (size, then SHA-256) to one of 'pdfs.done/<season>', any
    #                           name => moved with its '.txt' / '.log' to '<run backup folder>/pdfs/' (the crawler's
    #                           ledger is not touched: the crawler knows the archived PDFs itself).
    # Rules (h) and (i) run on the PDFs rule (e) left, (h) first; the others stay listed as :result_pdf.
    #
    # == Refusals (Refusal#reason, Sources::Cleanup::REASONS)
    # A file a rule selects is kept (and listed with the reason) when Sources::Cleanup::Safety refuses it: an LT4
    # working copy or phase files on its base, a busy / leased / edited / in-review source, a pending run, a file
    # younger than 10 minutes, a name collision with different content, anything Sources::FileGuard,
    # Sources::FilePolicy or Cleanup.path_refusal refuse; the manifest of a meeting that is NOT linked is the pending
    # input of the structure extraction (:unlinked_meeting). For rule (a) also: an LT2 that can't be parsed
    # (:unreadable_json, it may hold results), an LT2 written by the PDF scan (:pdf_derived), an LT2 changed after the
    # end of the latest crawl recorded for its FIN id (:modified_after_crawl: an edit in the file editor; the activity
    # log keeps only the latest attempt, and without one only the 10-minute rule applies). #blocked_reason refuses the whole run (crawler busy,
    # a crawl queued or running, no ops DB, unreadable activity log).
    #
    # #digest fingerprints the whole plan (blocked reason, items with size and mtime, refusals): Sources::Cleanup::Apply
    # re-plans and refuses when it differs from the one the operator saw.
    #
    class Plan # rubocop:disable Metrics/ClassLength
      RULES = %i[
        result_free_source pending_manifest calendar_superseded calendar_selection calendar_leftover duplicate_bases result_pdf duplicate_pdf
        duplicate_manifest committed_leftover committed_pdf duplicate_archived_pdf
      ].freeze
      # The protected names a committed leftover may carry (a '.orig' / '.committed' copy, a commit log).
      LEFTOVER_PROTECTED = %i[backup_copy commit_log].freeze
      ACTIONS = %i[move archive list_only].freeze
      LIST_ONLY_RULES = %i[duplicate_bases result_pdf].freeze
      # Tolerance between the mtime of a crawled LT2 and the end of its crawl entry.
      CRAWL_END_TOLERANCE = 2.seconds

      # - path: absolute; relative: to the data root; destination: relative destination path (with
      #   Cleanup::TIMESTAMP_PLACEHOLDER for the run backup folder), nil when listed only;
      # - duplicate: true when an identical copy already sits at the regular destination (the file then goes to the
      #   duplicates folder of the run backup folder); companion: the relative '.txt' moving with a manifest PDF;
      # - companions: the relative '.txt' / '.log' moving with a duplicate result PDF, keep: the file name of the copy
      #   of that PDF that stays.
      Item = Data.define(:path, :relative, :size, :mtime, :action, :destination, :rule, :fin_event_id, :duplicate, :companion,
                         :companions, :keep) do
        def initialize(duplicate: false, companion: nil, companions: [], keep: nil, **) = super

        def movable? = action != :list_only
      end

      Refusal = Data.define(:path, :relative, :reason, :rule, :fin_event_id)

      attr_reader :season_id, :data_root, :now, :safety

      # - safety: a Sources::Cleanup::Safety (default: built for the season); db_index: a SeasonBoard::DbIndex.
      def initialize(season_id:, data_root: Sources.data_root, now: Time.current, safety: nil, db_index: nil)
        @season_id = season_id.to_i
        @data_root = Pathname.new(data_root)
        @now = now
        @safety = safety || Safety.new(season_id: @season_id, data_root: @data_root, now:)
        @db_index = db_index
      end

      def items
        build! unless @items
        @items
      end

      def refusals
        build! unless @refusals
        @refusals
      end

      # Items that move (actions :move and :archive), in apply order.
      def move_items = items.select(&:movable?)

      # Items listed only (duplicate bases, result PDFs).
      def list_items = items.reject(&:movable?)

      # The reason refusing the whole run (Safety#run_refusal), or nil.
      def blocked_reason
        return @blocked_reason if defined?(@blocked_reason)

        @blocked_reason = safety.run_refusal
      end

      def applicable? = blocked_reason.nil? && move_items.any?

      # SHA-256 of the whole plan (see the class notes).
      def digest
        payload = [
          season_id, blocked_reason,
          items.map { |item| [item.rule, item.action, item.relative, item.size, item.mtime.to_i, item.destination, item.companion, item.companions, item.keep] },
          refusals.map { |refusal| [refusal.rule, refusal.reason, refusal.relative] }
        ]
        Digest::SHA256.hexdigest(JSON.generate(payload))
      end

      # Count of the move items per rule ({ rule => n }).
      def counts = move_items.map(&:rule).tally

      delegate :guard, to: :safety
      # (only its read-only #collision is used here: the Plan never moves)
      def mover = @mover ||= Mover.new(guard:, run_folder: RunFolder.new(root: guard.root, season_id:))

      private

      def build!
        @items = []
        @refusals = []
        @duplicate_manifests = plan_duplicate_manifests
        disk.entries.each_value { |entry| plan_entry(entry) }
        disk.unmatched.each { |entry| pending_manifests(entry).each { |path| refuse(path, :unlinked_meeting, :pending_manifest, nil) } }
        plan_calendars
        plan_committed_leftovers
        plan_result_pdfs
      end

      def disk
        @disk ||= SeasonBoard::DiskIndex.new(season_id:, data_dir: data_root)
      end

      def db_index
        @db_index ||= SeasonBoard::DbIndex.new(season_id:)
      end

      def linked?(fin_event_id)
        db_index.calendar_for(fin_event_id)&.linked? || false
      end

      # == Rules (a), (b), (d) on one FIN id

      def plan_entry(entry)
        fin_event_id = entry.fin_event_id
        moved_bases = []
        if linked?(fin_event_id)
          busy = safety.fin_refusal(fin_event_id)
          entry.sources.select { |src| SeasonBoard::RedundantFiles.result_free_lt2?(src) }.each do |src|
            moved_bases << src.base if plan_result_free(src, fin_event_id, busy)
          end
          pending_manifests(entry).each { |path| plan_manifest(path, entry, busy) }
        else
          pending_manifests(entry).each { |path| refuse(path, :unlinked_meeting, :pending_manifest, fin_event_id) }
        end
        plan_duplicate_bases(entry, moved_bases)
      end

      # Rule (a); true when the LT2 moves.
      def plan_result_free(source, fin_event_id, busy)
        path = source.lt2_path
        reason = SeasonBoard::RedundantFiles.keep_reason(source) || source_refusal(source, source.base, busy) ||
                 safety.file_refusal(path) || modified_after_crawl(path, fin_event_id)
        return refuse(path, reason, :result_free_source, fin_event_id) && false if reason

        add(path, :move, "#{Cleanup.backup_placeholder(season_id)}/#{File.basename(path)}", :result_free_source, fin_event_id:)
        siblings(source.base).each do |sibling|
          refuse(sibling, safety.file_refusal(sibling, check_age: false) || :not_cleanable, :result_free_source, fin_event_id)
        end
        true
      end

      # :modified_after_crawl when the LT2 changed after the end of the latest crawl recorded for the FIN id, outside the
      # run of any crawl recorded in the activity log (an edit in the file editor leaves no other trace on an LT2), else
      # nil. Best effort: the log keeps only the latest attempt of each key (an older crawl run no longer listed reads as
      # an edit: the file is kept), and without a recorded crawl for the FIN id only the 10-minute rule applies.
      def modified_after_crawl(path, fin_event_id)
        finished_at = safety.last_crawl_finished_at(fin_event_id)
        return nil unless finished_at

        mtime = File.mtime(path)
        :modified_after_crawl if mtime > finished_at + CRAWL_END_TOLERANCE && !safety.within_crawl_window?(mtime, tolerance: CRAWL_END_TOLERANCE)
      end

      # The other files of a base that never move with its LT2 (listed as kept).
      def siblings(base)
        dir = disk.results_new_dir
        return [] unless dir.directory?

        quoted = Regexp.escape(base)
        regexp = /\A(?:#{quoted}(?:\.orig(?:-\d+)?\.json|\.committed\.json|-lt4\.log|\.log)|\d+-#{quoted}(?:-lt4)?\.sql)\z/
        dir.children.select { |path| path.file? && regexp.match?(path.basename.to_s) }.map(&:to_s).sort
      end

      # Rule (b).
      def plan_manifest(path, entry, busy)
        base = SeasonBoard::RedundantFiles.manifest_base(path)
        source = entry.sources.find { |src| src.base == base }
        reason = source_refusal(source, base, busy) || safety.file_refusal(path)
        return refuse(path, reason, :pending_manifest, entry.fin_event_id) if reason

        plan_archive(path, entry.fin_event_id)
      end

      # Refusal of every file of a base: an LT4 working copy or phase files on its source (+source+ may be nil), the
      # busy FIN id (+busy+, Safety#fin_refusal), the ops facts of the base (Safety#base_refusal).
      def source_refusal(source, base, busy)
        return :lt4_working_copy if source&.lt4_path
        return :phase_files if source&.phase_paths.present?

        busy || safety.base_refusal(base)
      end

      def plan_archive(path, fin_event_id)
        done_dir = data_root.join('manifests.done', season_id.to_s)
        txt = path.to_s.sub(/\.pdf\z/i, '.txt')
        collisions = [path, txt].select { |file| File.file?(file) }.map { |file| mover.collision(file, done_dir) }
        return refuse(path, :name_collision, :pending_manifest, fin_event_id) if collisions.include?(:different)

        duplicate = collisions.first == :identical
        companion = relative(txt) if File.file?(txt)
        destination = destination_for(path, "manifests.done/#{season_id}", duplicate, 'manifests')
        add(path, :archive, destination, :pending_manifest, fin_event_id:, duplicate:, companion:)
      end

      # The manifest PDFs of an entry rule (f) did not take.
      def pending_manifests(entry) = entry.manifest_pdf_paths.reject { |path| @duplicate_manifests.include?(path.to_s) }

      # == Rule (f): the paths it took (Set of Strings, moved or refused)

      def plan_duplicate_manifests
        archived = data_root.join('manifests.done', season_id.to_s)
        pending = data_root.join('manifests', season_id.to_s)
        return Set.new unless archived.directory? && pending.directory?

        done_pdfs = pdf_files(archived)
        pdf_files(pending).filter_map do |path|
          keeper = done_pdfs.find { |done| done.basename != path.basename && done.size == path.size && same_pdf?(path, done) }
          next unless keeper

          plan_duplicate_manifest(path, keeper)
          path.to_s
        end.to_set
      end

      def plan_duplicate_manifest(path, keeper)
        fin_event_id = disk.fin_event_id_for_base(SeasonBoard::RedundantFiles.manifest_base(path))
        reason = safety.fin_refusal(fin_event_id) || safety.file_refusal(path)
        return refuse(path, reason, :duplicate_manifest, fin_event_id) if reason

        txt = path.sub_ext('.txt')
        add(path.to_s, :move, "#{Cleanup.backup_placeholder(season_id)}/#{Cleanup::DUPLICATES_FOLDER}/manifests/#{path.basename}",
            :duplicate_manifest, fin_event_id:, companion: (relative(txt) if txt.file?), keep: keeper.basename.to_s)
      end

      def pdf_files(dir) = dir.children.select { |path| path.file? && path.extname.casecmp?('.pdf') }.sort

      # Same SHA-256 (each file hashed once per plan).
      def same_pdf?(one, other)
        @sha256 ||= Hash.new { |hash, path| hash[path] = Mover.sha256(path) }
        @sha256[one.to_s] == @sha256[other.to_s]
      end

      # == Rule (g)

      def plan_committed_leftovers
        dir = disk.results_new_dir
        return unless dir.directory?

        cache = {}
        dir.children.select(&:file?).sort.each do |path|
          group = Sources::Archive::Group.for(relative(path), data_root:, cache:)
          plan_leftover(path, group.base) if group&.kind == :leftover
        end
      end

      def plan_leftover(path, base)
        fin_event_id = disk.fin_event_id_for_base(base)
        reason = safety.fin_refusal(fin_event_id) || safety.base_refusal(base) ||
                 safety.file_refusal(path, allowed_protected: LEFTOVER_PROTECTED)
        return refuse(path, reason, :committed_leftover, fin_event_id) if reason

        collision = mover.collision(path, data_root.join('results.done', season_id.to_s))
        return refuse(path, :name_collision, :committed_leftover, fin_event_id) if collision == :different

        duplicate = collision == :identical
        add(path.to_s, :archive, destination_for(path, "results.done/#{season_id}", duplicate, 'results.new'), :committed_leftover,
            fin_event_id:, duplicate:)
      end

      # Rule (d), first half: the sources still left for the FIN id once rule (a) moved its own.
      def plan_duplicate_bases(entry, moved_bases)
        remaining = entry.sources.select(&:files?).reject { |src| moved_bases.include?(src.base) }
        return unless remaining.many?

        remaining.each { |src| add(src.review_path, :list_only, nil, :duplicate_bases, fin_event_id: entry.fin_event_id) }
      end

      # == Rule (c)

      def plan_calendars
        CalendarTidy.new(season_id:, data_root:, safety:, mover:).candidates.each do |candidate|
          next refuse(candidate.path, candidate.refusal, candidate.rule, nil) if candidate.refusal

          duplicate = candidate.collision == :identical
          add(candidate.path, :move, destination_for(candidate.path, "calendar.done/#{season_id}", duplicate, 'calendar.new'), candidate.rule,
              duplicate:)
        end
      end

      # == Rule (d), second half

      def plan_result_pdfs
        dir = data_root.join('pdfs', season_id.to_s)
        return unless dir.directory?

        pdfs = pdf_files(dir)
        left = pdfs - plan_duplicate_pdfs(dir, pdfs)
        left -= left.select { |path| committed_pdf?(path) && plan_pdf_move(path, :committed_pdf) }
        left -= plan_archived_copies(left)
        left.each { |path| add(path.to_s, :list_only, nil, :result_pdf) }
      end

      # Rule (i): the PDFs moved (Pathnames).
      def plan_archived_copies(pdfs)
        archived = archived_pdfs
        pdfs.select do |path|
          keeper = archived.find { |done| done.size == path.size && same_pdf?(path, done) }
          keeper && plan_pdf_move(path, :duplicate_archived_pdf, keeper:)
        end
      end

      # Rule (h): its extraction is in 'results.done', not (or no longer) in 'results.new', and was read from this content.
      def committed_pdf?(path)
        name = PdfResults::ExtractionPaths.lt4_path_for(path).basename.to_s
        done = data_root.join('results.done', season_id.to_s, name)
        done.file? && !data_root.join('results.new', season_id.to_s, name).file? && extracted_from?(done, path)
      end

      # True when the LT4 records the SHA-256 of the PDF as it is now (false for an unreadable LT4 or one without it).
      def extracted_from?(lt4, pdf)
        recorded = JSON.parse(lt4.read).dig('_meta', 'pdf_sha256')
        recorded.present? && recorded == Mover.sha256(pdf)
      rescue JSON::ParserError, SystemCallError
        false
      end

      def archived_pdfs
        dir = data_root.join('pdfs.done', season_id.to_s)
        dir.directory? ? pdf_files(dir) : []
      end

      # Rules (h) and (i): adds the move of a PDF with its siblings; true when it moves (else it is refused and stays listed).
      def plan_pdf_move(path, rule, keeper: nil)
        siblings = pdf_siblings(path)
        destination, duplicate = pdf_destination(path, siblings, rule)
        reason = safety.file_refusal(path) || safety.pdf_scan_refusal(path) || (:name_collision unless destination)
        return refuse(path, reason, rule, nil) && false if reason

        add(path.to_s, rule == :committed_pdf ? :archive : :move, destination, rule,
            duplicate:, companions: pdf_companions(siblings, rule), keep: keeper && relative(keeper))
      end

      # The siblings moving with a PDF (relative); a sibling Safety refuses stays, listed with its reason.
      def pdf_companions(siblings, rule)
        siblings.filter_map do |sibling|
          reason = safety.file_refusal(sibling, check_age: false)
          reason ? refuse(sibling, reason, rule, nil) && nil : relative(sibling)
        end
      end

      # [relative destination, duplicate] of rules (h) / (i); nil destination on a name taken by a different file.
      def pdf_destination(path, siblings, rule)
        return ["#{Cleanup.backup_placeholder(season_id)}/#{Cleanup::PDFS_BACKUP_SUBFOLDER}/#{path.basename}", false] if rule == :duplicate_archived_pdf

        done_dir = data_root.join('pdfs.done', season_id.to_s)
        collisions = [path, *siblings].map { |file| mover.collision(file, done_dir) }
        return [nil, false] if collisions.include?(:different)

        duplicate = collisions.first == :identical
        [destination_for(path, "pdfs.done/#{season_id}", duplicate, 'pdfs'), duplicate]
      end

      # Rule (e): the PDFs moved (Pathnames).
      def plan_duplicate_pdfs(dir, pdfs)
        ledger_names = PdfLedger.new(dir).main_names
        identical_groups(pdfs).flat_map do |group|
          keeper = pdf_to_keep(group, ledger_names)
          (group - [keeper]).select { |path| plan_duplicate_pdf(path, keeper) }
        end
      end

      # Groups of two or more PDFs with identical content (size first, hash only for the same sizes).
      def identical_groups(pdfs)
        pdfs.group_by(&:size).values.select(&:many?).flat_map do |same_size|
          same_size.group_by { |path| Mover.sha256(path) }.values.select(&:many?)
        end
      end

      # The copy that stays: the one with the most traces of work (scan state, '.txt' / '.log', JSON in results.new, in
      # this order of weight), else the one named by the ledger, else the oldest, else the first by name.
      def pdf_to_keep(group, ledger_names)
        group.min_by do |path|
          [pdf_scan_state?(path) ? 0 : 1, pdf_siblings(path).any? ? 0 : 1, pdf_json?(path) ? 0 : 1,
           ledger_names.include?(path.basename.to_s) ? 0 : 1, path.mtime, path.basename.to_s]
        end
      end

      def pdf_scan_state?(path) = !PdfResults::ScanState.read(path).nil?

      def pdf_json?(path)
        base = path.basename.sub_ext('')
        %w[.json -lt4.json].any? { |suffix| data_root.join('results.new', season_id.to_s, "#{base}#{suffix}").file? }
      end

      # The '.txt' and '.log' next to the PDF (the scan writes '<name up to the first dot>.log').
      def pdf_siblings(path)
        txt = path.sub_ext('.txt')
        log = path.dirname.join("#{path.basename.to_s.split('.').first}.log")
        [txt, path.sub_ext('.log'), log].uniq.select(&:file?)
      end

      # Adds the move of one duplicate PDF with its siblings; true when it moves (else it is refused and stays listed).
      def plan_duplicate_pdf(path, keeper)
        reason = safety.file_refusal(path) || safety.pdf_scan_refusal(path)
        return refuse(path, reason, :duplicate_pdf, nil) && false if reason

        companions = pdf_siblings(path).select do |sibling|
          reason = safety.file_refusal(sibling, check_age: false)
          reason ? refuse(sibling, reason, :duplicate_pdf, nil) && false : true
        end
        add(path.to_s, :move, "#{Cleanup.backup_placeholder(season_id)}/#{Cleanup::PDFS_BACKUP_SUBFOLDER}/#{path.basename}", :duplicate_pdf,
            companions: companions.map { |sibling| relative(sibling) }, keep: keeper.basename.to_s)
        true
      end

      # == Helpers

      # Relative destination: the regular folder, or the duplicates folder of the run backup folder.
      def destination_for(path, folder, duplicate, origin)
        target = duplicate ? "#{Cleanup.backup_placeholder(season_id)}/#{Cleanup::DUPLICATES_FOLDER}/#{origin}" : folder
        "#{target}/#{File.basename(path.to_s)}"
      end

      # - attributes: fin_event_id, duplicate, companion (Item).
      def add(path, action, destination, rule, **attributes)
        stat = File.stat(path.to_s)
        @items << Item.new(path: path.to_s, relative: relative(path), size: stat.size, mtime: stat.mtime, action:, destination:, rule:,
                           fin_event_id: nil, **attributes)
      rescue SystemCallError
        refuse(path, :missing, rule, attributes[:fin_event_id])
      end

      def refuse(path, reason, rule, fin_event_id)
        @refusals << Refusal.new(path: path.to_s, relative: relative(path), reason:, rule:, fin_event_id:)
      end

      # Lexical path relative to the data root (never follows a link: a link pointing out still shows where it sits).
      def relative(path)
        Pathname.new(path.to_s).relative_path_from(data_root).to_s
      rescue ArgumentError
        path.to_s
      end
    end
  end
end

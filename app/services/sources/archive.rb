# frozen_string_literal: true

module Sources
  #
  # = Sources::Archive
  #
  # Archive / Move back of the Files tab (0.20.18, docs/plans/done/files-archive-design.md): a file of a working season
  # folder moves to its '.done' sibling (and back), with the files that belong to it (Sources::Archive::Group), through
  # the clean-up's no-clobber move (Sources::Archive::Run). '.done' means "used for an import or a fix, no more work";
  # the sure duplicates go to the backup folder instead.
  #
  # Only the season subfolders of the paired folders take part ('<folder>/<season digits>/<file>'); the dated or
  # backup copies ('results.done.2024', 'pdfs.backup', ...) never do.
  #
  module Archive
    # Working folder => its '.done' sibling.
    PAIRS = {
      'results.new' => 'results.done', 'manifests' => 'manifests.done', 'pdfs' => 'pdfs.done', 'calendar.new' => 'calendar.done'
    }.freeze
    SEASON_RE = /\A\d+\z/

    module_function

    # '.done' season folder of a file of a working season folder ('results.new/262/x.json' => 'results.done/262'), else nil.
    def done_folder_for(relative)
      top, season = season_parts(relative)
      done = PAIRS[top]
      done && "#{done}/#{season}"
    end

    # Working season folder of a file of a '.done' season folder ('pdfs.done/262/x.pdf' => 'pdfs/262'), else nil.
    def working_folder_for(relative)
      top, season = season_parts(relative)
      working = PAIRS.key(top)
      working && "#{working}/#{season}"
    end

    # Season id (Integer) of a file of a paired season folder, else nil.
    def season_of(relative)
      top, season = season_parts(relative)
      PAIRS.key?(top) || PAIRS.value?(top) ? season.to_i : nil
    end

    # [top folder, season folder] of '<top>/<digits>/<file>' (relative to the data root), else [nil, nil].
    def season_parts(relative)
      parts = relative.to_s.split('/')
      return [nil, nil] unless parts.size == 3 && parts[1].match?(SEASON_RE) && parts[2].present?

      parts.first(2)
    end
  end
end

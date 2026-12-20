# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::ProfileRegistry
  #
  # The layout profiles shipped under +profiles/*.yml+ (loaded once, validated; an invalid file raises
  # Profile::Invalid), and the per-page detection.
  #
  # Detection relies on page text, not on header labels alone (labels match case-insensitively, so the FIN label set
  # also matches Niagara headers). A profile qualifies for a page when one of its +detect.footer_text+ patterns matches
  # a line, or when one of its +detect.page_text+ patterns matches and every +detect.header_labels+ entry is printed
  # (case-sensitive substring). Among the qualifying profiles the one with the most footer, then page-text, then label
  # hits wins.
  #
  class ProfileRegistry
    DIRECTORY = File.expand_path('profiles', __dir__)

    class << self
      # Every shipped profile, sorted by id.
      def all
        @all ||= Dir.glob(File.join(DIRECTORY, '*.yml')).map { |path| Profile.load(path) }.sort_by(&:id).freeze
      end

      # Forgets the loaded profiles (tests, or after a profile file changed).
      def reload! = @all = nil

      # The registry, its profiles reloaded first when a profile file changed on disk since the last check (mtime and
      # size): for the readers that must see a version bump made outside this process (PdfResults::ProfileStaleness:
      # a YAML edited by hand triggers no code reload).
      def current
        stamp = Dir.glob(File.join(DIRECTORY, '*.yml')).map { |path| [path, File.mtime(path).to_f, File.size(path)] }
        reload! if stamp != @stamp
        @stamp = stamp
        self
      end

      # The profile with +id+, or nil.
      def find(id) = all.find { |profile| profile.id == id.to_s }

      # { id => version } of the profiles on disk (#current: a version bump made outside this process included).
      def versions = current.all.to_h { |profile| [profile.id, profile.version] }

      # The profile matching the page whose lines are +lines+ (Geometry::Line or String), or nil.
      def detect(lines, profiles: all)
        texts = lines.map { |line| line.respond_to?(:text) ? line.text : line.to_s }
        profiles.filter_map { |profile| (score = score(profile, texts)) && [profile, score] }.max_by(&:last)&.first
      end

      # The detection score of +profile+ on the page +texts+, or nil when it does not qualify.
      def score(profile, texts)
        footer = hits(profile.footer_text, texts)
        page = hits(profile.page_text, texts)
        labels = profile.header_labels.count { |label| texts.any? { |text| text.include?(label) } }
        qualified = footer.positive? || (page.positive? && labels == profile.header_labels.size)
        qualified ? (footer * 100) + (page * 10) + labels : nil
      end

      private

      def hits(patterns, texts) = patterns.count { |pattern| texts.any? { |text| Profile.match(pattern, text) } }
    end
  end
end

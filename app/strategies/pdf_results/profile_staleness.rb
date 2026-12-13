# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::ProfileStaleness
  #
  # An LT4 written by the profile engine ('_meta.source' 'pdf_profile') records the layout profile that read the PDF and
  # its version ('_meta.profile', '_meta.profile_version', see Lt4Writer#meta). Once that profile is fixed and its version
  # raised, the extraction is outdated: the PDF should be extracted again (automatically when no Data-Fix step holds
  # operator edits, SeasonBoard::PdfExtractPlanner; else on approval, DataFix::PdfProfileOutdatedComponent).
  # Only 'results.new' is looked at: a committed meeting (moved to 'results.done') is never outdated here.
  #
  # The '_meta' fields are read from the end of the file (Lt4Writer writes '_meta' last); a file whose tail does not
  # name the profile engine ('pdf_profile') is never parsed (a crawled LT4 can weigh megabytes), one that names it but
  # misses a field is parsed whole. The profile versions are read through ProfileRegistry.current (a version bump on
  # disk is seen without a restart); a profile that cannot be loaded makes nothing outdated. Never raises.
  #
  # == Usage
  #   PdfResults::ProfileStaleness.entry_for(lt4_path)                      # => Entry or nil
  #   PdfResults::ProfileStaleness.outdated_in(data_root:, season_id: 262)  # => [Entry, ...]
  #
  module ProfileStaleness
    Entry = Data.define(:lt4_path, :pdf_path, :profile, :from_version, :to_version)
    TAIL_BYTES = 8192
    META_KEYS = %w[source profile profile_version].freeze
    TAIL_PATTERNS = {
      'source' => /"source"\s*:\s*"([^"]*)"/,
      'profile' => /"profile"\s*:\s*"([^"]*)"/,
      'profile_version' => /"profile_version"\s*:\s*"?(\d+)"?/
    }.freeze

    module_function

    # True for the '_meta' of a profile-engine extraction whose profile now has a higher version.
    def outdated?(meta)
      return false unless meta.is_a?(Hash) && meta['source'].to_s == Lt4Writer::SOURCE

      recorded = meta['profile_version']
      current = current_version(meta['profile'])
      recorded.present? && current.present? && recorded.to_i < current.to_i
    end

    # The current version of profile +id+ (nil when unknown, or while the profiles cannot be loaded).
    def current_version(id)
      id.present? ? ProfileRegistry.current.find(id.to_s)&.version : nil
    rescue StandardError => e
      Rails.logger.warn("[PdfResults::ProfileStaleness] layout profiles not loaded: #{e.class}: #{e.message}")
      nil
    end

    # { 'source', 'profile', 'profile_version' } of the LT4 at +lt4_path+ (nil when missing or unreadable).
    def meta_of(lt4_path)
      path = lt4_path.to_s
      return unless File.file?(path)

      tail = tail_of(path)
      return unless tail.include?("\"#{Lt4Writer::SOURCE}\"")

      meta_from_tail(tail) || meta_from_parse(path)
    rescue StandardError
      nil
    end

    # The Entry of an outdated extraction, or nil.
    def entry_for(lt4_path)
      meta = meta_of(lt4_path)
      return unless outdated?(meta)

      Entry.new(lt4_path: lt4_path.to_s, pdf_path: ExtractionPaths.pdf_path_for(lt4_path)&.to_s, profile: meta['profile'],
                from_version: meta['profile_version'].to_i, to_version: current_version(meta['profile']).to_i)
    end

    # The outdated extractions in 'results.new/<season_id>' of +data_root+, by file name.
    def outdated_in(data_root:, season_id:)
      pattern = File.join(data_root.to_s, Extraction::OUTPUT_FOLDER, season_id.to_s, "*#{ExtractionPaths::LT4_SUFFIX}")
      Dir.glob(pattern).filter_map { |path| entry_for(path) } # (Dir.glob sorts)
    end

    # (the last TAIL_BYTES of the file, as UTF-8)
    def tail_of(path)
      File.open(path, 'rb') do |file|
        file.seek([file.size - TAIL_BYTES, 0].max)
        file.read.to_s.force_encoding(Encoding::UTF_8).scrub
      end
    end

    # (the last match of each key in +tail+: the '_meta' block; nil unless all three are there)
    def meta_from_tail(tail)
      values = TAIL_PATTERNS.transform_values { |pattern| tail.scan(pattern).last&.first }
      return if values.values.any?(&:nil?)

      values.merge('profile_version' => values['profile_version'].to_i)
    end

    def meta_from_parse(path)
      meta = JSON.parse(File.read(path))['_meta']
      meta.is_a?(Hash) ? meta.slice(*META_KEYS) : nil
    end
  end
end

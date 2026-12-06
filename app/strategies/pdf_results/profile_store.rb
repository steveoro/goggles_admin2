# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::ProfileStore
  #
  # Saves a reviewed layout profile as +profiles/<id>.yml+ (the folder of ProfileRegistry), so that the next extraction
  # detects it:
  # - the profile (a Hash, or the YAML text of the review page) must pass Profile.from_hash (Profile::Invalid otherwise)
  #   and its id must read ID_FORMAT;
  # - an existing file is replaced only with +overwrite: true+ and a +version+ higher than the stored one;
  # - the file is written in the compact style of the shipped profiles (Emitter), MAX_LINES lines at most, with a
  #   comment naming the source PDF and the date; it goes through a temporary file in the same folder, renamed over the
  #   target (never half written), and its text must load back to the same profile;
  # - the registry of this process is reloaded (ProfileRegistry.reload!); the jobs reload it before each extraction.
  #
  # Refusals raise Refused (with a +reason+: :id, :yaml, :exists, :version, :too_long, :round_trip).
  #
  class ProfileStore
    ID_FORMAT = /\A[a-z][a-z0-9_]{1,30}\z/
    MAX_LINES = 80

    # A refused save; +reason+ is a Symbol (see the class notes).
    class Refused < StandardError
      attr_reader :reason

      def initialize(reason, message)
        @reason = reason
        super(message)
      end
    end

    Saved = Data.define(:id, :path, :version, :replaced)

    # Saves the profile (Hash or YAML text) => Saved. Raises Refused or Profile::Invalid.
    # - source: the name of the PDF it was drafted for (header comment);
    # - directory: the profiles folder (specs pass a temporary one).
    def self.save!(profile, overwrite: false, source: nil, directory: ProfileRegistry::DIRECTORY, today: Date.current)
      new(directory:).save!(profile, overwrite:, source:, today:)
    end

    # The Hash (string keys) of the YAML +text+ of a profile. Raises Refused (:yaml) when it does not parse into a Hash.
    def self.parse(text)
      hash = YAML.safe_load(text.to_s)
      raise Refused.new(:yaml, 'the profile text is not a YAML mapping') unless hash.is_a?(Hash)

      hash
    rescue Psych::Exception => e
      raise Refused.new(:yaml, "the profile text is not valid YAML: #{e.message}")
    end

    def initialize(directory: ProfileRegistry::DIRECTORY)
      @directory = directory.to_s
    end

    def save!(profile, overwrite: false, source: nil, today: Date.current)
      hash = profile.is_a?(String) ? self.class.parse(profile) : JSON.parse(profile.to_json)
      id = hash['id'].to_s
      raise Refused.new(:id, "id '#{id}' must be lowercase letters, digits and '_' (2 to 31, a letter first)") unless id.match?(ID_FORMAT)

      Profile.from_hash(hash)
      path = File.join(@directory, "#{id}.yml")
      replaced = check_existing!(path, hash, overwrite)
      write!(path, text_of(hash, source, today))
      ProfileRegistry.reload! if File.expand_path(@directory) == ProfileRegistry::DIRECTORY
      Saved.new(id:, path:, version: hash['version'], replaced:)
    end

    private

    # True when +path+ exists and may be replaced; raises Refused when it may not.
    def check_existing!(path, hash, overwrite)
      return false unless File.exist?(path)
      raise Refused.new(:exists, "a profile with id '#{hash['id']}' exists already") unless overwrite

      stored = YAML.safe_load_file(path)
      stored_version = stored.is_a?(Hash) ? stored['version'].to_i : 0
      return true if hash['version'].to_i > stored_version

      raise Refused.new(:version, "version #{hash['version']} must be higher than the stored version #{stored_version}")
    end

    def text_of(hash, source, today)
      text = ProfileStore::Emitter.call(hash, comment: comment(hash, source, today))
      lines = text.lines.size
      raise Refused.new(:too_long, "the profile takes #{lines} lines (#{MAX_LINES} at most)") if lines > MAX_LINES
      raise Refused.new(:round_trip, 'the written profile does not load back the same') unless YAML.safe_load(text) == hash

      text
    end

    def comment(hash, source, today)
      origin = source.present? ? "drafted for #{File.basename(source.to_s)}" : 'drafted'
      ["#{hash['name']}: layout profile #{origin}, reviewed and saved on #{today.iso8601} (version #{hash['version']})."]
    end

    def write!(path, text)
      FileUtils.mkdir_p(@directory)
      temp = File.join(@directory, ".#{File.basename(path)}.#{Process.pid}.tmp")
      File.write(temp, text)
      File.rename(temp, path)
    ensure
      FileUtils.rm_f(temp) if temp && File.exist?(temp)
    end
  end
end

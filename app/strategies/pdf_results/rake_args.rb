# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::RakeArgs
  #
  # The arguments shared by the pdf_results rake tasks (regress, compare_db, compare_crawl), checked before anything is
  # read: a bad value raises ArgumentError (the task prints its usage with the message and exits 1) instead of a
  # backtrace after minutes of reading.
  #
  module RakeArgs
    module_function

    # +text+: the 'limit' argument. => Integer (positive digits), nil ('all': every row), +default+ (blank).
    def limit(text, default:)
      value = text.to_s.strip
      return default if value.empty?
      return if value == 'all'
      raise ArgumentError, "limit=#{value}: a positive number or 'all'" unless value.match?(/\A\d+\z/) && value.to_i.positive?

      value.to_i
    end

    # +text+: the 'out' argument. => nil (blank) or the expanded path, whose folder must exist.
    def out_path(text)
      value = text.to_s.strip
      return if value.empty?

      path = File.expand_path(value)
      raise ArgumentError, "out=#{value}: the folder #{File.dirname(path)} does not exist" unless File.directory?(File.dirname(path))

      path
    end
  end
end

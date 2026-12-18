# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::Regress
  #
  # The regression check of the result PDF reader (rake pdf_results:regress): every result PDF of 'pdfs/<season>/' and
  # 'pdfs.done/<season>/' read with the current code and compared with a stored baseline, so that a change of the
  # reader, of a profile or of the tokens shows exactly which PDFs and rows it changes. Read-only: each PDF is
  # extracted into a temporary folder (PdfResults::Extraction with +season_id+ and +output_dir+), never into
  # 'results.new'; the baseline is 'tmp/pdf_regress/<season>.json'.
  #
  # - Regress::Runner: lists and reads the PDFs of a season, one Regress::Summary each;
  # - Regress::Summary: what is kept of one extraction (status, profile, report counts and flags, one row per result);
  # - Regress::Baseline: the stored summaries of a season;
  # - Regress::Diff: a baseline summary against a current one (rows paired, changes grouped by field);
  # - Regress::Formatter: the console report.
  #
  module Regress
  end
end

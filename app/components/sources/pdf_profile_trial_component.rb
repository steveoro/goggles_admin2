# frozen_string_literal: true

module Sources
  #
  # = Sources::PdfProfileTrialComponent
  #
  # The trial of a candidate layout profile on the profile review page (PdfResults::ProfileTrial::Result#to_h, string
  # keys): the score, the pages the profile is detected on, records vs anchors vs rank-like lines, the word coverage
  # (overall and worst page), the flag counts, the first unknown lines and the first records read (event, rank, name,
  # year, team, timing, laps). An invalid profile shows its error (Profile::Invalid names the key path).
  #
  class PdfProfileTrialComponent < ViewComponent::Base
    # - trial: the trial Hash (nil: nothing to show); tried: it is the trial of the edited text (not the stored draft).
    def initialize(trial:, tried: false)
      super()
      @trial = trial || {}
      @tried = tried
    end

    def render? = @trial.present?

    protected

    def valid? = @trial['valid'] == true

    def title = t(@tried ? 'sources.pdf_profiles.trial.title_tried' : 'sources.pdf_profiles.trial.title')

    def score = @trial['score'].to_f

    def score_class
      return 'text-bg-success' if score >= 95
      return 'text-bg-warning' if score >= 80

      'text-bg-danger'
    end

    def percentage(ratio) = number_to_percentage(ratio.to_f * 100, precision: 1)

    def coverage = @trial.dig('coverage', 'overall')

    def worst_page = @trial.dig('coverage', 'worst_page')

    # [label, count] of every flag code, the most frequent first.
    def flag_counts
      (@trial['flags'] || {}).sort_by { |code, count| [-count.to_i, code] }.map do |code, count|
        [t("sources.pdfs.extract.flags.#{code}", default: code.to_s.humanize), count]
      end
    end

    def unknown_lines = Array(@trial['unknown_lines'])

    def preview = Array(@trial['preview'])

    def records_note
      t('sources.pdf_profiles.trial.records_value', records: @trial['records'].to_i, anchors: @trial['anchors'].to_i,
                                                    rank_lines: @trial['rank_lines'].to_i)
    end
  end
end

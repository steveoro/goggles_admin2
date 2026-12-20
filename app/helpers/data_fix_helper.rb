# frozen_string_literal: true

require 'digest'

# = DataFixHelper
#
# View helpers of the Data-Fix review pages (phase 12).
module DataFixHelper
  # DOM id of the Turbo frame wrapping a Step 2/3 card, based on the row key (e.g. "team-card-k-0a1b2c3d4e"): the
  # positional 'team-card-<N>' ids stay on the card itself, but N is the position in the filtered page and changes
  # when a saved card leaves the filter, so the in-place replacement targets the key-based frame.
  def data_fix_card_frame_id(kind, key)
    "#{kind}-card-k-#{Digest::SHA1.hexdigest(key.to_s)[0, 10]}"
  end

  # Issue codes => the space-separated `data-issue` marker value (nil when the card needs nothing).
  def data_fix_issue_marker(codes)
    Array(codes).compact_blank.uniq.join(' ').presence
  end

  # Tooltip text of the "needs you" badge of a card.
  def data_fix_issue_title(codes)
    Array(codes).compact_blank.uniq.map { |code| t("data_fix.verdicts.issues.#{code}", default: code.to_s.humanize) }.join(' • ')
  end

  # (0.20.35) The options of a Step 3 card's answer about new swimmers that may be one (+keys+: the other cards):
  # no answer, then "one swimmer with" / "two swimmers" for each key (DataFix::TwinAnswers). +scope+ :teams gives the
  # texts of a Step 2 card (F5, 0.20.36: a team printed two ways).
  def twin_answer_options(keys, scope: :swimmers)
    [[t("data_fix.wizard.#{scope}.twin_clear"), 'clear:']] +
      keys.flat_map do |key|
        [[t("data_fix.wizard.#{scope}.twin_same", key:), "same:#{key}"], [t("data_fix.wizard.#{scope}.twin_apart", key:), "apart:#{key}"]]
      end
  end

  # (F5, 0.20.36) The keys a Step 2 card (+team_hash+, annotated by DataFix::TeamAliases#annotate!) can answer about:
  # its open questions, its stored answers, and the key it is one team with (so that the pair can be split).
  def team_twin_choices(team_hash)
    Array(team_hash['twin_keys']) | [team_hash['alias_of'], team_hash['same_team_as']].compact | Array(team_hash['not_twin_of'])
  end

  # (F5, 0.20.36) The options of a Step 2 card's answer: #twin_answer_options of #team_twin_choices, after "one team
  # with <key> (automatic)" on a card joined on its own ('auto:', saved as no answer: DataFix::TwinAnswers).
  def team_twin_answer_options(team_hash)
    options = twin_answer_options(team_twin_choices(team_hash), scope: :teams)
    return options unless team_hash['same_team_auto']

    [[t('data_fix.wizard.teams.twin_auto', key: team_hash['same_team_as']), 'auto:']] + options
  end

  # (F5, 0.20.36) The stored answer of a Step 2 card, as an option value of #team_twin_answer_options ('auto:' for a
  # card joined on its own: same team id, or a name cut in the middle of a word).
  def team_twin_answer_selected(team_hash)
    return "same:#{team_hash['alias_of']}" if team_hash['alias_of'].present?
    return 'auto:' if team_hash['same_team_auto']
    return "same:#{team_hash['same_team_as']}" if team_hash['same_team_as'].present?

    "apart:#{Array(team_hash['not_twin_of']).first}" if team_hash['not_twin_of'].present?
  end

  # The stored answer of a Step 3 card (+swimmer_hash+), as an option value of #twin_answer_options; a fold made by the
  # cut rule alone ('same_swimmer_cut') shows as "one swimmer with".
  def twin_answer_selected(swimmer_hash)
    return "same:#{swimmer_hash['alias_of']}" if swimmer_hash['alias_of'].present?
    return "same:#{swimmer_hash['same_swimmer_as']}" if swimmer_hash['same_swimmer_cut']

    "apart:#{Array(swimmer_hash['not_twin_of']).first}" if swimmer_hash['not_twin_of'].present?
  end
end

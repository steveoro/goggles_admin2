# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::Scoring
  #
  # Compares a candidate LT4 hash (e.g. extracted from a PDF) against a truth LT4 hash (e.g. a crawler file):
  # events are matched by event code + gender, individual results by swimmer name (prefix, the PDF side may truncate)
  # + year of birth, relay results by team + category. No parsing of any kind happens here.
  #
  # The report is a plain Hash: +:measures+ (name => { matched:, total:, pct:, status: }), +:missing+, +:extra+ and
  # +:mismatches+ (first 20 each). A measure whose truth side has no data has status +:not_scored+ (pct nil).
  # For +:extra_results+ the 'matched' count is the number of extra results and 'total' the candidate results.
  #
  module Scoring # rubocop:disable Metrics/ModuleLength
    SAMPLE_LIMIT = 20
    MEASURES = %i[
      result_recall extra_results final_time category rank name_prefix name_exact team laps dsq
    ].freeze
    LABELS = {
      result_recall: 'Result recall', extra_results: 'Extra results', final_time: 'Final time exact',
      category: 'Category', rank: 'Rank', name_prefix: 'Swimmer name (prefix)', name_exact: 'Swimmer name (exact)',
      team: 'Team exact', laps: 'Laps (cumulative)', dsq: 'DSQ flag'
    }.freeze

    module_function

    # Scores +candidate+ against +truth+ (both parsed LT4 hashes with string keys). Returns the report Hash.
    def call(candidate, truth)
      report = { measures: MEASURES.index_with { { matched: 0, total: 0 } }, missing: [], extra: [], mismatches: [] }
      cand_events = group_events(candidate)
      truth_events = group_events(truth)
      cand_dict = swimmer_dict(candidate)
      truth_dict = swimmer_dict(truth)
      truth_events.each do |key, truth_results|
        cand_results = cand_events.delete(key) || []
        score_event(report, key, cand_results.map { |r| describe(r, cand_dict) },
                    truth_results.map { |r| describe(r, truth_dict) })
      end
      cand_events.each do |key, cand_results|
        score_event(report, key, cand_results.map { |r| describe(r, cand_dict) }, [])
      end
      finish(report)
    end

    # A compact table string for +report+.
    def format(report)
      lines = ["#{'Measure'.ljust(24)} #{'Matched'.rjust(9)} #{'Total'.rjust(9)} #{'%'.rjust(8)}"]
      report[:measures].each { |name, stat| lines << measure_line(name, stat) }
      append_samples(lines, 'Missing', report[:missing])
      append_samples(lines, 'Extra', report[:extra])
      append_samples(lines, 'Mismatches', report[:mismatches].map { |mm| mismatch_text(mm) })
      lines.join("\n")
    end

    # ---- internals ---------------------------------------------------------------------------------------------

    def measure_line(name, stat)
      pct = stat[:status] == :not_scored ? 'n/s' : Kernel.format('%<pct>.2f', pct: stat[:pct])
      "#{LABELS.fetch(name, name.to_s).ljust(24)} #{stat[:matched].to_s.rjust(9)} #{stat[:total].to_s.rjust(9)} #{pct.rjust(8)}"
    end

    def mismatch_text(mism)
      "#{mism[:who]} #{mism[:field]}: truth=#{mism[:truth].inspect} candidate=#{mism[:candidate].inspect}"
    end

    def append_samples(lines, title, items)
      return if items.empty?

      lines << '' << "#{title} (first #{items.size}):"
      items.each { |i| lines << "  #{i}" }
    end

    def finish(report)
      report[:measures].each_value do |m|
        if m[:total].zero?
          m[:status] = :not_scored
          m[:pct] = nil
        else
          m[:status] = :scored
          m[:pct] = (m[:matched] * 100.0 / m[:total]).round(2)
        end
      end
      report
    end

    def group_events(lt4)
      Array(lt4['events']).each_with_object({}) do |event, memo|
        (memo[event_key(event)] ||= []).concat(Array(event['results']).map { |r| r.merge('_relay' => relay?(event, r)) })
      end
    end

    def event_key(event)
      code = event['eventCode'].to_s.strip.upcase
      code = "#{event['eventLength']}#{event['eventStroke']}".upcase if code.empty?
      "#{code}|#{event['eventGender'].to_s.strip.upcase}"
    end

    def relay?(event, result)
      event['relay'] == true || result['relay'] == true || (result['swimmer'].nil? && result['relay_name'])
    end

    def swimmer_dict(lt4)
      lt4['swimmers'].is_a?(Hash) ? lt4['swimmers'] : {}
    end

    # Flattens a result into what the comparer needs.
    def describe(result, dict)
      info = result['_relay'] ? {} : swimmer_info(result['swimmer'], dict)
      team = result['team'].to_s
      team = result['relay_name'].to_s if team.empty?
      {
        raw: result, relay: result['_relay'], name: norm_name("#{info[:last]} #{info[:first]}"), year: info[:year],
        team: norm_team(team), category: result['category'].to_s.strip.upcase,
        time: norm_timing(result['timing']), rank: result['ranking'], dsq: result['disqualified'] == true,
        laps: laps_of(result), label: label_for(result, info, team)
      }
    end

    def label_for(result, info, team)
      who = result['_relay'] ? "relay #{team} #{result['category']}" : "#{info[:last]} #{info[:first]} #{info[:year]} #{team}"
      "#{who.squeeze(' ').strip} #{result['timing']}".strip
    end

    # { last:, first:, year: } from the dictionary entry or, failing that, from the key 'G|LAST|FIRST|YEAR|TEAM'
    # (the gender part may be empty or missing altogether on the candidate side).
    def swimmer_info(key, dict)
      entry = dict[key]
      return { last: entry['lastName'], first: entry['firstName'], year: entry['year']&.to_i } if entry.is_a?(Hash)

      parts = key.to_s.split('|', -1)
      parts.shift if parts.size >= 5 || (parts.size == 4 && parts.first.to_s.match?(/\A[MFX]?\z/) && parts[3].to_s !~ /\A\d{4}\z/)
      { last: parts[0], first: parts[1], year: parts[2].to_s[/\A\d{4}\z/]&.to_i }
    end

    def laps_of(result)
      Array(result['laps']).each_with_object({}) do |lap, memo|
        length = lap['distance'].to_s[/\d+/]
        memo[length.to_i] = norm_timing(lap['timing']) if length
      end
    end

    def score_event(report, event_key, cand_list, truth_list)
      pairs, extras, missing = pair_up(cand_list, truth_list)
      tally(report[:measures][:result_recall], pairs.size, truth_list.size)
      tally(report[:measures][:extra_results], extras.size, cand_list.size)
      sample(report[:missing], event_key, missing)
      sample(report[:extra], event_key, extras)
      pairs.each { |cand, truth| score_pair(report, event_key, cand, truth) }
    end

    def tally(stat, matched, total)
      stat[:matched] += matched
      stat[:total] += total
    end

    def sample(list, event_key, items)
      items.each { |item| list << "#{event_key} #{item[:label]}" if list.size < SAMPLE_LIMIT }
    end

    # Greedy match, preferring the candidate with the same timing when several fit.
    def pair_up(cand_list, truth_list)
      remaining = truth_list.dup
      pairs = []
      extras = []
      cand_list.each do |cand|
        fits = remaining.select { |truth| same_entity?(cand, truth) }
        truth = fits.find { |t| t[:time] == cand[:time] } || fits.first
        if truth
          remaining.delete(truth)
          pairs << [cand, truth]
        else
          extras << cand
        end
      end
      [pairs, extras, remaining]
    end

    def same_entity?(cand, truth)
      return false if cand[:relay] != truth[:relay]
      return cand[:team] == truth[:team] && cand[:category] == truth[:category] if truth[:relay]

      return false if cand[:year] && truth[:year] && cand[:year] != truth[:year]

      prefix?(cand[:name], truth[:name])
    end

    def prefix?(one, other)
      return false if one.empty? || other.empty?

      one.start_with?(other) || other.start_with?(one)
    end

    def score_pair(report, event_key, cand, truth)
      ctx = { report: report, who: "#{event_key} #{truth[:label]}" }
      { final_time: [:time, 'timing'], category: [:category, 'category'], rank: [:rank, 'rank'],
        team: [:team, 'team'], dsq: [:dsq, 'disqualified'] }.each do |measure, (key, field)|
        compare(ctx, measure, field, [truth[key] == false ? false : truth[key].presence, cand[key]])
      end
      score_names(ctx, cand, truth) unless truth[:relay]
      truth[:laps].each do |length, timing|
        compare(ctx, :laps, "lap #{length}", [timing, cand[:laps][length]]) if cand[:laps].key?(length)
      end
    end

    def score_names(ctx, cand, truth)
      compare(ctx, :name_prefix, 'name', [truth[:name], cand[:name]], force: prefix?(cand[:name], truth[:name]))
      compare(ctx, :name_exact, 'name', [truth[:name], cand[:name]])
    end

    # Scores one measure unless the truth side has no data (nil). +pair+ is [truth, candidate]; +force+ overrides equality.
    def compare(ctx, measure, field, pair, force: nil)
      truth_value, cand_value = pair
      return if truth_value.nil?

      report = ctx[:report]
      stat = report[:measures][measure]
      stat[:total] += 1
      pass = force.nil? ? truth_value == cand_value : force
      if pass
        stat[:matched] += 1
      elsif report[:mismatches].size < SAMPLE_LIMIT
        report[:mismatches] << { who: ctx[:who], field: field, truth: truth_value, candidate: cand_value }
      end
    end

    # ---- normalisers (local, deliberately independent of PdfResults::Tokens) ---------------------------------------

    def norm_name(text)
      text.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').downcase.gsub(/[^a-z0-9]+/, ' ').strip
    end

    def norm_team(text)
      text.to_s.downcase.gsub(/\s+/, ' ').strip
    end

    # '4'43.38', '1:09.97', '01:34.51', '34.18' => hundredths as Integer; unparsable text is returned stripped.
    def norm_timing(text)
      str = text.to_s.strip
      return nil if str.empty?

      m = str.match(/\A(?:(\d+)\s*[':.]\s*)?(\d{1,2})\s*[.,]\s*(\d{1,2})\z/)
      return str unless m

      hundredths = m[3].ljust(2, '0').to_i
      (((m[1].to_i * 60) + m[2].to_i) * 100) + hundredths
    end
  end
end

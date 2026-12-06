# frozen_string_literal: true

# = DbComparisonLt4
#
# The LT4 Hash of a PDF agreeing on every compared field with the meeting of DbComparisonFixture (include both
# modules explicitly); #lt4_row finds a row to change.
module DbComparisonLt4
  SWIMMERS = {
    rossi: ['ROSSI', 'MARIO', 1980, :male], bianchi: ['BIANCHI', 'LUCA', 1979, :male],
    marangoni: ['MARANGONI', 'ALESSANDRO GIOVANNI', 1970, :male], neri: ['NERI', 'PAOLO', 1985, :male],
    verdi_alfa: ['VERDI', 'ANNA', 1981, :female], verdi_beta: ['VERDI', 'ANNA MARIA', 1981, :female], gialli: ['GIALLI', 'LUCA', 1990, :male]
  }.freeze

  # The LT4 Hash agreeing with the DB meeting.
  def comparison_lt4
    events = [
      lt4_event('100SL', 'M', [lt4_result(:rossi, 'M45', 1, "1'02.30", laps: [['50m', '30.00']]), lt4_result(:bianchi, 'M45', 2, "1'03.00"),
                               lt4_result(:marangoni, 'M50', 1, "1'05.00", name: %w[MARANGONI ALESSANDR]),
                               lt4_result(:neri, 'M40', nil, nil, dsq: true)]),
      lt4_event('100SL', 'F', [lt4_result(:verdi_alfa, 'M45', 1, "1'10.00"), lt4_result(:verdi_beta, 'M40', 1, "1'15.00", name: %w[VERDI ANNA])]),
      lt4_event('200SL', 'M', [lt4_result(:gialli, 'M40', 1, "2'08.00", laps: [['50m', '30.00'], ['100m', "1'02.00"], ['150m', "1'35.00"]])]),
      lt4_event('4X50SL', 'M', [lt4_relay], relay: true)
    ]
    { 'layoutType' => 4, 'meetingName' => 'Test meeting', 'swimmers' => @lt4_swimmers, 'events' => events }
  end

  # The LT4 result row of swimmer +key+ (or the relay with :relay) in +lt4+.
  def lt4_row(lt4, key)
    lt4['events'].flat_map { |event| event['results'] }.find { |row| key == :relay ? row['relay'] : row['swimmer'] == @printed_keys.fetch(key) }
  end

  private

  def swimmer_key(key)
    last, first, year, gender = SWIMMERS.fetch(key)
    team = %i[verdi_beta marangoni].include?(key) ? 'NUOTO CLUB BETA' : 'NUOTO CLUB ALFA'
    "#{gender == :male ? 'M' : 'F'}|#{last}|#{first}|#{year}|#{team}"
  end

  def lt4_event(code, gender, results, relay: false)
    { 'eventCode' => code, 'eventGender' => gender, 'eventLength' => code[/\A[\dX]+(?=[A-Z]{2}\z)/], 'eventStroke' => 'SL',
      'relay' => relay, 'results' => results }
  end

  # +options+: +:laps+ ([[distance, cumulative], ...]), +:dsq+, +:name+ ([last, first] as printed; default: the DB name).
  def lt4_result(key, category, rank, time, **options)
    gender, last, first, year, team = swimmer_key(key).split('|')
    last, first = options[:name] if options[:name]
    printed_key = [gender, last, first, year, team].join('|')
    (@printed_keys ||= {})[key] = printed_key
    (@lt4_swimmers ||= {})[printed_key] = { 'lastName' => last, 'firstName' => first, 'gender' => gender, 'year' => year.to_i, 'team' => team }
    { 'ranking' => rank, 'swimmer' => printed_key, 'gender' => gender, 'team' => team, 'category' => category, 'timing' => time,
      'disqualified' => options.fetch(:dsq, false), 'laps' => options[:laps]&.map { |distance, cum| { 'distance' => distance, 'timing' => cum } } }.compact
  end

  def lt4_relay
    legs = [[:rossi, '30.00', '30.00'], [:bianchi, "1'01.00", '31.00'], [:neri, "1'30.50", '29.50'], [:gialli, "2'00.00", '29.50']]
    { 'relay' => true, 'ranking' => 1, 'team' => 'NUOTO CLUB ALFA', 'timing' => "2'00.00", 'category' => '160-199', 'gender' => 'M',
      'disqualified' => false, 'relay_name' => 'NUOTO CLUB ALFA',
      'laps' => legs.each_with_index.map do |(key, cum, delta), idx|
        { 'distance' => "#{(idx + 1) * 50}m", 'timing' => cum, 'delta' => delta, 'swimmer' => swimmer_key(key) }
      end }
  end
end

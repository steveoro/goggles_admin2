# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Profile, type: :strategy do
  let(:fin_path) { Rails.root.join('app/strategies/pdf_results/profiles/fin.yml') }
  let(:minimal) do
    {
      id: 'tiny', name: 'Tiny layout', version: 1,
      detect: { footer_text: ['^Tiny timing$'] },
      header: { labels: { 'POS' => 'rank', 'NAME' => { field: 'name', align: 'left' }, 'TIME' => 'timing' } },
      record: { anchor: 'rank' }
    }
  end

  def invalid_message(hash)
    described_class.from_hash(hash)
    nil
  rescue PdfResults::Profile::Invalid => e
    e.message
  end

  describe 'every shipped profile' do
    Rails.root.glob('app/strategies/pdf_results/profiles/*.yml').each do |path|
      it "#{File.basename(path)} is valid and at most 80 lines long" do
        expect { described_class.load(path) }.not_to raise_error
        expect(File.readlines(path).size).to be <= 80
      end
    end
  end

  describe '.from_hash' do
    it 'accepts a minimal profile with symbol keys and gives the typed accessors their defaults' do
      profile = described_class.from_hash(minimal)
      expect(profile.id).to eq('tiny')
      expect(profile.labels).to eq('POS' => { field: :rank }, 'NAME' => { field: :name, align: :left }, 'TIME' => { field: :timing })
      expect(profile.anchor_fields).to eq([:rank])
      expect(profile.status_fields).to eq([:timing])
      expect(profile.sections).to eq([])
      expect(profile.relay_label).to be_nil
      expect(profile.relay_swimmer_count).to eq(4)
      expect(profile.default_gender).to eq(:from_event_or_category)
    end

    {
      'a top-level key' => [->(hash) { hash.merge(colour: 'red') }, "'colour' is not a profile key"],
      'a nested key' => [->(hash) { hash.merge(record: { anchor: 'rank', foo: 1 }) }, "'record.foo' is not a profile key"],
      'a label option' => [
        ->(hash) { hash.deep_merge(header: { labels: { 'POS' => { field: 'rank', colour: 'red' } } }) },
        "'header.labels.POS.colour' is not a profile key"
      ],
      'a section option' => [
        ->(hash) { hash.merge(sections: { heat: { match: '^Heat (?<heat>\d+)$', when: 'always' } }) },
        "'sections.heat.when' is not a profile key"
      ]
    }.each do |what, (change, message)|
      it "rejects an unknown key (#{what}), naming its path" do
        expect(invalid_message(change.call(minimal))).to eq(message)
      end
    end

    it 'rejects a missing required key, a wrong type, an unknown field, a bad enum value and a bad regexp' do
      expect(invalid_message(minimal.except(:record))).to eq('missing key(s): record')
      expect(invalid_message(minimal.merge(version: '1'))).to eq("'version' must be a positive integer")
      expect(invalid_message(minimal.merge(record: { anchor: 'shoe_size' }))).to start_with("'record.anchor' must be one of the fields")
      expect(invalid_message(minimal.merge(defaults: { gender: 'guess' }))).to start_with("'defaults.gender' must be one of")
      expect(invalid_message(minimal.merge(ignore: ['(unclosed']))).to start_with("'ignore.0' is not a valid regexp")
      expect(invalid_message(minimal.merge(skip_pages: ['(unclosed']))).to start_with("'skip_pages.0' is not a valid regexp")
    end

    # (0.20.45) a page that holds no results (FICR "Programma Manifestazione": the start lists)
    it 'compiles the skip_pages patterns (none by default)' do
      expect(described_class.from_hash(minimal.deep_stringify_keys).skip_pages).to eq([])
      skipping = described_class.from_hash(minimal.merge(skip_pages: ['^Programma Manifestazione$']).deep_stringify_keys)
      expect(skipping.skip_pages.map { |pattern| pattern.match?('Programma Manifestazione') }).to eq([true])
      expect(skipping.skip_pages).to all(satisfy { |pattern| pattern.timeout == described_class::REGEXP_TIMEOUT })
    end

    it 'gives no packed lap token and no team ranking table by default' do
      profile = described_class.from_hash(minimal)
      expect([profile.lap_token, profile.lap_token_match('-50m00.35.21(35,21)'), profile.ranking_labels]).to eq([nil, nil, nil])
      expect(profile.continuation(:laps)).to be_nil
    end
  end

  describe 'words dropped wherever they are (record.drop, GoAndSwim)' do
    it 'tells a dropped word, none by default, and refuses a bad regexp' do
      profile = described_class.from_hash(minimal.merge(record: { anchor: 'rank', drop: ['^,\\d+$'] }))
      expect([profile.dropped_word?(',0'), profile.dropped_word?('661')]).to eq([true, false])
      expect(described_class.from_hash(minimal).dropped_word?(',0')).to be(false)
      expect(invalid_message(minimal.merge(record: { drop: ['(unclosed'] }))).to start_with("'record.drop.0' is not a valid regexp")
    end
  end

  describe 'fields peeled from a text cell with no column (record.peel, GoAndSwim)' do
    it 'reads the fields, none by default, and refuses an unknown field' do
      expect(described_class.from_hash(minimal.merge(record: { peel: ['nation_or_category'] })).peel_fields).to eq([:nation_or_category])
      expect(described_class.from_hash(minimal).peel_fields).to eq([])
      expect([['nation_or_category'], ['year']].map { |peel| described_class.from_hash(minimal.merge(record: { peel: })).loose_nation? }).to eq([true, false])
      expect(invalid_message(minimal.merge(record: { peel: ['shoe_size'] }))).to start_with("'record.peel.0' must be one of the fields")
    end
  end

  describe 'stacked text starting on the line of its row values (record.continuation.stacked, GoAndSwim)' do
    it 'reads the value, none by default, and refuses another' do
      stacked = minimal.merge(record: minimal[:record].merge(continuation: { stacked: 'by_values' }))
      expect(described_class.from_hash(stacked).continuation(:stacked)).to eq(:by_values)
      expect(described_class.from_hash(minimal).continuation(:stacked)).to be_nil
      expect(invalid_message(minimal.merge(record: minimal[:record].merge(continuation: { stacked: 'sideways' })))).to include('record.continuation.stacked')
    end
  end

  describe 'relay swimmer rows opened by a marker (relay.swimmer_rows.marker, GoAndSwim)' do
    it 'reads the marker, none by default' do
      expect(described_class.from_hash(minimal.merge(relay: { swimmer_rows: { marker: '~' } })).relay_swimmer_marker).to eq('~')
      expect(described_class.from_hash(minimal).relay_swimmer_marker).to be_nil
    end
  end

  describe 'evenly spaced laps (header.lap_spacing, GoAndSwim)' do
    it 'reads even, refuses another value and is nil by default' do
      header = minimal[:header]
      expect(described_class.from_hash(minimal.merge(header: header.merge(lap_spacing: 'even'))).lap_spacing).to eq(:even)
      expect(invalid_message(minimal.merge(header: header.merge(lap_spacing: 'labels')))).to start_with("'header.lap_spacing' must be one of")
      expect(described_class.from_hash(minimal).lap_spacing).to be_nil
    end
  end

  describe 'packed lap tokens (record.continuation.laps.token)' do
    let(:token) { '^-(?<len>\d{2,4})m(?<timing>\d{2}\.\d{2}\.\d{2})\((?<delta>[\d,]*)\)$' }

    it 'compiles the token with the match timeout and tells the :token continuation' do
      profile = described_class.from_hash(minimal.merge(record: { anchor: 'rank', continuation: { laps: { token: } } }))
      expect(profile.continuation(:laps)).to eq(:token)
      expect(profile.lap_token.timeout).to eq(described_class::REGEXP_TIMEOUT)
      expect(profile.lap_token_match('-800m10.22.01(37,63)').named_captures).to eq('len' => '800', 'timing' => '10.22.01', 'delta' => '37,63')
      expect(profile.lap_token_match('10.22.01')).to be_nil
    end

    it 'keeps delta_row and rejects a token without the len and timing groups, or with another key' do
      expect(described_class.from_hash(minimal.merge(record: { continuation: { laps: 'delta_row' } })).continuation(:laps)).to eq(:delta_row)
      expect(invalid_message(minimal.merge(record: { continuation: { laps: { token: '^-(?<len>\d+)m' } } })))
        .to eq("'record.continuation.laps.token' needs the named group(s) timing")
      expect(invalid_message(minimal.merge(record: { continuation: { laps: { token: token, split: true } } })))
        .to eq("'record.continuation.laps.split' is not a profile key")
      expect(invalid_message(minimal.merge(record: { continuation: { laps: 'packed' } })))
        .to eq("'record.continuation.laps' must be one of delta_row")
    end
  end

  describe 'team ranking table (sections.ranking)' do
    let(:ranking) do
      { match: "^CLASSIFICA SOCIETA'", table: { 'Ord' => 'rank', 'Società' => { field: 'team', align: 'left' }, 'Punti' => 'score', 'Oro' => 'ignore' } }
    end

    it 'reads the title rule and the table labels' do
      profile = described_class.from_hash(minimal.merge(sections: { ranking: }))
      expect(profile.section(:ranking).pattern).to match("CLASSIFICA SOCIETA' - Finale")
      expect(profile.ranking_labels).to eq('Ord' => { field: :rank }, 'Società' => { field: :team, align: :left }, 'Punti' => { field: :score },
                                           'Oro' => { field: :ignore })
    end

    it 'takes only the rank, team, score and ignore fields, and needs both a match and a table' do
      expect(invalid_message(minimal.merge(sections: { ranking: ranking.deep_merge(table: { 'Anno' => 'year' }) })))
        .to eq("'sections.ranking.table.Anno' must be one of the fields rank, team, score, ignore")
      expect(invalid_message(minimal.merge(sections: { ranking: ranking.except(:table) })))
        .to eq("'sections.ranking' must be a mapping with a match and a table")
      expect(invalid_message(minimal.merge(sections: { ranking: ranking.merge(when: 'end') })))
        .to eq("'sections.ranking.when' is not a profile key")
    end

    it 'accepts the region field in the header labels' do
      profile = described_class.from_hash(minimal.deep_merge(header: { labels: { 'Reg.' => 'region' } }))
      expect(profile.labels['Reg.']).to eq(field: :region)
    end
  end

  describe '.load' do
    subject(:profile) { described_class.load(fin_path) }

    it 'reads the fin profile into typed values' do
      expect(profile.to_s).to eq('fin v8')
      expect(profile.labels['ARRIVO']).to eq(field: :timing, align: :right)
      expect(profile.labels['POS#2']).to eq(field: :heat_rank)
      expect(profile.lap_label).to be_a(Regexp).and(match('700 m'))
      expect(profile.anchor_fields).to eq(%i[rank lane])
      expect(profile.status_fields).to eq(%i[timing rank])
      expect(%i[laps text note].map { |key| profile.continuation(key) }).to eq(%i[delta_row append dsq_reason])
      expect(profile.relay_label).to eq('STAFFETTA')
    end

    it 'compiles the section rules (the event one is Titles.event) and the ignore patterns' do
      expect(profile.sections.map(&:kind)).to eq(%i[event category heat unranked skip])
      expect(profile.section(:event)).to be_event_title
      expect(described_class.match(profile.section(:heat).pattern, 'Serie 1 di 10')[:heat]).to eq('1')
      expect(described_class.match(profile.section(:category).pattern, 'MASTER 20F')[:cat]).to eq('20F')
      expect(described_class.match(profile.section(:category).pattern, 'MASTER 80F TEMPO BASE : 38.12')[:cat]).to eq('80F')
      expect(profile.ignore.map { |pattern| pattern.match?('RI 46.03') }).to include(true)
      expect(profile.ignore.map { |pattern| pattern.match?('Pubblicata: 01/11/2026 ore 10:45') }).to include(true)
      expect(profile.ignore).to all(satisfy { |pattern| pattern.timeout == described_class::REGEXP_TIMEOUT })
    end

    it 'reads a category heading with its gender in words (kept in the category), or with a timing note (fin v5)', :aggregate_failures do
      { 'MASTER 20M UOMINI' => '20M UOMINI', 'MASTER 65F DONNE' => '65F DONNE', 'MASTER 100X MISTA' => '100X MISTA',
        'MASTER 120M MISTI' => '120M MISTI', 'MASTER 20M UOMINI CRONOMETRAGGIOO' => '20M UOMINI',
        'MASTER M25 DONNE TEMPO BASE : 25.17' => 'M25 DONNE', 'MASTER 80M DONNE' => '80M DONNE',
        'master 240X' => '240X', 'master 240x' => '240x', 'MASTER 80 MISTA' => '80 MISTA', 'master 80 mista' => '80 mista',
        "MASTER 120-159 TEMPO BASE : 2'03.40" => '120-159', 'master 120 maschi' => '120 maschi',
        'master 200 femmine' => '200 femmine' }.each do |heading, cat|
        expect(described_class.match(profile.section(:category).pattern, heading)&.[](:cat)).to eq(cat), heading
      end
      expect(['M25 DONNE', '80M DONNE', '20M UOMINI'].map { |cat| PdfResults::Tokens.category_and_gender(cat) })
        .to eq([%w[M25 F], %w[M80 F], %w[M20 M]])
      ['MASTER 20M UOMINI Rari Nantes', 'master 80 maschi'].each do |line|
        expect(described_class.match(profile.section(:category).pattern, line)).to be_nil, line
      end
    end

    it 'reads the ficr category headings of both layouts (ficr v5)', :aggregate_failures do
      ficr = described_class.load(Rails.root.join('app/strategies/pdf_results/profiles/ficr.yml'))
      ['M25 Master Femmine 25 - 29', '» segue M45 Master Maschi 45 - 49', 'A20 Under Femmine', 'Master Misti 80-99',
       'M20 Femmine', 'M20 Maschi', '20F master Femmine', '20M Master Maschi'].each do |heading|
        expect(described_class.match(ficr.section(:category).pattern, heading)&.[](:cat)).to eq(heading.delete_prefix('» segue ')), heading
      end
      ['M20 Femmine RENDE NUOTO SSD', 'MASTER VALENZANO SSD', '20 master Femmine'].each do |line|
        expect(described_class.match(ficr.section(:category).pattern, line)).to be_nil, line
      end
    end

    it 'reads the ficr heat headings, with or without the gender (ficr v6)', :aggregate_failures do
      ficr = described_class.load(Rails.root.join('app/strategies/pdf_results/profiles/ficr.yml'))
      { 'Serie 05' => '05', '» segue Serie 06' => '06', 'Serie 02 Femmine' => '02', 'Serie 08 Maschi' => '08',
        '» segue Serie 01 Misti' => '01' }.each do |heading, heat|
        expect(described_class.match(ficr.section(:heat).pattern, heading)&.[](:heat)).to eq(heat), heading
      end
      ['Serie 02 Femmine RENDE NUOTO', 'Serie A', 'Serie 02 Master'].each do |line|
        expect(described_class.match(ficr.section(:heat).pattern, line)).to be_nil, line
      end
    end

    it 'ignores the page titles of the ficr heat sheets and riepilogo, not a team (ficr v3)', :aggregate_failures do
      ficr = described_class.load(Rails.root.join('app/strategies/pdf_results/profiles/ficr.yml'))
      expect(%w[Risultati Riepilogo].map { |title| ficr.ignore.any? { |pattern| pattern.match?(title) } }).to eq([true, true])
      expect(ficr.ignore.any? { |pattern| pattern.match?('Risultati Nuoto ssd') }).to be(false)
    end

    it 'raises Invalid on a file that is not YAML' do
      path = Rails.root.join('tmp', "profile_spec_#{Process.pid}.yml")
      File.write(path, "id: [unclosed\n")
      expect { described_class.load(path) }.to raise_error(PdfResults::Profile::Invalid, /profile_spec_/)
    ensure
      FileUtils.rm_f(path)
    end
  end
end

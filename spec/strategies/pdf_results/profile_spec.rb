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
    end
  end

  describe '.load' do
    subject(:profile) { described_class.load(fin_path) }

    it 'reads the fin profile into typed values' do
      expect(profile.to_s).to eq('fin v1')
      expect(profile.labels['ARRIVO']).to eq(field: :timing, align: :right)
      expect(profile.labels['POS#2']).to eq(field: :heat_rank)
      expect(profile.lap_label).to be_a(Regexp).and(match('700 m'))
      expect(profile.anchor_fields).to eq(%i[rank lane])
      expect(profile.status_fields).to eq(%i[timing rank])
      expect(%i[laps text note].map { |key| profile.continuation(key) }).to eq(%i[delta_row append dsq_reason])
      expect(profile.relay_label).to eq('STAFFETTA')
    end

    it 'compiles the section rules (the event one is Titles.event) and the ignore patterns' do
      expect(profile.sections.map(&:kind)).to eq(%i[event category heat unranked])
      expect(profile.section(:event)).to be_event_title
      expect(described_class.match(profile.section(:heat).pattern, 'Serie 1 di 10')[:heat]).to eq('1')
      expect(described_class.match(profile.section(:category).pattern, 'MASTER 20F')[:cat]).to eq('20F')
      expect(profile.ignore.map { |pattern| pattern.match?('Pubblicata: 01/11/2026 ore 10:45') }).to include(true)
      expect(profile.ignore).to all(satisfy { |pattern| pattern.timeout == described_class::REGEXP_TIMEOUT })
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

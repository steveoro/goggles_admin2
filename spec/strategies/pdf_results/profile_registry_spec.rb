# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::ProfileRegistry, type: :strategy do
  let(:fixtures_dir) { Rails.root.join('spec/fixtures/pdf_results/tsv') }

  def lines_of(name)
    PdfResults::Geometry::LineBuilder.call(PdfResults::Geometry::WordSource.parse_tsv(File.read(fixtures_dir.join("#{name}.tsv"))).flatten)
  end

  describe '.all and .find' do
    it 'loads every shipped profile, sorted by id' do
      expect(described_class.all).to all(be_a(PdfResults::Profile))
      expect(described_class.all.map(&:id)).to eq(described_class.all.map(&:id).sort)
      expect(described_class.find('fin')).to be_a(PdfResults::Profile)
      expect(described_class.find(:fin)).to eq(described_class.find('fin'))
      expect(described_class.find('nope')).to be_nil
    end
  end

  describe '.detect' do
    %w[calvino_p1 calvino_p7 lazio_p1 lazio_p6 campania_p1 campania_p8 sardinia_p28 flegreo_p6].each do |name|
      it "detects the fin profile on #{name}" do
        expect(described_class.detect(lines_of(name))&.id).to eq('fin')
      end
    end

    { 'firenze_p1' => 'dbmeeting', 'firenze_p13' => 'dbmeeting', 'firenze_p52' => 'dbmeeting',
      'belluno_p1' => 'niagara', 'belluno_p9' => 'niagara', 'belluno_p15' => 'niagara', 'belluno_p32' => 'niagara' }.each do |name, id|
      it "detects the #{id} profile on #{name}" do
        expect(described_class.detect(lines_of(name))&.id).to eq(id)
      end
    end

    %w[verolanuova_p3 verolanuova_p46 solidarieta_p1].each do |name|
      it "detects the ficr profile on #{name}" do
        expect(described_class.detect(lines_of(name))&.id).to eq('ficr')
      end
    end

    it 'detects no profile on deakker_p1 (a layout with no profile yet)' do
      expect(described_class.detect(lines_of('deakker_p1'))).to be_nil
    end

    it 'needs the page text, not only the header labels' do
      header = 'POS CR COGNOME E NOME ANNO NAZ ARRIVO'
      expect(described_class.detect([header, '1 4 ROSSI Mario 1980 ITA 1\'00.00'])).to be_nil
      expect(described_class.detect(['Risultati', header])&.id).to eq('fin')
      expect(described_class.detect(['Elaborazione dati a cura della FEDERAZIONE ITALIANA NUOTO Page 2'])&.id).to eq('fin')
    end

    it 'prefers the profile with more footer and page-text hits' do
      fin = described_class.find('fin')
      other = PdfResults::Profile.from_hash(
        id: 'other', name: 'Other', version: 1, detect: { page_text: ['^Risultati$'] },
        header: { labels: { 'POS' => 'rank' } }, record: { anchor: 'rank' }
      )
      texts = ['Risultati', 'POS COGNOME E NOME NAZ ARRIVO', 'Elaborazione dati a cura della FEDERAZIONE ITALIANA NUOTO']
      expect(described_class.detect(texts, profiles: [other, fin])).to eq(fin)
      expect(described_class.detect(texts.first(2), profiles: [other])).to eq(other)
    end
  end
end

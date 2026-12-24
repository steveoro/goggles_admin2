# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Sources::CrawlKinds do
  describe '.provider_of' do
    it 'names the provider of a crawl URL' do
      expect(described_class.provider_of('https://nuoto.ficr.it/#/NUO/tempi/X/2026/29/27/AAX/1')).to eq('ficr')
      expect(described_class.provider_of('https://risultati.goandswim.it/evento/5ce2d74fd05d4a659b511251caec6132')).to eq('goandswim')
      expect(described_class.provider_of('https://fin2025.microplustiming.com/MA_2025_06_24-29_Riccione.php')).to eq('microplus')
      expect(described_class.provider_of("#{described_class::FIN_RESULTS_BASE_URL}150097:x.html")).to eq('fin_meeting')
    end

    it 'names the provider from the host alone: a stored URL with a raw space or a bare event page still has one' do
      expect(described_class.provider_of('https://nuoto.ficr.it/#/NUO/tempi/Trofeo Test/2026/29/27/AAX/1')).to eq('ficr')
      expect(described_class.provider_of('HTTPS://Nuoto.Ficr.it/')).to eq('ficr')
      expect(described_class.provider_of('https://risultati.goandswim.it/evento/abc def')).to eq('goandswim')
      expect(described_class.provider_of("#{described_class::FIN_RESULTS_BASE_URL}150097:x y.html")).to eq('fin_meeting')
    end

    it 'names Microplus for a page of its new results app too' do
      expect(described_class.provider_of('https://results.microplustimingservices.com/MasterSamorin2026/#/schedule-bydate-json/1/*')).to eq('microplus')
    end

    it 'gives nil for any other URL or none' do
      expect(described_class.provider_of('https://nuoto.ficr.it.example.test/x')).to be_nil
      expect(described_class.provider_of('ftp://nuoto.ficr.it/x')).to be_nil
      expect(described_class.provider_of('https://example.test/x')).to be_nil
      expect(described_class.provider_of('')).to be_nil
      expect(described_class.provider_of(nil)).to be_nil
    end
  end

  describe '.microplus_services?' do
    it 'is true only for a page of the new Microplus results app', :aggregate_failures do
      expect(described_class.microplus_services?('https://results.microplustimingservices.com/MasterSamorin2026/#/schedule-bydate-json/1/*')).to be(true)
      expect(described_class.microplus_services?('https://fin2025.microplustiming.com/MA_2025_06_24-29_Riccione.php')).to be(false)
      expect(described_class.microplus_services?('https://microplustimingservices.com.example.test/Meeting/')).to be(false)
      expect(described_class.microplus_services?(nil)).to be(false)
    end
  end
end

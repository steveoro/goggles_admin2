# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Sources::SeasonSelection do
  describe '.options' do
    let(:data_root) { Pathname.new(Dir.mktmpdir('season-selection-')) }
    let(:year) { SeasonBoard::YearPairs.current_year }

    after(:each) { FileUtils.rm_rf(data_root) }

    def season_of(code, begin_date)
      FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code:), begin_date:, end_date: begin_date + 6.days)
    end

    def offered_ids = described_class.options(data_root:, current: 242).map(&:last)

    it 'offers the seasons with a folder, the current one and the default one', :aggregate_failures do
      FileUtils.mkdir_p(data_root.join('results.new', '232'))
      expect(offered_ids).to include(232, 242, SeasonDefaults.default_season_id.to_i)
      expect(offered_ids).not_to include(222)
    end

    it 'offers the FINA and LEN seasons of the current year pair before their first crawl (no folder yet)', :aggregate_failures do
      len = season_of('MASLEN', Date.new(year, 8, 18))
      fina = season_of('MASFINA', Date.new(year, 7, 1))
      csi = season_of('MASCSI', Date.new(year, 10, 1))
      past = season_of('MASLEN', Date.new(year - 1, 8, 18))
      expect(offered_ids).to include(len.id, fina.id)
      expect(offered_ids).not_to include(csi.id, past.id)
    end
  end
end

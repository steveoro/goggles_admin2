# frozen_string_literal: true

require 'rails_helper'

# Saving a reviewed profile: always into a temporary folder here, never the real profiles/.
RSpec.describe PdfResults::ProfileStore do
  let(:dir) { Pathname.new(Dir.mktmpdir('profile-store-')) }
  # (a new profile drafted from the shape of the FIN one: version 1, whatever version the FIN profile has reached)
  let(:profile) { PdfResults::ProfileRegistry.find('fin').to_h.merge('id' => 'go_swim', 'name' => 'Go&Swim results', 'version' => 1) }
  let(:today) { Date.new(2026, 12, 5) }

  def save!(value = profile, **options) = described_class.save!(value, directory: dir, today:, **options)

  after(:each) { FileUtils.rm_rf(dir) }

  it 'writes profiles/<id>.yml in the compact style, with a header comment, loading back to the same profile' do
    saved = save!(profile, source: '/data/pdfs/262/2026-11-15-De_Akker-res.pdf')
    expect(saved).to have_attributes(id: 'go_swim', path: dir.join('go_swim.yml').to_s, version: 1, replaced: false)
    text = File.read(saved.path)
    expect(text.lines.first).to eq("# Go&Swim results: layout profile drafted for 2026-11-15-De_Akker-res.pdf, reviewed and saved on 2026-12-05 (version 1).\n")
    expect(text).to include("    POS: {field: rank}\n", "  anchor: [rank, lane]\n")
    expect(text.lines.size).to be <= described_class::MAX_LINES
    expect(PdfResults::Profile.load(saved.path).to_h).to eq(profile)
    expect(dir.children.map { |child| child.basename.to_s }).to eq(['go_swim.yml'])
  end

  it 'saves the YAML text of the review page' do
    text = PdfResults::ProfileStore::Emitter.call(profile)
    expect(save!(text).id).to eq('go_swim')
  end

  it 'refuses a bad id, a text that is no YAML mapping and an invalid profile' do
    expect { save!(profile.merge('id' => 'Go-Swim')) }.to raise_error(described_class::Refused) { |error| expect(error.reason).to eq(:id) }
    expect { save!("- a\n- b\n") }.to raise_error(described_class::Refused) { |error| expect(error.reason).to eq(:yaml) }
    expect { save!("id: [x\n") }.to raise_error(described_class::Refused) { |error| expect(error.reason).to eq(:yaml) }
    expect { save!(profile.merge('colour' => 'red')) }.to raise_error(PdfResults::Profile::Invalid, /colour/)
    expect(dir.children).to be_empty
  end

  it 'never replaces a stored profile unless asked, with a higher version' do
    save!
    expect { save! }.to raise_error(described_class::Refused) { |error| expect(error.reason).to eq(:exists) }
    expect { save!(overwrite: true) }.to raise_error(described_class::Refused) { |error| expect(error.reason).to eq(:version) }
    saved = save!(profile.merge('version' => 2), overwrite: true)
    expect(saved).to have_attributes(version: 2, replaced: true)
    expect(YAML.safe_load_file(saved.path)['version']).to eq(2)
  end

  it 'refuses a profile longer than MAX_LINES lines' do
    long = profile.merge('ignore' => (1..90).map { |index| "^line #{index}$" })
    expect { save!(long) }.to raise_error(described_class::Refused) { |error| expect(error.reason).to eq(:too_long) }
  end

  it 'reloads the registry only when it writes the registry folder' do
    allow(PdfResults::ProfileRegistry).to receive(:reload!)
    save!
    expect(PdfResults::ProfileRegistry).not_to have_received(:reload!)
    stub_const('PdfResults::ProfileRegistry::DIRECTORY', dir.to_s)
    described_class.save!(profile.merge('id' => 'other_one'), today:)
    expect(PdfResults::ProfileRegistry).to have_received(:reload!)
    expect(dir.join('other_one.yml')).to exist
  end
end

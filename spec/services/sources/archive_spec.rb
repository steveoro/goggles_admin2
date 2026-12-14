# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Sources::Archive do
  it 'maps a working season folder to its .done sibling and back' do
    expect(described_class.done_folder_for('results.new/262/x.json')).to eq('results.done/262')
    expect(described_class.done_folder_for('pdfs/262/x.pdf')).to eq('pdfs.done/262')
    expect(described_class.done_folder_for('manifests/262/manifest-x.pdf')).to eq('manifests.done/262')
    expect(described_class.done_folder_for('calendar.new/262/c.csv')).to eq('calendar.done/262')
    expect(described_class.working_folder_for('manifests.done/262/manifest-x.pdf')).to eq('manifests/262')
    expect(described_class.working_folder_for('results.done/262/x.json')).to eq('results.new/262')
  end

  it 'maps nothing else (dated copies, the other direction, non-season or nested folders)' do
    expect(described_class.done_folder_for('results.done.2024/262/x.json')).to be_nil
    expect(described_class.done_folder_for('results.done/262/x.json')).to be_nil
    expect(described_class.working_folder_for('results.new/262/x.json')).to be_nil
    expect(described_class.done_folder_for('results.new/misc/x.json')).to be_nil
    expect(described_class.done_folder_for('results.new/262/sub/x.json')).to be_nil
    expect(described_class.done_folder_for('results.new/262')).to be_nil
  end

  it 'reads the season of a file in a paired season folder' do
    expect(described_class.season_of('pdfs.done/262/x.pdf')).to eq(262)
    expect(described_class.season_of('misc/262/x.pdf')).to be_nil
  end
end

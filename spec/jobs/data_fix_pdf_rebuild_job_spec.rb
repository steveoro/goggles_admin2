# frozen_string_literal: true

require 'rails_helper'

# The retry of a Data-Fix rebuild after a re-extraction, while another owner held the build lease. DataFix::PdfRebuild
# is stubbed (it has its own spec).
RSpec.describe DataFixPdfRebuildJob do
  include ActiveJob::TestHelper

  let(:args) do
    { lt4_path: '/data/results.new/242/a-res-lt4.json', old_lt4_path: '/data/results.new/242/a-res-lt4.orig.json', origin: 'auto',
      season_id: 242, fin_event_id: '150091' }
  end

  def rebuild_result(refused) = DataFix::PdfRebuild::Result.new(changed: [2], discarded: refused ? [] : [2], kept: [1], refused:)

  it 'runs on the pipeline queue' do
    expect(described_class.new.queue_name).to eq('pipeline')
  end

  it 'rebuilds the source' do
    allow(DataFix::PdfRebuild).to receive(:call).and_return(rebuild_result(false))
    expect { described_class.perform_now(**args, attempt: 1) }.not_to have_enqueued_job(described_class)
    expect(DataFix::PdfRebuild).to have_received(:call).with(**args)
  end

  it 'tries again later while the lease is held' do
    allow(DataFix::PdfRebuild).to receive(:call).and_return(rebuild_result(:leased))
    expect { described_class.perform_now(**args, attempt: 2) }.to have_enqueued_job(described_class).with(**args, attempt: 3)
  end

  it 'gives up after MAX_ATTEMPTS, recording the failure' do
    allow(DataFix::PdfRebuild).to receive(:call).and_return(rebuild_result(:leased))
    expect { described_class.perform_now(**args, attempt: described_class::MAX_ATTEMPTS) }.not_to have_enqueued_job(described_class)
    expect(Ops::Event.where(kind: 'datafix.pdf_rebuild_failed').last&.data).to include('error' => a_string_including('lease'))
  end

  it 'records an error instead of raising' do
    allow(DataFix::PdfRebuild).to receive(:call).and_raise(RuntimeError, 'boom')
    expect { described_class.perform_now(**args, attempt: 1) }.not_to raise_error
    expect(Ops::Event.where(kind: 'datafix.pdf_rebuild_failed').last&.data).to include('error' => 'RuntimeError: boom')
  end
end

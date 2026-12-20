# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ExternalWatch::Http do
  let(:url) { 'https://example.test/list' }

  # (0.20.39 deferred, E1) the 'default' worker has one thread: a site that hangs holds it for 10 + 15 s per request
  it 'opens within 10 seconds and reads within 15' do
    response = Net::HTTPOK.new('1.1', '200', 'OK')
    allow(response).to receive(:body).and_return('[]')
    allow(Net::HTTP).to receive(:start).and_return(response)

    expect(described_class.get_json(url)).to eq([[], nil])
    expect(Net::HTTP).to have_received(:start).with('example.test', 443, use_ssl: true, open_timeout: 10, read_timeout: 15, max_retries: 0)
  end

  it 'answers the error text on a timeout, never raising' do
    stub_request(:get, url).to_timeout
    json, error = described_class.get_json(url)
    expect([json, error]).to match([nil, a_string_including('Timeout')])
  end
end

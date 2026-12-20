# frozen_string_literal: true

require 'net/http'

module ExternalWatch
  #
  # = ExternalWatch::Http
  #
  # One JSON GET of a site's public list (no credentials, no cookies). Never raises: answers [json, nil] or
  # [nil, error text] (status other than 2xx, a body that is not JSON, a timeout, a connection error).
  # (0.20.40) The check runs on the one-thread 'default' worker: a site that hangs holds it OPEN_TIMEOUT + READ_TIMEOUT
  # per request at most (three requests: about a minute and a quarter), with no retry (net-http retries a GET once on a
  # read timeout by default: twice the wait).
  #
  module Http
    OPEN_TIMEOUT = 10
    READ_TIMEOUT = 15

    module_function

    def get_json(url, open_timeout: OPEN_TIMEOUT, read_timeout: READ_TIMEOUT)
      uri = URI(url)
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout:, read_timeout:, max_retries: 0) do |http|
        http.get(uri.request_uri, 'Accept' => 'application/json')
      end
      return [nil, "HTTP #{response.code}"] unless response.is_a?(Net::HTTPSuccess)

      [JSON.parse(response.body.to_s), nil]
    rescue JSON::ParserError
      [nil, 'the answer is not JSON']
    rescue StandardError => e
      [nil, "#{e.class}: #{e.message}".truncate(200)]
    end
  end
end

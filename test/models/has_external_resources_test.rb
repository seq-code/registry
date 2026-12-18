require 'test_helper'

class HasExternalResourcesTest < ActiveSupport::TestCase
  include ExternalHttpHelper

  test 'http_start opens sessions with the configured time limits' do
    ENV['EXTERNAL_HTTP_READ_TIMEOUT'] = '2.5'
    sessions = with_external_http(->(_req) {}) do
      HasExternalResources.http_start('https://api.datacite.org/dois') { 1 }
    end

    assert_external_http_limits(sessions)
    assert_equal(2.5, sessions.first[:opts][:read_timeout])
    assert_equal(['api.datacite.org', 443], sessions.first.values_at(:host, :port))
  ensure
    ENV.delete('EXTERNAL_HTTP_READ_TIMEOUT')
  end

  test 'http_start uses TLS only for https' do
    sessions = with_external_http(->(_req) {}) do
      HasExternalResources.http_start('http://example.org/') { 1 }
    end

    assert_not(sessions.first[:opts][:use_ssl])
  end

  test 'http_start raises a Timeout::Error past the deadline' do
    with_http_deadline(0.2) do
      with_external_http(->(_req) { sleep(5) }) do
        assert_raises(Timeout::Error) do
          HasExternalResources.http_get('https://doi.org/ra/10.1/x')
        end
      end
    end
  end

  test 'http_get identifies the Registry and keeps other headers' do
    sessions = with_external_http(->(_req) { http_response(Net::HTTPOK, '200') }) do
      HasExternalResources.http_get(
        'https://api.datacite.org/dois/10.1/x', 'Accept' => 'application/json'
      )
    end

    req = sessions.first[:requests].first
    assert_equal('GET', req.method)
    assert_equal('/dois/10.1/x', req.path)
    assert_equal(HasExternalResources::EXTERNAL_USER_AGENT, req['User-Agent'])
    assert_equal('application/json', req['Accept'])
  end
end

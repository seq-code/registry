require 'test_helper'
require 'minitest/mock'

class Name::WikiTest < ActiveSupport::TestCase
  setup do
    @name = names(:escherichia_coli)
    @requests = []
  end

  def response(klass, code, body: '', headers: {})
    klass.new('1.1', code, '').tap do |res|
      res.instance_variable_set(:@read, true)
      res.instance_variable_set(:@body, body)
      headers.each { |key, value| res[key] = value }
    end
  end

  # Respond to every request of +@name+ with +res+, recording the URLs
  def stub_responses(res)
    requests = @requests
    @name.define_singleton_method(:external_response) do |uri|
      requests << uri
      res
    end
  end

  def with_cache(&blk)
    Rails.stub(:cache, ActiveSupport::Cache::MemoryStore.new, &blk)
  end

  test 'check_wikispecies records missing pages' do
    stub_responses(response(Net::HTTPNotFound, '404'))

    with_cache { @name.check_wikispecies }

    assert_includes(@name.wikispecies_issues_text, 'missing page')
    assert_predicate(@name, :wikispecies_checked_recently?)
  end

  test 'check_wikispecies does not report existing pages as missing' do
    stub_responses(response(Net::HTTPOK, '200', body: '<html></html>'))

    with_cache { @name.check_wikispecies }

    assert_not_includes(@name.wikispecies_issues, 'missing page')
    assert_predicate(@name, :wikispecies_checked_recently?)
  end

  test 'check_wikispecies keeps previous results and pauses when throttled' do
    @name.update_columns(
      wikispecies_issues_text: nil, wikispecies_checked_at: 1.year.ago
    )
    stub_responses(
      response(
        Net::HTTPTooManyRequests, '429', headers: { 'Retry-After' => '120' }
      )
    )

    with_cache do
      @name.check_wikispecies
      assert_nil(@name.reload.wikispecies_issues_text)
      assert_not(@name.wikispecies_checked_recently?)
      assert_equal(1, @requests.size)

      # Paused: no further requests until Retry-After has passed
      @name.check_wikispecies
      assert_equal(1, @requests.size)
    end
  end

  # Stand in for Net::HTTP.start while running the block, yielding an HTTP
  # session whose requests are answered by +responder+ (a callable taking
  # the request); the arguments of the call are kept in +@http_start+
  def with_http(responder)
    test = self
    http = Object.new
    http.define_singleton_method(:request) { |req| responder.call(req) }
    start = lambda do |host, port, **opts, &session|
      test.instance_variable_set(:@http_start, [host, port, opts])
      session.call(http)
    end
    Rails.configuration.stub(:bypass_external_apis, false) do
      Net::HTTP.stub(:start, start) { yield }
    end
  end

  test 'external requests identify the Registry in the user agent' do
    request = nil
    responder = lambda do |req|
      request = req
      response(Net::HTTPOK, '200')
    end

    with_http(responder) do
      @name.external_response('https://species.wikimedia.org/wiki/X?a=1')
    end

    assert_equal(
      HasExternalResources::EXTERNAL_USER_AGENT, request['User-Agent']
    )
    assert_equal('/wiki/X?a=1', request.path)
  end

  test 'external requests use connection timeouts and TLS for https' do
    with_http(->(_req) { response(Net::HTTPOK, '200') }) do
      @name.external_response('https://api.gbif.org/v1/species?name=X')
    end

    host, port, opts = @http_start
    assert_equal(['api.gbif.org', 443], [host, port])
    assert(opts[:use_ssl])
    assert_equal(3.0, opts[:open_timeout])
    assert_equal(8.0, opts[:read_timeout])
    assert_equal(8.0, opts[:write_timeout])
  end

  test 'external requests over the deadline fail silently' do
    ENV['EXTERNAL_HTTP_DEADLINE'] = '0.2'
    res = :not_called
    with_http(->(_req) { sleep(5) }) do
      res = @name.external_response('https://www.itis.gov/slow')
    end

    assert_nil(res)
  ensure
    ENV.delete('EXTERNAL_HTTP_DEADLINE')
  end

  test 'external requests that fail to connect return nil' do
    res = :not_called
    with_http(->(_req) { raise Net::OpenTimeout }) do
      res = @name.external_response('https://www.irmng.org/down')
    end

    assert_nil(res)
  end
end

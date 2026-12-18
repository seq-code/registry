require 'test_helper'

class WikidataClientTest < ActiveSupport::TestCase
  include ExternalHttpHelper

  setup do
    @client = WikidataClient.new
  end

  def party_response(body)
    request = HTTParty::Request.new(Net::HTTP::Get, 'https://www.wikidata.org/')
    raw = http_response(Net::HTTPOK, '200', body: body.to_json)
    HTTParty::Response.new(request, raw, -> { JSON.parse(body.to_json) })
  end

  # Stub HTTParty +verb+ with +response+ (or a callable returning it) while
  # running the block. Returns the [url, options] of each call
  def with_httparty(verb, response)
    calls = []
    fake = lambda do |url, options = {}|
      calls << [url, options]
      response.respond_to?(:call) ? response.call : response
    end
    HTTParty.stub(verb, fake) { yield }
    calls
  end

  def assert_limits(calls)
    limits = HasExternalResources.connection_timeouts
    assert_not_empty(calls)
    calls.each do |url, options|
      assert_equal(limits, options.slice(*limits.keys), url)
    end
  end

  test 'API requests are made within the time limits' do
    get_calls = with_httparty(
      :get, party_response(query: { tokens: { csrftoken: 'x' * 20 } })
    ) do
      assert_equal('x' * 20, @client.fetch_csrf_token)
    end
    post_calls = with_httparty(:post, party_response(success: 1)) do
      capture_io { @client.add_reference_to_claim('Q1$abc', 'token') }
    end

    assert_limits(get_calls)
    assert_limits(post_calls)
    # The client's own options are kept
    assert_equal(
      'json', get_calls.first.last.dig(:query, :format)
    )
    assert_equal(@client.user_agent, get_calls.first.last[:headers]['User-Agent'])
  end

  test 'SPARQL queries are made within the time limits' do
    results = { results: { bindings: [{ item: { value: 'http://www.wikidata.org/entity/Q42' } }] } }
    calls = with_httparty(:get, party_response(results)) do
      assert_equal('Q42', @client.find_taxon_entity('Escherichia coli', 'species'))
    end

    options = calls.first.last
    assert_equal(WikidataClient::SPARQL_READ_TIMEOUT, options[:read_timeout])
    assert_equal(
      HasExternalResources.connection_timeouts.except(:read_timeout),
      options.slice(:open_timeout, :write_timeout)
    )
    assert_match(%r{\Ahttps://query\.wikidata\.org/sparql}, calls.first.first)
  end

  test 'requests do not hang past the deadline' do
    with_http_deadline(0.2) do
      with_httparty(:get, -> { sleep(5) }) do
        assert_raises(Timeout::Error) { @client.fetch_csrf_token }
      end
    end
  end

  test 'SPARQL queries are retried after timeouts' do
    results = { results: { bindings: [] } }
    attempts = 0
    answer = lambda do
      attempts += 1
      raise(Net::ReadTimeout) if attempts == 1

      party_response(results)
    end
    pauses = []

    @client.stub(:sleep, ->(sec) { pauses << sec }) do
      capture_io do
        with_httparty(:get, answer) do
          assert_nil(@client.find_taxon_entity('Escherichia coli', 'species'))
        end
      end
    end

    assert_equal(2, attempts)
    assert_equal([30], pauses)
  end

  test 'SPARQL queries give up after three timeouts' do
    calls = nil
    @client.stub(:sleep, nil) do
      capture_io do
        calls = with_httparty(:get, -> { raise(Net::OpenTimeout) }) do
          assert_raises(Net::OpenTimeout) do
            @client.find_taxon_entity('Escherichia coli', 'species')
          end
        end
      end
    end

    assert_equal(3, calls.size)
  end

  test 'SPARQL queries may run past the deadline of other requests' do
    results = { results: { bindings: [] } }
    slow = lambda do
      sleep(0.5)
      party_response(results)
    end

    with_http_deadline(0.2) do
      with_httparty(:get, slow) do
        assert_nil(@client.find_taxon_entity('Escherichia coli', 'species'))
        # But not other API requests
        assert_raises(Timeout::Error) { @client.fetch_csrf_token }
      end
    end
  end
end

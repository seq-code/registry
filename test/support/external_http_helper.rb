require 'minitest/mock'
require 'net/http'

# Stubs Net::HTTP.start for tests of outbound requests, recording how each
# session was opened (to check the time limits of
# HasExternalResources.external_http_timeouts) and whether a DB transaction
# was open at the time
module ExternalHttpHelper
  def http_response(klass, code, body: '', headers: {})
    klass.new('1.1', code, '').tap do |res|
      res.instance_variable_set(:@read, true)
      res.instance_variable_set(:@body, body)
      headers.each { |key, value| res[key] = value }
    end
  end

  # Stand in for Net::HTTP.start while running the block, yielding an HTTP
  # session whose requests are answered by +responder+ (a callable taking
  # the request). Returns the sessions opened, each a Hash with the +host+,
  # +port+ and +opts+ of the call, the +requests+ sent, and +transactions+:
  # the number of DB transactions opened since the block started (other than
  # the one wrapping each test) that were still open when it was called
  def with_external_http(responder)
    sessions = []
    baseline = ActiveRecord::Base.connection.open_transactions
    start = lambda do |host, port, **opts, &blk|
      session = {
        host: host, port: port, opts: opts, requests: [],
        transactions: ActiveRecord::Base.connection.open_transactions - baseline
      }
      sessions << session
      http = Object.new
      http.define_singleton_method(:request) do |req|
        session[:requests] << req
        responder.call(req)
      end
      http.define_singleton_method(:send_request) do |verb, uri, body, hdrs|
        req = Net::HTTPGenericRequest.new(verb, true, true, uri, hdrs)
        req.body = body
        session[:requests] << req
        responder.call(req)
      end
      blk.call(http)
    end
    Rails.configuration.stub(:bypass_external_apis, false) do
      Net::HTTP.stub(:start, start) { yield }
    end
    sessions
  end

  # Assert that every session in +sessions+ was opened over TLS with the
  # time limits of HasExternalResources.external_http_timeouts, and outside
  # any DB transaction
  def assert_external_http_limits(sessions)
    limits = HasExternalResources.external_http_timeouts
    assert_not_empty(sessions)
    sessions.each do |session|
      assert(session[:opts][:use_ssl], session[:host])
      %i[open_timeout read_timeout write_timeout].each do |key|
        assert_equal(limits[key], session[:opts][key], "#{session[:host]} #{key}")
      end
      assert_equal(0, session[:transactions], "#{session[:host]} in transaction")
    end
  end

  # Run the block with +EXTERNAL_HTTP_DEADLINE+ set to +seconds+
  def with_http_deadline(seconds)
    ENV['EXTERNAL_HTTP_DEADLINE'] = seconds.to_s
    yield
  ensure
    ENV.delete('EXTERNAL_HTTP_DEADLINE')
  end
end

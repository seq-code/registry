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

  test 'transaction_open? reports the transaction of the current thread' do
    # Each test runs in a transaction
    assert(HasExternalResources.transaction_open?)
  end

  test 'transaction_open? never checks out a connection' do
    check_out = ->(*) { flunk('A connection was checked out') }
    pool = ActiveRecord::Base.connection_pool
    ActiveRecord::Base.stub(:connection, check_out) do
      # A thread without a connection
      pool.stub(:active_connection?, nil) do
        assert_equal(false, HasExternalResources.transaction_open?)
      end
      # The database is unavailable
      no_db = ->(*) { raise(ActiveRecord::ConnectionNotEstablished) }
      pool.stub(:active_connection?, no_db) do
        assert_equal(false, HasExternalResources.transaction_open?)
      end
    end
  end

  test 'requests do not need a database connection' do
    no_db = ->(*) { raise(ActiveRecord::ConnectionTimeoutError) }
    production = ActiveSupport::EnvironmentInquirer.new('production')
    Rails.stub(:env, production) do
      ActiveRecord::Base.stub(:connection, no_db) do
        ActiveRecord::Base.connection_pool.stub(:active_connection?, nil) do
          assert_equal(
            :requested, HasExternalResources.within_deadline('x') { :requested }
          )
        end
      end
    end
  end

  test 'requests inside a transaction are logged outside tests' do
    production = ActiveSupport::EnvironmentInquirer.new('production')
    logged = []
    Rails.stub(:env, production) do
      Rails.logger.stub(:warn, ->(msg) { logged << msg }) do
        HasExternalResources.within_deadline('https://example.org/') { 1 }
      end
    end

    assert_equal(
      ['External Request https://example.org/ made inside a DB transaction'],
      logged
    )
  end

  test 'within_deadline accepts a longer deadline' do
    with_http_deadline(0.1) do
      assert_equal(
        :done,
        HasExternalResources.within_deadline('x', deadline: 2) { sleep(0.3); :done }
      )
      assert_raises(Timeout::Error) do
        HasExternalResources.within_deadline('x') { sleep(0.3) }
      end
    end
  end

  test 'connection_timeouts accepts overrides' do
    assert_equal(
      { open_timeout: 3.0, read_timeout: 65, write_timeout: 8.0 },
      HasExternalResources.connection_timeouts(read_timeout: 65)
    )
  end
end

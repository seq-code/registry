require 'test_helper'

class HealthzTest < ActionDispatch::IntegrationTest
  test 'healthz answers 200 without touching the database' do
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == 'SCHEMA' }

    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
      get '/healthz'
    end

    assert_response :success
    assert_equal 'ok', response.body
    assert_match(%r{text/plain}, response.headers['Content-Type'])
    assert_empty queries
  end
end

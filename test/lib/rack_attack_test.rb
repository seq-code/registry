require 'test_helper'

class RackAttackTest < ActiveSupport::TestCase
  setup do
    @previous_store = Rack::Attack.cache.store
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    app = ->(_env) { [200, { 'Content-Type' => 'text/plain' }, ['ok']] }
    @request = Rack::MockRequest.new(Rack::Attack.new(app))
  end

  teardown do
    Rack::Attack.cache.store = @previous_store
  end

  def get(path, ip = '192.0.2.1')
    @request.get(path, 'REMOTE_ADDR' => ip)
  end

  test 'PDF requests are throttled to 10 per minute per IP' do
    10.times { assert_equal 200, get('/names/1.pdf').status }

    assert_equal 429, get('/registers/r:abc/list.pdf').status
    assert_equal 200, get('/names/1.pdf', '192.0.2.2').status # another IP
    assert_equal 200, get('/names/1').status # not a PDF
  end
end

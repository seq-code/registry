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

  def get(path, ip = '192.0.2.1', headers = {})
    @request.get(path, { 'REMOTE_ADDR' => ip }.merge(headers))
  end

  test 'PDF requests are throttled to 10 per minute per IP' do
    10.times { assert_equal 200, get('/names/1.pdf').status }

    assert_equal 429, get('/registers/r:abc/list.pdf').status
    assert_equal 200, get('/names/1.pdf', '192.0.2.2').status # another IP
    assert_equal 200, get('/names/1').status # not a PDF
  end

  test 'PDFs requested through the format parameter or Accept are throttled' do
    5.times { assert_equal 200, get('/registers/r:abc/list?format=pdf').status }
    5.times do
      res = get('/registers/r:abc/table', '192.0.2.1', 'HTTP_ACCEPT' => 'application/pdf')
      assert_equal 200, res.status
    end

    assert_equal 429, get('/names/1?format=pdf').status
    assert_equal 429, get('/names/1.pdf').status
  end

  test 'stored PDF downloads are not throttled' do
    20.times do
      assert_equal 200, get('/rails/active_storage/blobs/redirect/abc/paper.pdf').status
      assert_equal 200, get('/rails/active_storage/disk/abc/paper.pdf').status
      assert_equal 200, get('/registers/r:abc/certificate_image.pdf').status
      assert_equal 200, get('/registers/r:abc/publication_pdf.pdf').status
    end

    assert_equal 200, get('/names/1.pdf').status
  end

  test 'other formats of PDF pages are not throttled' do
    20.times do
      assert_equal 200, get('/names/1.json').status
      assert_equal 200, get('/registers/r:abc/list').status
      assert_equal 200, get('/names/1', '192.0.2.1', 'HTTP_ACCEPT' => 'text/html,*/*').status
    end
  end
end

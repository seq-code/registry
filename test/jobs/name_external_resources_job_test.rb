require 'test_helper'
require 'minitest/mock'

class NameExternalResourcesJobTest < ActiveJob::TestCase
  setup do
    @name = names(:escherichia_coli)
    @name.update_columns(
      queued_external: 1.minute.ago,
      irmng_json: nil, itis_json: nil, gbif_json: nil
    )
    @events = []
  end

  def ok(body)
    Net::HTTPOK.new('1.1', '200', 'OK').tap do |res|
      res.instance_variable_set(:@read, true)
      res.instance_variable_set(:@body, body)
    end
  end

  # Answer external requests of +@name+ locally, recording for each one how
  # many transactions were open at the time
  def stub_external_responses
    events = @events
    ok = method(:ok)
    irmng = [[{ url: 'https://irmng.org/1', scientificname: 'Escherichia coli',
                authority: 'X', kingdom: 'Bacteria' }]].to_json
    @name.define_singleton_method(:external_response) do |uri|
      events << [:request, ActiveRecord::Base.connection.open_transactions]
      ok.call(uri.include?('irmng') ? irmng : '{"results":[]}')
    end
  end

  def record_writes(&blk)
    events = @events
    callback = lambda do |*, payload|
      sql = payload[:sql].to_s
      events << [:write, sql] if sql =~ /\A\s*(UPDATE|INSERT|DELETE)/i
    end
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record', &blk)
  end

  test 'external requests run outside of any transaction, before any write' do
    stub_external_responses
    baseline = ActiveRecord::Base.connection.open_transactions

    Rails.configuration.stub(:bypass_external_apis, false) do
      record_writes { NameExternalResourcesJob.perform_now(@name) }
    end

    requests = @events.select { |e| e.first == :request }
    assert_equal(2, requests.size) # IRMNG and GBIF
    assert(requests.all? { |e| e.last == baseline }, @events.inspect)

    # No write happens until all requests are done
    first_write = @events.index { |e| e.first == :write }
    assert_not_nil(first_write)
    assert(@events[first_write..].none? { |e| e.first == :request })

    @name.reload
    assert_nil(@name.queued_external)
    assert_not_nil(@name.irmng_json)
    assert_not_nil(@name.gbif_json)
    assert_not(@name.make_external_requests)
  end

  test 'the queued flag is cleared even if the name cannot be saved' do
    stub_external_responses
    @name.define_singleton_method(:save) { |*| false }

    Rails.configuration.stub(:bypass_external_apis, false) do
      NameExternalResourcesJob.perform_now(@name)
    end

    assert_nil(@name.reload.queued_external)
  end
end

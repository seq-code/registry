require 'test_helper'

class RegisterTest < ActiveSupport::TestCase
  include ExternalHttpHelper

  setup do
    @register = registers(:draft)
    # A validated list, as required to publish it
    @register.update_columns(validated: true, title: 'A validated list')
    @register.publication_pdf.attach(
      io: StringIO.new('%PDF-1.4'), filename: 'paper.pdf',
      content_type: 'application/pdf'
    )
    @editor = users(:admin).tap { |u| u.update_columns(editor: true) }
    @previous_datacite = Rails.configuration.try(:datacite)
    Rails.configuration.datacite = {
      host: 'https://api.test.datacite.org', prefix: '10.0000',
      user: 'user', password: 'password'
    }
  end

  teardown do
    Rails.configuration.datacite = @previous_datacite
  end

  # Publish +@register+ as +action+ on DataCite, with DataCite answering
  # through +responder+ and without rendering the documents
  def publish(action, responder)
    sessions = nil
    RegistersController.stub(:render, '') do
      sessions = with_external_http(responder) do
        @result = @register.publish(@editor, action)
      end
    end
    sessions
  end

  # DataCite answering +doi_state+ (:missing or :exists) to DOI lookups, and
  # +answer+ (a callable) to every other request
  def datacite(doi_state, answer)
    lambda do |req|
      if req.method == 'GET'
        doi_state == :exists ?
          http_response(Net::HTTPOK, '200', body: '{}') :
          http_response(Net::HTTPNotFound, '404', body: '{}')
      else
        answer.call(req)
      end
    end
  end

  def requests(sessions)
    sessions.flat_map { |s| s[:requests] }.map { |r| [r.method, r.path] }
  end

  test 'publish registers the DOI within the time limits, outside transactions' do
    rejected = lambda do |_req|
      http_response(
        Net::HTTPUnprocessableEntity, '422',
        body: { errors: [{ title: 'Invalid XML' }] }.to_json
      )
    end

    sessions = publish('publish', datacite(:missing, rejected))

    assert_equal(
      ['api.test.datacite.org'] * 2, sessions.map { |s| s[:host] }
    )
    assert_external_http_limits(sessions)
    doi = @register.propose_doi
    assert_equal([['GET', "/dois/#{doi}"], %w[POST /dois]], requests(sessions))
    # DataCite errors are still reported to the user
    assert_equal(false, @result)
    assert_equal(
      'DataCite returned "Unprocessable Entity": Invalid XML',
      @register.status_alert
    )
    assert_not(@register.reload.published?)
  end

  test 'publish creates new DOIs and marks the list published' do
    created = ->(_req) { http_response(Net::HTTPCreated, '201', body: '{}') }

    sessions = publish('publish', datacite(:missing, created))

    assert(@result, @register.status_alert)
    assert_equal('POST', requests(sessions).last.first)
    @register.reload
    assert(@register.published?)
    assert_equal(@register.propose_doi, @register.published_doi)
  end

  test 'publish updates DOIs that DataCite already created' do
    # E.g., a previous attempt timed out after DataCite created the DOI
    updated = ->(_req) { http_response(Net::HTTPOK, '200', body: '{}') }

    sessions = publish('publish', datacite(:exists, updated))

    assert(@result, @register.status_alert)
    doi = @register.propose_doi
    assert_equal(['PUT', "/dois/#{doi}"], requests(sessions).last)
    body = JSON.parse(sessions.last[:requests].first.body)
    assert_equal('publish', body.dig('data', 'attributes', 'event'))
    assert(@register.reload.published?)
  end

  test 'publish reports DataCite timeouts and can be retried' do
    with_http_deadline(0.2) do
      publish('publish', datacite(:missing, ->(_req) { sleep(5) }))
    end

    assert_equal(false, @result)
    assert_match(/did not respond in time/, @register.status_alert)
    assert_match(/publish again/, @register.status_alert)
    assert_not(@register.reload.published?)

    # DataCite did create the DOI: publishing again completes it
    ok = ->(_req) { http_response(Net::HTTPOK, '200', body: '{}') }
    sessions = publish('publish', datacite(:exists, ok))
    assert(@result, @register.status_alert)
    assert_equal('PUT', requests(sessions).last.first)
    assert(@register.reload.published?)
  end

  # DataCite answering +response+ to the DOI lookup, and failing the test if
  # the DOI is then created or updated
  def datacite_lookup(response)
    lambda do |req|
      req.method == 'GET' ?
        response :
        flunk('The DOI should not be created without the lookup')
    end
  end

  test 'publish reports DataCite errors answering the DOI lookup' do
    unauthorized = http_response(
      Net::HTTPUnauthorized, '401',
      body: { errors: [{ title: 'Bad credentials' }] }.to_json
    )

    sessions = publish('publish', datacite_lookup(unauthorized))

    assert_equal(false, @result)
    assert_equal(1, sessions.size)
    assert_equal(
      'DataCite returned "Unauthorized": Bad credentials',
      @register.status_alert
    )
    assert_not(@register.reload.published?)
  end

  test 'publish reports DataCite errors without a JSON body' do
    unavailable = http_response(
      Net::HTTPServiceUnavailable, '503', body: '<html>Unavailable</html>'
    )

    publish('publish', datacite_lookup(unavailable))

    assert_equal(false, @result)
    assert_equal(
      'DataCite returned "Service Unavailable": ', @register.status_alert
    )
  end
end

require 'test_helper'

class WikispeciesClientServiceTest < ActiveSupport::TestCase
  include ExternalHttpHelper

  setup do
    @credential = users(:contributor).create_wikispecies_credential!(
      access_token: 'old', refresh_token: 'ref', expires_at: 1.hour.ago,
      wiki_username: 'Wiki User'
    )
  end

  def with_wikimedia_credentials(&blk)
    creds = { client_key: 'key', client_secret: 'secret' }
    Rails.application.credentials.stub(:wikimedia, creds, &blk)
  end

  test 'refreshes tokens and creates pages within the time limits' do
    responder = lambda do |req|
      body =
        if req.path.include?('oauth2')
          { access_token: 'new', expires_in: 3600 }
        elsif req.method == 'GET'
          { query: { tokens: { csrftoken: 'csrf' } } }
        else
          { edit: { result: 'Success' } }
        end
      http_response(Net::HTTPOK, '200', body: body.to_json)
    end

    sessions = with_external_http(responder) do
      with_wikimedia_credentials do
        client = WikispeciesClientService.new(@credential)
        client.create_page(title: 'X', content: 'Y', summary: 'Z')
      end
    end

    assert_equal(
      %w[meta.wikimedia.org species.wikimedia.org species.wikimedia.org],
      sessions.map { |s| s[:host] }
    )
    assert_external_http_limits(sessions)
    assert_equal('new', @credential.reload.access_token)
    assert_equal(
      'Bearer new', sessions.last[:requests].first['Authorization']
    )
  end

  test 'still reports API errors as WikispeciesClientService::Error' do
    @credential.update!(expires_at: 1.hour.from_now)
    responder = lambda do |req|
      body =
        if req.method == 'GET'
          { query: { tokens: { csrftoken: 'csrf' } } }
        else
          { error: { info: 'The page already exists' } }
        end
      http_response(Net::HTTPOK, '200', body: body.to_json)
    end

    with_external_http(responder) do
      client = WikispeciesClientService.new(@credential)
      error = assert_raises(WikispeciesClientService::Error) do
        client.create_page(title: 'X', content: 'Y', summary: 'Z')
      end
      assert_equal('The page already exists', error.message)
    end
  end

  test 'reports timeouts as WikispeciesClientService::Error' do
    with_http_deadline(0.2) do
      with_external_http(->(_req) { sleep(5) }) do
        with_wikimedia_credentials do
          error = assert_raises(WikispeciesClientService::Error) do
            WikispeciesClientService.new(@credential)
          end
          assert_match(/did not respond in time/, error.message)
        end
      end
    end

    assert_equal('old', @credential.reload.access_token)
  end

  test 'reports connection failures as WikispeciesClientService::Error' do
    @credential.update!(expires_at: 1.hour.from_now)
    with_external_http(->(_req) { raise(Errno::ECONNREFUSED) }) do
      client = WikispeciesClientService.new(@credential)
      assert_raises(WikispeciesClientService::Error) do
        client.create_page(title: 'X', content: 'Y', summary: 'Z')
      end
    end
  end

  test 'a page that times out does not stop the submission of others' do
    @credential.update!(expires_at: 1.hour.from_now)
    name = names(:escherichia_coli)
    result = nil
    with_http_deadline(0.2) do
      with_external_http(->(_req) { sleep(5) }) do
        client = WikispeciesClientService.new(@credential)
        name.stub(:validated?, true) do
          name.stub(:parent, nil) do
            name.stub(:wikispecies_needs_template?, false) do
              name.stub(:wikispecies_page_exists?, false) do
                name.stub(:wikispecies_page_wikitext, 'Text') do
                  result = name.submit_to_wikispecies!(client)
                end
              end
            end
          end
        end
      end
    end

    # Handled like any other Wikispecies error, so the job carries on
    assert_equal(:error, result)
  end
end

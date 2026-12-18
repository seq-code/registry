require 'test_helper'

class Wikispecies::OauthControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  include ExternalHttpHelper

  setup do
    @user = users(:contributor)
    sign_in(@user)
  end

  def oauth_state
    get(wikispecies_oauth_authorize_url)
    Rack::Utils.parse_query(URI(response.location).query)['state']
  end

  test 'callback requests the token and username within the time limits' do
    state = oauth_state
    responder = lambda do |req|
      body =
        if req.method == 'POST'
          { access_token: 'tok', refresh_token: 'ref', expires_in: 3600 }
        else
          { query: { userinfo: { name: 'Wiki User' } } }
        end
      http_response(Net::HTTPOK, '200', body: body.to_json)
    end

    sessions = with_external_http(responder) do
      get(wikispecies_oauth_callback_url, params: { state: state, code: 'c' })
    end

    assert_redirected_to(dashboard_path)
    assert_equal(
      %w[meta.wikimedia.org species.wikimedia.org], sessions.map { |s| s[:host] }
    )
    assert_external_http_limits(sessions)
    credential = @user.reload.wikispecies_credential
    assert_equal('Wiki User', credential.wiki_username)
    assert_equal('tok', credential.access_token)
  end

  test 'callback reports timeouts without saving the credential' do
    state = oauth_state
    with_http_deadline(0.2) do
      with_external_http(->(_req) { sleep(5) }) do
        get(wikispecies_oauth_callback_url, params: { state: state, code: 'c' })
      end
    end

    assert_redirected_to(edit_user_registration_path)
    assert_match(/did not respond in time/, flash[:alert])
    assert_nil(@user.reload.wikispecies_credential)
  end

  test 'callback reports a timeout fetching the username' do
    state = oauth_state
    responder = lambda do |req|
      raise(Net::ReadTimeout) if req.method == 'GET'

      http_response(Net::HTTPOK, '200', body: { access_token: 'tok' }.to_json)
    end

    with_external_http(responder) do
      get(wikispecies_oauth_callback_url, params: { state: state, code: 'c' })
    end

    assert_redirected_to(edit_user_registration_path)
    assert_match(/did not respond in time/, flash[:alert])
    assert_nil(@user.reload.wikispecies_credential)
  end

  def assert_state_rejected(params)
    no_request = ->(_req) { flunk('Unexpected request to Wikimedia') }
    sessions = with_external_http(no_request) do
      get(wikispecies_oauth_callback_url, params: params)
    end

    assert_empty(sessions)
    assert_redirected_to(edit_user_registration_path)
    assert_equal('Invalid OAuth state', flash[:alert])
    assert_nil(@user.reload.wikispecies_credential)
  end

  test 'callback rejects requests without a state' do
    # No authorization was started in this session
    assert_state_rejected(code: 'c')
    assert_state_rejected(code: 'c', state: '')
  end

  test 'callback rejects unexpected states' do
    oauth_state
    assert_state_rejected(code: 'c', state: 'not-the-state')
  end

  test 'callback rejects malformed states' do
    state = oauth_state
    assert_state_rejected(code: 'c', state: [state])
  end

  test 'callback rejects states that were already used' do
    state = oauth_state
    assert_state_rejected(code: 'c', state: 'wrong')
    # The expected state is forgotten after any attempt
    assert_state_rejected(code: 'c', state: state)
  end
end

require 'test_helper'

class Registers::ObserversTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @register = registers(:draft)
    @user = users(:contributor)
  end

  test 'observe adds the signed in user as an observer' do
    sign_in(@user)

    assert_difference('ObserveRegister.count', 1) do
      post observe_register_url(@register)
    end

    assert @register.reload.observing?(@user)
    assert_redirected_to register_url(@register)
  end

  test 'observing twice is idempotent and does not raise' do
    sign_in(@user)
    post observe_register_url(@register)

    assert_no_difference('ObserveRegister.count') do
      post observe_register_url(@register)
    end

    assert @register.reload.observing?(@user)
    assert_redirected_to register_url(@register)
  end

  test 'observe honours a safe from parameter' do
    sign_in(@user)

    post observe_register_url(@register, from: registers_path)

    assert_redirected_to registers_path
  end

  test 'unobserve removes the signed in user as an observer' do
    sign_in(@user)
    @register.add_observer(@user)

    assert_difference('ObserveRegister.count', -1) do
      delete unobserve_register_url(@register)
    end

    assert_not @register.reload.observing?(@user)
    assert_redirected_to register_url(@register)
  end

  test 'unobserving an unobserved list does not raise' do
    sign_in(@user)

    assert_no_difference('ObserveRegister.count') do
      delete unobserve_register_url(@register)
    end

    assert_not @register.reload.observing?(@user)
    assert_redirected_to register_url(@register)
  end

  test 'observe requires an authenticated user' do
    assert_no_difference('ObserveRegister.count') do
      post observe_register_url(@register)
    end

    assert_redirected_to new_user_session_url
  end

  test 'unobserve requires an authenticated user' do
    @register.add_observer(@user)

    assert_no_difference('ObserveRegister.count') do
      delete unobserve_register_url(@register)
    end

    assert @register.reload.observing?(@user)
    assert_redirected_to new_user_session_url
  end

  test 'GET observe does not change state' do
    sign_in(@user)

    assert_no_difference('ObserveRegister.count') do
      get observe_register_url(@register)
    end

    assert_not @register.reload.observing?(@user)
    assert_redirected_to register_url(@register)
  end

  test 'GET observe does not change state for anonymous visitors' do
    assert_no_difference('ObserveRegister.count') do
      get observe_register_url(@register)
    end

    assert_redirected_to register_url(@register)
  end

  test 'GET unobserve only asks for confirmation' do
    sign_in(@user)
    @register.add_observer(@user)

    assert_no_difference('ObserveRegister.count') do
      get unobserve_register_url(@register)
    end

    assert_response :success
    assert @register.reload.observing?(@user)
    assert_includes response.body, 'Stop email alerts'
  end

  test 'the register page offers observe as a POST link' do
    sign_in(@user)

    get register_url(@register)

    assert_response :success
    assert_select(
      'a[href=?][data-method=?]',
      observe_register_url(@register, from: register_path(@register)), 'post'
    )
  end

  test 'the register page offers unobserve as a DELETE link' do
    sign_in(@user)
    @register.add_observer(@user)

    get register_url(@register)

    assert_response :success
    assert_select(
      'a[href=?][data-method=?]',
      unobserve_register_url(@register, from: register_path(@register)),
      'delete'
    )
  end

  test 'GET unobserve requires an authenticated user' do
    @register.add_observer(@user)

    assert_no_difference('ObserveRegister.count') do
      get unobserve_register_url(@register)
    end

    assert_redirected_to new_user_session_url
  end
end

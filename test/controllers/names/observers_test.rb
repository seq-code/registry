require 'test_helper'

class Names::ObserversTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  setup do
    @name = names(:escherichia)
    @user = users(:contributor)
  end

  test 'observe adds the signed in user as an observer' do
    sign_in(@user)

    assert_difference('ObserveName.count', 1) do
      post observe_name_url(@name)
    end

    assert @name.reload.observing?(@user)
    assert_redirected_to name_url(@name)
  end

  test 'observing twice is idempotent and does not raise' do
    sign_in(@user)
    post observe_name_url(@name)

    assert_no_difference('ObserveName.count') do
      post observe_name_url(@name)
    end

    assert @name.reload.observing?(@user)
    assert_redirected_to name_url(@name)
  end

  test 'observe honours a safe from parameter' do
    sign_in(@user)

    post observe_name_url(@name, from: names_path)

    assert_redirected_to names_path
  end

  test 'unobserve removes the signed in user as an observer' do
    sign_in(@user)
    @name.add_observer(@user)

    assert_difference('ObserveName.count', -1) do
      delete unobserve_name_url(@name)
    end

    assert_not @name.reload.observing?(@user)
    assert_redirected_to name_url(@name)
  end

  test 'unobserving an unobserved name does not raise' do
    sign_in(@user)

    assert_no_difference('ObserveName.count') do
      delete unobserve_name_url(@name)
    end

    assert_not @name.reload.observing?(@user)
    assert_redirected_to name_url(@name)
  end

  test 'observe requires an authenticated user' do
    assert_no_difference('ObserveName.count') do
      post observe_name_url(@name)
    end

    assert_redirected_to new_user_session_url
  end

  test 'unobserve requires an authenticated user' do
    @name.add_observer(@user)

    assert_no_difference('ObserveName.count') do
      delete unobserve_name_url(@name)
    end

    assert @name.reload.observing?(@user)
    assert_redirected_to new_user_session_url
  end

  test 'GET observe does not change state' do
    sign_in(@user)

    assert_no_difference('ObserveName.count') do
      get observe_name_url(@name)
    end

    assert_not @name.reload.observing?(@user)
    assert_redirected_to name_url(@name)
  end

  test 'GET observe does not change state for anonymous visitors' do
    assert_no_difference('ObserveName.count') do
      get observe_name_url(@name)
    end

    assert_redirected_to name_url(@name)
  end

  test 'GET unobserve only asks for confirmation' do
    sign_in(@user)
    @name.add_observer(@user)

    assert_no_difference('ObserveName.count') do
      get unobserve_name_url(@name)
    end

    assert_response :success
    assert @name.reload.observing?(@user)
    assert_includes response.body, 'Stop email alerts'
  end

  test 'the name page offers observe as a POST link' do
    sign_in(@user)

    get name_url(@name)

    assert_response :success
    assert_select(
      'a[href=?][data-method=?]',
      observe_name_url(@name, from: name_path(@name)), 'post'
    )
  end

  test 'the name page offers unobserve as a DELETE link' do
    sign_in(@user)
    @name.add_observer(@user)

    get name_url(@name)

    assert_response :success
    assert_select(
      'a[href=?][data-method=?]',
      unobserve_name_url(@name, from: name_path(@name)), 'delete'
    )
  end

  test 'GET unobserve requires an authenticated user' do
    @name.add_observer(@user)

    assert_no_difference('ObserveName.count') do
      get unobserve_name_url(@name)
    end

    assert_redirected_to new_user_session_url
  end
end

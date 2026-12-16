require 'test_helper'

class Registers::HistoriesControllerTest < ActionDispatch::IntegrationTest
  test 'renders the history of all names in the list' do
    register = registers(:submitted)
    in_list = names(:type_genome_with_locations)
    other = names(:escherichia_coli)
    in_list.update!(authority: 'Smith')
    names(:bacillus).update!(register: register, authority: 'Cohn')
    other.update!(authority: 'Castellani')

    get register_history_path(register)

    assert_response :success
    assert_select '.name-history-version', count: 2
    assert_select '.name-history-name a[href=?]', name_path(in_list)
    assert_select '.name-history-name a[href=?]', name_path(other), count: 0
  end

  test 'renders history since a date' do
    register = registers(:submitted)
    name = names(:type_genome_with_locations)
    travel_to(Time.utc(2024, 1, 10)) { name.update!(authority: 'Old') }
    travel_to(Time.utc(2024, 2, 10)) { name.update!(authority: 'New') }

    get register_history_path(register, since: '2024-02-01')

    assert_response :success
    assert_select '.name-history-version', count: 1
    assert_select 'a', text: 'Show full history'
  end

  test 'does not reveal the history of a private list' do
    register = registers(:draft)

    get register_history_path(register)

    assert_redirected_to root_path
  end
end

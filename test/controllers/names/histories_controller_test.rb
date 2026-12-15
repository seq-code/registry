require 'test_helper'

class Names::HistoriesControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  test 'renders public history' do
    name = names(:escherichia_coli)
    name.update!(authority: 'Smith', etymology_xx_description: 'of the colon')
    PublicationName.create!(name: name, publication: publications(:one))

    get name_history_path(name)

    assert_response :success
    assert_select '.name-history-version', count: 2
  end

  test 'renders history since a date' do
    name = names(:escherichia_coli)
    travel_to(Time.zone.local(2024, 1, 10)) { name.update!(authority: 'Old') }
    travel_to(Time.zone.local(2024, 2, 10)) { name.update!(authority: 'New') }

    get name_history_path(name, since: '2024-02-01')

    assert_response :success
    assert_select '.name-history-version', count: 1
    assert_select 'a', text: 'Show full history'
  end

  test 'renders history since a time in UTC' do
    name = names(:escherichia_coli)
    travel_to(Time.utc(2024, 2, 1, 11, 59)) { name.update!(authority: 'Old') }
    travel_to(Time.utc(2024, 2, 1, 12)) { name.update!(authority: 'New') }

    %w[2024-02-01T12:00 2024-02-01T12:00:00Z].each do |since|
      get name_history_path(name, since: since)

      assert_response :success
      assert_select '.name-history-version', count: 1
      assert_select 'time', text: '2024-02-01 12:00 UTC'
    end
  end

  test 'ignores an invalid since date' do
    name = names(:escherichia_coli)
    name.update!(authority: 'Smith')

    %w[yesterday 2024-02-31 2024-01-31T25:00 2024-01-31T12:00+01:00].each do |since|
      get name_history_path(name, since: since)

      assert_response :success
      assert_select '.name-history-version', count: 1
      assert_select 'a', text: 'Show full history', count: 0
    end
  end

  test 'renders paratype history under its strain' do
    name = names(:escherichia_coli)
    strain = strains(:two)
    NameParatype.create!(name: name, nomenclatural_type: strain, publication: publications(:two))

    get name_history_path(name)

    assert_response :success
    assert_select '.name-history-record th', text: "Paratype: #{strain.title(sup: false)}"
  end

  test 'does not reveal private name history' do
    name = Name.create!(
      name: 'E. coli', rank: 'species', status: 5, created_by: users(:contributor)
    )
    name.update!(syllabication: 'co.li')

    get name_history_path(name)

    assert_select 'h3', text: 'Insufficient permits'
    assert_select '.name-history-version', count: 0
  end
end

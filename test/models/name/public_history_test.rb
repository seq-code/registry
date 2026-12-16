require 'test_helper'

class Name::PublicHistoryTest < ActiveSupport::TestCase
  setup do
    @name = names(:escherichia_coli)
    @history = Name::PublicHistory.new(@name)
  end

  test 'shows public attributes and external identifiers but not cached data or workflow controls' do
    @name.update!(
      authority: 'Castellani and Chalmers 1919', gtdb_accession: 's__Escherichia coli',
      gbif_json: '{}', queued_external: Time.current, protect_from_lpsn: 'name'
    )

    assert_equal({
      'authority' => [nil, 'Castellani and Chalmers 1919'],
      'gtdb_accession' => [nil, 's__Escherichia coli']
    }, latest_change)
  end

  test 'omits name creation and versions without public changes' do
    name = Name.create!(name: 'Escherichia ruysiae', rank: 'species')
    name.update!(gbif_json: '{}')

    assert_empty Name::PublicHistory.new(name).versions(page: 1)
  end

  test 'lists only versions recorded since the given time' do
    travel_to(Time.zone.local(2024, 2, 1, 11, 59)) { @name.update!(authority: 'Old') }
    travel_to(Time.zone.local(2024, 2, 1, 12)) { @name.update!(authority: 'New') }

    versions = @history.versions(page: 1, since: Time.zone.local(2024, 2, 1, 12))

    assert_equal([{ 'authority' => %w[Old New] }], versions.map { |v| @history.changes_for(v) })
  end

  test 'groups versions by name in the order of a register list' do
    first = names(:bacillus)
    second = names(:bacillus_subtilis)
    travel_to(1.day.ago) { first.update!(authority: 'Cohn') }
    second.update!(authority: 'Ehrenberg')
    first.update!(authority: 'Cohn 1872')
    # Saving recomputes name_order, whose punctuation sorts differently under
    # each operating system's collation; plain letters sort alike everywhere.
    first.update_column(:name_order, 'a')
    second.update_column(:name_order, 'b')
    history = Name::PublicHistory.new(Name.where(id: [first, second]))

    versions = history.versions(page: 1, by_name: true)

    assert_equal([[first, 'Cohn 1872'], [first, 'Cohn'], [second, 'Ehrenberg']],
                 versions.map { |v| [v.owner, v.changeset['authority'].last] })
  end

  test 'shows adding an etymology' do
    @name.update!(etymology_xx_lang: 'N.L.', etymology_xx_description: 'of the colon')

    assert_equal({ 'etymology' => [
      { 'name' => 'Escherichia coli', 'etymology_xx_lang' => nil,
        'etymology_xx_description' => nil },
      { 'name' => 'Escherichia coli', 'etymology_xx_lang' => 'N.L.',
        'etymology_xx_description' => 'of the colon' }
    ] }, latest_change)
  end

  test 'shows changing an etymology with its unchanged parts' do
    @name.update!(etymology_xx_lang: 'N.L.', etymology_xx_description: 'of the colon')
    @name.update!(etymology_xx_description: 'from the colon')

    assert_equal({ 'etymology' => [
      { 'name' => 'Escherichia coli', 'etymology_xx_lang' => 'N.L.',
        'etymology_xx_description' => 'of the colon' },
      { 'name' => 'Escherichia coli', 'etymology_xx_lang' => 'N.L.',
        'etymology_xx_description' => 'from the colon' }
    ] }, latest_change)
  end

  test 'shows renaming with the etymology under each name' do
    @name.update!(etymology_xx_lang: 'N.L.', etymology_xx_description: 'of the colon')
    @name.update!(name: 'Escherichia colonica')

    assert_equal({
      'name' => ['Escherichia coli', 'Escherichia colonica'],
      'etymology' => [
        { 'name' => 'Escherichia coli', 'etymology_xx_lang' => 'N.L.',
          'etymology_xx_description' => 'of the colon' },
        { 'name' => 'Escherichia colonica', 'etymology_xx_lang' => 'N.L.',
          'etymology_xx_description' => 'of the colon' }
      ]
    }, latest_change)
  end

  test 'shows setting a nomenclatural type' do
    @name.update!(nomenclatural_type: strains(:one))

    assert_equal({ 'nomenclatural_type' => [[nil, nil], ['Strain', strains(:one).id]] },
                 latest_change)
  end

  test 'shows changing a nomenclatural type' do
    @name.update!(nomenclatural_type: strains(:one))
    @name.update!(nomenclatural_type: strains(:two))

    assert_equal({ 'nomenclatural_type' => [
      ['Strain', strains(:one).id], ['Strain', strains(:two).id]
    ] }, latest_change)
  end

  test 'shows removing a nomenclatural type' do
    @name.update!(nomenclatural_type: strains(:one))
    @name.update!(nomenclatural_type: nil)

    assert_equal({ 'nomenclatural_type' => [['Strain', strains(:one).id], [nil, nil]] },
                 latest_change)
  end

  test 'shows linking a publication' do
    PublicationName.create!(name: @name, publication: publications(:one))

    assert_equal({ 'linked' => [false, true] }, latest_change)
  end

  test 'shows unlinking a publication' do
    link = PublicationName.create!(name: @name, publication: publications(:one))
    link.destroy!

    assert_equal({ 'linked' => [true, false] }, latest_change)
  end

  test 'shows linking a placement' do
    Placement.create!(name: @name, parent: names(:escherichia))

    assert_equal({ 'linked' => [false, true] }, latest_change)
  end

  test 'shows changing a placement' do
    placement = Placement.create!(name: @name, parent: names(:escherichia))
    placement.update!(publication: publications(:one))
    placement.update!(gtdb_taxonomy: true) # Versioned, not public

    assert_equal({ 'publication_id' => [nil, publications(:one).id] }, latest_change)
  end

  test 'shows unlinking a placement' do
    placement = Placement.create!(name: @name, parent: names(:escherichia))
    placement.destroy!

    assert_equal({ 'linked' => [true, false] }, latest_change)
  end

  test 'shows linking a paratype' do
    NameParatype.create!(name: @name, nomenclatural_type: strains(:two), publication: publications(:one))

    assert_equal({ 'linked' => [false, true] }, latest_paratype_change)
  end

  test 'shows changing a paratype publication without its unchanged strain' do
    paratype = NameParatype.create!(
      name: @name, nomenclatural_type: strains(:two), publication: publications(:one)
    )
    paratype.update!(publication: publications(:two))

    assert_equal({ 'publication_id' => [publications(:one).id, publications(:two).id] },
                 latest_paratype_change)
  end

  test 'shows unlinking a paratype' do
    paratype = NameParatype.create!(
      name: @name, nomenclatural_type: strains(:two), publication: publications(:one)
    )
    paratype.destroy!

    assert_equal({ 'linked' => [true, false] }, latest_paratype_change)
  end

  test 'lists name and relationship changes together newest first' do
    PublicationName.create!(name: @name, publication: publications(:one))
    @name.update!(authority: 'Castellani and Chalmers 1919')

    versions = @history.versions(page: 1).to_a

    assert_equal 2, versions.size
    assert_equal({ 'authority' => [nil, 'Castellani and Chalmers 1919'] },
                 @history.changes_for(versions.first))
    assert_equal({ 'linked' => [false, true] }, @history.changes_for(versions.second))
  end

  test 'excludes placements of other names' do
    Placement.create!(name: names(:escherichia_colie), parent: names(:escherichia))

    assert_empty @history.versions(page: 1)
  end

  test 'filters in the database exactly the versions with displayable changes' do
    record_versions_of_every_kind
    created = Name.create!(name: 'Escherichia ruysiae', rank: 'species')
    created.update!(authority: 'van der Putten et al. 2021')
    names = Name.where(id: [@name, created])
    history = Name::PublicHistory.new(names)

    all = Version.where(owner: names).to_a
    displayable = all.select { |version| history.changes_for(version).any? }

    assert_operator displayable.size, :<, all.size
    assert_equal displayable.map(&:id).sort,
                 history.versions(page: 1).map(&:id).sort
  end

  private

  # Versions with and without public changes, of every kind of record.
  def record_versions_of_every_kind
    strain = strains(:two)
    @name.update!(authority: 'Smith', etymology_xx_description: 'of the colon')
    @name.update!(queued_external: Time.current) # Versioned, not public
    @name.update!(notes: 'Internal notes')
    @name.update!(nomenclatural_type: strain)
    @name.update!(nomenclatural_type: genomes(:with_locations))
    @name.update!(name: 'Escherichia colii') # Etymology recorded unchanged
    @name.update!(description: 'A gut bacterium')
    link = PublicationName.create!(name: @name, publication: publications(:one))
    link.update!(emends: true)
    link.destroy!
    placement = Placement.create!(name: @name, parent: names(:escherichia))
    placement.update!(publication: publications(:one))
    placement.update!(gtdb_taxonomy: true) # Versioned, not public
    paratype = NameParatype.create!(name: @name, nomenclatural_type: strain, publication: publications(:two))
    paratype.update!(publication: publications(:one))
    paratype.destroy!
  end

  def latest_change
    @history.changes_for(@history.versions(page: 1).first)
  end

  # Creating a paratype also links its publication, which adds its own version.
  def latest_paratype_change
    version = @history.versions(page: 1).find { |v| v.record_type == 'NameParatype' }
    @history.changes_for(version)
  end
end

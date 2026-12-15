class Name::PublicHistory
  # Only these recorded attributes appear in the public history.
  NAME_KEYS = %w[
    name rank syllabication status priority_date authority
    nomenclatural_status taxonomic_status proposal_kind corrigendum_from corrigendum_kind
    nomenclatural_type_type nomenclatural_type_id
    proposed_in_id corrigendum_in_id assigned_in_id
    parent_id correct_name_id basonym_id redirect_id genome_strain
    ncbi_taxonomy lpsn_url gtdb_accession algaebase_species algaebase_taxonomy
    wikidata_item wikispecies_entry
  ].concat(Name::ETYMOLOGY_COLUMNS).freeze
  PUBLICATION_NAME_KEYS = %w[emends not_valid_proposal].freeze
  # Only these rich texts of the name appear in the public history.
  RICH_TEXT_NAMES = %w[description etymology_text].freeze
  PLACEMENT_KEYS = %w[parent_id incertae_sedis publication_id preferred].freeze
  PARATYPE_KEYS = %w[nomenclatural_type_type nomenclatural_type_id publication_id].freeze
  LINK_KEYS = {
    'PublicationName' => PUBLICATION_NAME_KEYS, 'Placement' => PLACEMENT_KEYS,
    'NameParatype' => PARATYPE_KEYS
  }.freeze

  # names is a Name or a relation of names, such as a register list's.
  def initialize(names)
    @names = names
  end

  # Versions with displayable changes, filtered and paginated in the database.
  # With since (a time), only versions recorded at or after it are listed.
  # Versions are listed newest first. With by_name, they are first grouped by
  # name in the order of a register list's names, newest first within each.
  def versions(page:, since: nil, by_name: false)
    scope = Version.where(owner: @names).where(displayable_condition)
    scope = scope.where(created_at: since..) if since
    scope = order_by_name(scope) if by_name
    scope.includes(:user, :owner)
         .order(created_at: :desc, id: :desc)
         .paginate(page: page, per_page: 25)
  end

  def changes_for(version)
    case version.record_type
    when 'Name'
      name_changes_for(version)
    when 'PublicationName'
      publication_changes_for(version)
    when 'Placement'
      placement_changes_for(version)
    when 'NameParatype'
      paratype_changes_for(version)
    when 'ActionText::RichText'
      rich_text_changes_for(version)
    else
      raise ArgumentError, "Unsupported public history record type: #{version.record_type}"
    end
  end

  private

  # SQL matching exactly the versions for which changes_for is not empty; the
  # model tests check that both agree. Grouping etymologies and polymorphic
  # references does not matter here: a group changes if any member does.
  def displayable_condition
    Version.sanitize_sql_array([<<~SQL.squish, NAME_KEYS, RICH_TEXT_NAMES, LINK_KEYS.keys])
      (versions.record_type = 'Name' AND versions.operation = 'update' AND #{changed_sql}) OR
      (versions.record_type = 'ActionText::RichText' AND #{changed_sql('body')} AND
        COALESCE(versions.changeset->'name'->>0, versions.changeset->'name'->>1) IN (?)) OR
      (versions.record_type IN (?) AND (versions.operation <> 'update' OR #{link_changed_sql}))
    SQL
  end

  # Whether any of the keys bound to its placeholder has different recorded
  # before and after values, or the single key given.
  def changed_sql(key = nil)
    key_sql = key ? Version.connection.quote(key) : 'k'
    pair_changed = "(versions.changeset->#{key_sql}->0) IS DISTINCT FROM (versions.changeset->#{key_sql}->1)"
    return pair_changed if key

    "EXISTS (SELECT 1 FROM unnest(ARRAY[?]::text[]) AS k WHERE #{pair_changed})"
  end

  def link_changed_sql
    LINK_KEYS.map do |type, keys|
      Version.sanitize_sql_array(
        ["(versions.record_type = ? AND #{changed_sql})", type, keys]
      )
    end.join(' OR ')
  end

  # The order of RegistersController#show: name_order, then newest name first.
  def order_by_name(scope)
    scope.joins('INNER JOIN names ON names.id = versions.owner_id')
         .order(Name.arel_table[:name_order].asc, Name.arel_table[:created_at].desc)
  end

  # Group etymology and polymorphic reference attributes before removing
  # unchanged companions, so each side retains the context needed to render it.
  def name_changes_for(version)
    return {} unless version.operation == 'update'

    changes = polymorphic_references(Name, version.changeset.slice(*NAME_KEYS))
    etymology = changes.extract!(*Name::ETYMOLOGY_COLUMNS)
    if etymology.any?
      changes['etymology'] = etymology_snapshots(etymology, changes['name'])
    end
    # versioned_together records unchanged companion values too.
    changes.reject! { |_, values| values.first == values.last }
    changes
  end

  # A rich text version is shown as a change of the name's attribute it holds,
  # which every rich text version records:
  #   { 'description' => [nil, '<div>A gut bacterium</div>'] }
  def rich_text_changes_for(version)
    body = version.changeset['body']
    attribute = version.changeset['name'].compact.first
    return {} unless body && body.first != body.last && RICH_TEXT_NAMES.include?(attribute)

    { attribute => body }
  end

  def publication_changes_for(version)
    link_record_changes(version, PUBLICATION_NAME_KEYS)
  end

  def placement_changes_for(version)
    link_record_changes(version, PLACEMENT_KEYS)
  end

  def paratype_changes_for(version)
    link_record_changes(version, PARATYPE_KEYS)
  end

  # Creating and deleting a link are shown only as a change of 'linked':
  #   { 'linked' => [false, true] }
  # Updates show the changed attributes, omitting always versioned ones that
  # did not change:
  #   { 'emends' => [true, false] }
  def link_record_changes(version, keys)
    case version.operation
    when 'create' then { 'linked' => [false, true] }
    when 'delete' then { 'linked' => [true, false] }
    else
      model = version.record_type.constantize
      polymorphic_references(model, version.changeset.slice(*keys))
        .reject { |_, values| values.first == values.last }
    end
  end

  # Replace each polymorphic association's type and ID columns with a single
  # entry under the association's name, pairing the type and ID on each side:
  #   { 'nomenclatural_type' => [['Strain', 1], ['Genome', 2]] }
  def polymorphic_references(model, changes)
    model.reflect_on_all_associations(:belongs_to).select(&:polymorphic?).each do |association|
      reference = changes.extract!(association.foreign_type, association.foreign_key)
      next if reference.empty?

      types = reference.fetch(association.foreign_type, [nil, nil])
      ids = reference.fetch(association.foreign_key, [nil, nil])
      changes[association.name.to_s] = types.zip(ids)
    end
    changes
  end

  # Include the name because full_etymology derives the :xx particle from its
  # last word.
  def etymology_snapshots(etymology, names)
    before_name, after_name = names
    before_attributes = etymology.transform_values(&:first)
    after_attributes = etymology.transform_values(&:last)

    [
      before_attributes.merge('name' => before_name),
      after_attributes.merge('name' => after_name)
    ]
  end
end

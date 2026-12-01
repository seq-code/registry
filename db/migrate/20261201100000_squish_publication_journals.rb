# frozen_string_literal: true

# Collapses whitespace runs (including line breaks) in existing journal names,
# mirroring the before_validation normalization now done in Publication.
class SquishPublicationJournals < ActiveRecord::Migration[6.1]
  def up
    execute <<~SQL.squish
      UPDATE publications
      SET journal = btrim(regexp_replace(journal, '\\s+', ' ', 'g'))
      WHERE journal <> btrim(regexp_replace(journal, '\\s+', ' ', 'g'))
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end

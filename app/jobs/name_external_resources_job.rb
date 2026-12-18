class NameExternalResourcesJob < ApplicationJob
  queue_as :default

  # All external requests run first, outside of any transaction, so a slow or
  # hung service can never keep a database transaction (and its row locks)
  # open. Only the final save runs in a (short) transaction.
  def perform(*names)
    names.each do |name|
      name.make_external_requests = true
      name.external_homonyms
      name.gbif_homonyms

      saved = Name.transaction do
        name.queued_external = nil
        name.save(touch: false)
      end

      # Don't leave the name flagged as queued if it can't be saved (e.g., it
      # doesn't pass validations), as the cached responses used to do
      name.update_column(:queued_external, nil) unless saved
    ensure
      name.make_external_requests = false
    end
  end
end

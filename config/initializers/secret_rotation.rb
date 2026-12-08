# frozen_string_literal: true

# Support for changing secret_key_base without losing data.
#
# While an old secret is configured (credentials `secret_key_base_old`, or the
# OLD_SECRET_KEY_BASE environment variable), values signed or encrypted with it
# are still accepted:
#   - signed global IDs (ActionText attachment sgids in rich text and history)
#   - Wikispecies OAuth tokens (see WikispeciesCredential.encryptor)
# Everything new is signed/encrypted with the current secret_key_base.
#
# `rake secrets:reseal` then rewrites the stored values with the new secret.
# After it reports no remaining old values, remove `secret_key_base_old`.
module SecretRotation
  module_function

  def old_secret_key_base
    ENV['OLD_SECRET_KEY_BASE'].presence ||
      Rails.application.credentials.secret_key_base_old.presence
  end

  def active?
    old_secret_key_base.present? &&
      old_secret_key_base != Rails.application.secret_key_base
  end

  # Mirrors Rails.application.key_generator (Rails 6.1), for the old secret
  def old_key_generator
    @old_key_generator ||= ActiveSupport::CachingKeyGenerator.new(
      ActiveSupport::KeyGenerator.new(old_secret_key_base, iterations: 1000)
    )
  end
end

Rails.application.config.after_initialize do
  next unless SecretRotation.active?

  # GlobalID's railtie builds SignedGlobalID.verifier from the app key
  # generator under the 'signed_global_ids' salt; accept the old key as well.
  # A rotation builds a verifier of the same class with the same options.
  if SignedGlobalID.verifier
    SignedGlobalID.verifier.rotate(
      SecretRotation.old_key_generator.generate_key('signed_global_ids')
    )
  end

  Rails.logger.info('[secret_rotation] Accepting values from the old secret_key_base')
end

# frozen_string_literal: true

# Re-sign / re-encrypt stored values that depend on secret_key_base, after it
# changed. Requires the old secret (see config/initializers/secret_rotation.rb).
#
#   DRY_RUN=1 bin/rails secrets:reseal   # report only, writes nothing
#   bin/rails secrets:reseal             # rewrite, in one transaction
#
# Safe to run repeatedly: values already under the new secret are unchanged.
namespace :secrets do
  desc 'Re-sign/re-encrypt data tied to the old secret_key_base'
  task reseal: :environment do
    abort('No old secret configured (secret_key_base_old / OLD_SECRET_KEY_BASE)') unless SecretRotation.active?

    dry   = ENV['DRY_RUN'].present?
    stats = Hash.new(0)
    sgid_re = /(sgid=\\?")([^"\\]+)(\\?")/
    purpose = ActionText::Attachable::LOCATOR_NAME

    # Verifier that only knows the NEW secret, to tell old from new values
    new_only = SignedGlobalID.verifier.class.new(
      Rails.application.key_generator.generate_key('signed_global_ids')
    )

    reseal_sgids = lambda do |text|
      text.gsub(sgid_re) do
        pre, sgid, post = Regexp.last_match.captures
        stats[:sgid_total] += 1
        if SignedGlobalID.parse(sgid, for: purpose, verifier: new_only)
          stats[:sgid_already_new] += 1
          next "#{pre}#{sgid}#{post}"
        end
        gid = SignedGlobalID.parse(sgid, for: purpose) # accepts the old key
        if gid.nil?
          stats[:sgid_unverifiable] += 1 # neither key: leave untouched
          next "#{pre}#{sgid}#{post}"
        end
        fresh = SignedGlobalID.new(gid.uri, for: purpose, expires_in: nil).to_s
        stats[:sgid_resigned] += 1
        "#{pre}#{fresh}#{post}"
      end
    end

    ActiveRecord::Base.transaction do
      # 1. ActionText bodies (attachments embedded in rich text)
      ActionText::RichText.where("body LIKE '%sgid=%'").find_each do |rt|
        raw = rt.read_attribute_before_type_cast('body')
        new_raw = reseal_sgids.call(raw)
        next if new_raw == raw

        stats[:rich_texts_changed] += 1
        ActionText::RichText.where(id: rt.id).update_all(['body = ?', new_raw]) unless dry
      end

      # 2. Version history (stores rich text HTML in the changeset)
      Version.where("changeset::text LIKE '%sgid=%'").find_each do |v|
        raw = v.read_attribute_before_type_cast('changeset')
        raw = raw.to_json unless raw.is_a?(String)
        new_raw = reseal_sgids.call(raw)
        next if new_raw == raw

        JSON.parse(new_raw) # never write invalid JSON
        stats[:versions_changed] += 1
        Version.where(id: v.id).update_all(['changeset = CAST(? AS jsonb)', new_raw]) unless dry
      end

      # 3. Wikispecies OAuth tokens (encrypted with a key from secret_key_base)
      WikispeciesCredential.find_each do |c|
        stats[:wikispecies_total] += 1
        access  = c.access_token  # decrypts with the new or the old key
        refresh = c.refresh_token
        c.access_token  = access  # re-encrypts with the new key
        c.refresh_token = refresh
        stats[:wikispecies_resealed] += 1
        unless dry
          c.update_columns(
            encrypted_access_token: c.encrypted_access_token,
            encrypted_refresh_token: c.encrypted_refresh_token
          )
        end
      rescue ActiveSupport::MessageEncryptor::InvalidMessage
        stats[:wikispecies_unreadable] += 1
      end

      # Refuse to commit if the old key could not read anything it should
      if stats[:sgid_total].positive? && stats[:sgid_resigned].zero? &&
         stats[:sgid_already_new].zero?
        raise ActiveRecord::Rollback, 'no sgid verified with either key: check the old secret'
      end
    end

    puts(dry ? 'DRY RUN (nothing written)' : 'Written')
    stats.sort.each { |k, v| puts(format('  %-24s %d', k, v)) }
    if stats[:sgid_unverifiable].positive? || stats[:wikispecies_unreadable].positive?
      puts('  WARNING: some values verify with neither key (left untouched)')
    end
  end
end

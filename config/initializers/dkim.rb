# DKIM global configuration
#
# Selector and key path can be set from the environment, so the key can be
# rotated by publishing a new selector before switching to it:
#   DKIM_SELECTOR          (default: mail)
#   DKIM_PRIVATE_KEY_PATH  (default: ../dkim_private.pem, next to the app)
if Rails.env.production?
  Dkim::domain      = ENV.fetch('DKIM_DOMAIN', 'seqco.de')
  Dkim::selector    = ENV.fetch('DKIM_SELECTOR', 'mail')
  pem_key = ENV['DKIM_PRIVATE_KEY_PATH'].presence ||
            File.join(Rails.root, '..', 'dkim_private.pem')
  Dkim::private_key = File.read(pem_key)

  # This will sign all ActionMailer deliveries
  ActionMailer::Base.register_interceptor(Dkim::Interceptor)
end

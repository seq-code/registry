module HasExternalResources
  ##
  # Is the currently loaded name queued for +NameExternalResourcesJob+ and has
  # it been queued for less than a day?
  def queued_for_external_resources
    queued_external && queued_external > 1.day.ago
  end

  ##
  # Queue name for +NameExternalResourcesJob+, possibly forcing queue even if
  # it was recently submitted (+force+). If +sync+ is +true+, the job is
  # executed immediately (in-process) instead of enqueued for later, since
  # this application has no persistent job backend: an enqueued job only
  # runs if this same process happens to still be alive when it's picked up,
  # and is otherwise silently lost (e.g. across a deploy).
  # TODO: This should be revisited when Rails is upgraded to 7.1, which will
  # support ActiveJob with a persistent backend.
  def queue_for_external_resources(force = false, sync: false)
    return if Rails.configuration.bypass_external_apis
    return if !force && queued_for_external_resources

    ephemeral_report << (
      sync ? 'Requesting external resources' : 'Queued for external resource call'
    )
    queued = update_column(:queued_external, DateTime.now)
    sync ? external_resources_job.perform_now(self) : external_resources_job.perform_later(self)
    queued
  end

  ##
  # Forget about interrupted updates
  def force_reset_external_resources
    update_column(:queued_external, nil)
  end

  # Identifies the Registry in external requests, as required by some services
  # (e.g., Wikimedia, which throttles generic user agents more aggressively)
  EXTERNAL_USER_AGENT =
    'SeqCodeRegistry/1.0 (https://registry.seqco.de; seqcode@bio.aau.dk)'

  ##
  # Time limits (in seconds) for external requests, configurable via ENV:
  # - EXTERNAL_HTTP_OPEN_TIMEOUT: to open the connection (default 3)
  # - EXTERNAL_HTTP_READ_TIMEOUT: for each read from the socket (default 8)
  # - EXTERNAL_HTTP_WRITE_TIMEOUT: for each write to the socket (default 8)
  # - EXTERNAL_HTTP_DEADLINE: for the whole request, including DNS lookup
  #   and slow-but-steady responses that never trip the read timeout
  #   (default 15)
  def self.external_http_timeouts
    {
      open_timeout: ENV.fetch('EXTERNAL_HTTP_OPEN_TIMEOUT', 3).to_f,
      read_timeout: ENV.fetch('EXTERNAL_HTTP_READ_TIMEOUT', 8).to_f,
      write_timeout: ENV.fetch('EXTERNAL_HTTP_WRITE_TIMEOUT', 8).to_f,
      deadline: ENV.fetch('EXTERNAL_HTTP_DEADLINE', 15).to_f
    }
  end

  ##
  # Open an HTTP session to the host of +uri+ (a String or URI) and yield it,
  # like +Net::HTTP.start+, but within the time limits of
  # +external_http_timeouts+: the session uses the open, read and write
  # timeouts, and the whole call raises a +Timeout::Error+ once it runs past
  # the deadline (as do the open, read and write timeouts, which are
  # subclasses of it). Use it for every outbound request, so a slow service
  # can never hold a Puma thread indefinitely. Errors are not handled here
  def self.http_start(uri, &block)
    require 'uri'
    require 'net/http'

    url = URI(uri)
    within_deadline(url) do
      Net::HTTP.start(
        url.host, url.port, use_ssl: url.scheme == 'https',
        **connection_timeouts, &block
      )
    end
  end

  ##
  # Errors raised when an external service can't be reached, doesn't answer
  # within the limits of +external_http_timeouts+ (Timeout::Error and its
  # Net:: subclasses), or breaks the connection, through Net::HTTP, HTTParty
  # or Faraday (Serrano). To be rescued by callers that must recover from
  # them, as in <tt>rescue *HasExternalResources.network_errors</tt>
  def self.network_errors
    require 'timeout'
    require 'net/http'
    require 'openssl'

    [
      Timeout::Error, SocketError, SystemCallError, IOError,
      OpenSSL::SSL::SSLError, Net::ProtocolError, Net::HTTPBadResponse,
      (Faraday::Error if defined?(Faraday::Error))
    ].compact
  end

  ##
  # The open, read and write timeouts of +external_http_timeouts+, as taken
  # by +Net::HTTP.start+, HTTParty, and Faraday's request options (Serrano).
  # Pass +overrides+ only for services known to need other limits, outside
  # of web requests (e.g., +read_timeout: 65+)
  def self.connection_timeouts(**overrides)
    external_http_timeouts
      .slice(:open_timeout, :read_timeout, :write_timeout)
      .merge(overrides)
  end

  ##
  # Run the block, an external request to +uri+ made through a client that
  # already applies +connection_timeouts+, raising a +Timeout::Error+ once it
  # runs past the +deadline+ (in seconds; by default, the one of
  # +external_http_timeouts+). Warns if a DB transaction is open. Errors are
  # not handled here
  def self.within_deadline(uri, deadline: nil)
    require 'timeout'

    if !Rails.env.test? && transaction_open?
      # A slow service would keep the transaction (and its locks) open
      Rails.logger.warn("External Request #{uri} made inside a DB transaction")
    end
    Timeout.timeout(deadline || external_http_timeouts[:deadline]) { yield }
  end

  ##
  # Does the current thread have a DB transaction open? Only looks at the
  # connection the thread already holds, if any: it never checks one out
  # from the pool (which could wait for one, or fail if the database is
  # unavailable), and never raises
  def self.transaction_open?
    pool = ActiveRecord::Base.connection_pool
    # The connection in Rails 6.1, +true+ or +false+ from Rails 7.2
    conn = pool.active_connection?
    conn = pool.active_connection if conn == true
    conn ? conn.transaction_open? : false
  rescue StandardError
    false
  end

  ##
  # Send a GET request to +uri+ identified with +EXTERNAL_USER_AGENT+ (plus
  # any other +headers+) through +http_start+, and return the response.
  # Errors are not handled here
  def self.http_get(uri, headers = {})
    url = URI(uri)
    http_start(url) do |http|
      http.request(
        Net::HTTP::Get.new(
          url, { 'User-Agent' => EXTERNAL_USER_AGENT }.merge(headers)
        )
      )
    end
  end

  ##
  # Generate a request to the external +uri+, and return the response, or
  # +nil+ if the request couldn't be completed (fails silently), including
  # when it runs over the time limits in +external_http_timeouts+
  def external_response(uri)
    return if Rails.configuration.bypass_external_apis

    ephemeral_report << "Request: #{uri}"
    res = HasExternalResources.http_get(uri)
    unless res.is_a?(Net::HTTPSuccess)
      msg = "External Request #{uri} returned #{res}"
      Rails.logger.error(msg)
      ephemeral_report.error(msg)
    end
    res
  rescue StandardError => e
    Rails.logger.warn("External Request #{uri} failed: #{e.class}: #{e.message}")
    nil
  end

  ##
  # Generate a request to the external +uri+, and return the reponse body
  # if successful or +nil+ otherwise (fails silently). If the return code
  # is 204 (empty contents), returns +empty+
  def external_request(uri, empty = nil)
    res = external_response(uri)
    return nil unless res.is_a?(Net::HTTPSuccess)

    res.is_a?(Net::HTTPNoContent) ? empty :
      res.body ? normalize_encoding(res.body) : nil
  rescue
    nil
  end

  def normalize_encoding(body)
    # Test encodings
    body.force_encoding('utf-8')
    %w[iso8859-1 windows-1252 us-ascii ascii-8bit].each do |enc|
      break if body.valid_encoding?
      recode = body.force_encoding(enc).encode('utf-8')
      body = recode if recode.valid_encoding?
    end

    # If nothing works, replace offending characters with '?'
    unless body.valid_encoding?
      body = body.encode(
        'utf-8', invalid: :replace, undef: :replace, replace: '?'
      )
    end

    body
  end

  def ephemeral_report
    @ephemeral_report ||= EphemeralReport.new(self)
  end
end

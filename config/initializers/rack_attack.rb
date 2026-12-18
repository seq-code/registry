class Rack::Attack
  throttle('req/ip', limit: 20, period: 1.minute) do |req|
    req.ip if req.path == '/publications'
  end

  # Dictionary lookups proxied to Perseus (see DictionaryController)
  throttle('dictionary/ip', limit: 60, period: 1.minute) do |req|
    req.ip if req.path.start_with?('/dictionary/')
  end

  # Pages that can be rendered as PDF (wkhtmltopdf): names#show, and
  # registers#list and registers#table
  PDF_RENDER_PATHS = %r{\A/(names/[^/]+|registers/[^/]+/(list|table))\z}.freeze

  # Does +req+ ask for a page to be rendered as PDF? Rails takes the format
  # from the path extension, the +format+ parameter, or the Accept header.
  # Stored files (e.g., ActiveStorage downloads) are not rendered
  def self.pdf_render?(req)
    path = req.path.delete_suffix('.pdf')
    return false unless path.match?(PDF_RENDER_PATHS)

    req.path.end_with?('.pdf') ||
      req.GET['format'] == 'pdf' ||
      req.get_header('HTTP_ACCEPT').to_s.include?('application/pdf')
  rescue Rack::Utils::ParameterTypeError, Rack::Utils::InvalidParameterError
    false # Unparseable query, rejected by Rails before rendering anything
  end

  # PDF renders (wkhtmltopdf) are slow and keep a Puma thread busy, so limit
  # them per client; throttled requests get a 429 (Too Many Requests)
  throttle('pdf/ip', limit: 10, period: 1.minute) do |req|
    req.ip if pdf_render?(req)
  end
end

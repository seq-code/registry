class Rack::Attack
  throttle('req/ip', limit: 20, period: 1.minute) do |req|
    req.ip if req.path == '/publications'
  end

  # Dictionary lookups proxied to Perseus (see DictionaryController)
  throttle('dictionary/ip', limit: 60, period: 1.minute) do |req|
    req.ip if req.path.start_with?('/dictionary/')
  end

  # PDF renders (wkhtmltopdf) are slow and keep a Puma thread busy, so limit
  # them per client; throttled requests get a 429 (Too Many Requests)
  throttle('pdf/ip', limit: 10, period: 1.minute) do |req|
    req.ip if req.path.end_with?('.pdf')
  end
end

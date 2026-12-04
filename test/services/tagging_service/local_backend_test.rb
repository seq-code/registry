require 'test_helper'
require 'minitest/mock'

class TaggingService::LocalBackendTest < ActiveSupport::TestCase
  def fake_http(body, requests, code: '200', raises: nil)
    klass = code == '200' ? Net::HTTPOK : Net::HTTPInternalServerError
    response = klass.new('1.1', code, '').tap do |res|
      res.instance_variable_set(:@read, true)
      res.instance_variable_set(:@body, JSON.generate(body))
    end
    Object.new.tap do |http|
      http.define_singleton_method(:use_ssl=) { |_| }
      http.define_singleton_method(:open_timeout=) { |_| }
      http.define_singleton_method(:read_timeout=) { |_| }
      http.define_singleton_method(:request) do |req|
        requests << req
        raise raises if raises

        response
      end
    end
  end

  def propose_with(
    body, name = names(:bacillus), code: '200', raises: nil,
    backend: TaggingService::LocalBackend.new
  )
    name.etymology_xx_description = 'a small rod'
    requests = []
    result = nil
    http = fake_http(body, requests, code: code, raises: raises)
    Net::HTTP.stub(:new, http) do
      result = backend.propose(name)
    end
    [result, requests]
  end

  def chat_body(json, finish_reason: 'stop', usage: nil)
    { 'choices' => [{ 'finish_reason' => finish_reason,
                      'message' => { 'role' => 'assistant',
                                     'content' => JSON.generate(json) } }],
      'usage' => usage }.compact
  end

  test 'propose sends the shared prompt to the local endpoint' do
    _, requests = propose_with(chat_body({ 'tags' => [] }))
    req = requests.first
    body = JSON.parse(req.body)

    assert_equal('/v1/chat/completions', req.path)
    assert_equal(%w[system user], body['messages'].map { |m| m['role'] })
    assert_equal(
      TaggingService::LocalBackend.new.system_prompt,
      body.dig('messages', 0, 'content')
    )
    assert_match(/^Name: Bacillus$/, body.dig('messages', 1, 'content'))
  end

  test 'propose ignores bypass_external_apis' do
    assert(Rails.configuration.bypass_external_apis)
    result, = propose_with(chat_body({ 'tags' => [] }))
    assert_equal([], result)
  end

  test 'propose requests structured output constrained to known slugs' do
    _, requests = propose_with(chat_body({ 'tags' => [] }))

    format = JSON.parse(requests.first.body)['response_format']
    assert_equal('json_schema', format['type'])
    slugs = format.dig(
      'json_schema', 'schema', 'properties', 'tags', 'items', 'properties',
      'slug', 'enum'
    )
    assert_equal(Tag.order(:slug).pluck(:slug), slugs)
  end

  test 'propose returns proposals from the structured response' do
    result, = propose_with(
      chat_body({ 'tags' => [
        { 'slug' => 'eponym', 'confidence' => 'high' },
        { 'slug' => 'not-a-tag', 'confidence' => 'low' }
      ] })
    )
    assert_equal([{ 'slug' => 'eponym', 'confidence' => 'high' }], result)
  end

  test 'propose raises on truncated output' do
    error = assert_raises(TaggingService::Error) do
      propose_with(chat_body({ 'tags' => [] }, finish_reason: 'length'))
    end
    assert_match('truncated', error.message)
  end

  test 'propose raises on server errors' do
    error = assert_raises(TaggingService::Error) do
      propose_with({ 'error' => 'boom' }, code: '500')
    end
    assert_match('Local model error 500', error.message)
  end

  test 'propose raises on responses of unexpected shape' do
    [[], { 'tags' => 'eponym' }, 'eponym'].each do |json|
      error = assert_raises(TaggingService::Error) do
        propose_with(chat_body(json))
      end
      assert_match('Unexpected model response', error.message)
    end

    error = assert_raises(TaggingService::Error) { propose_with([]) }
    assert_match('no choices', error.message)
  end

  test 'propose ignores tag entries that are not objects' do
    result, = propose_with(
      chat_body({ 'tags' => ['eponym', { 'slug' => 'eponym',
                                         'confidence' => 'high' }] })
    )
    assert_equal([{ 'slug' => 'eponym', 'confidence' => 'high' }], result)
  end

  test 'propose sends max_tokens from local_max_tokens, or the default' do
    _, requests = propose_with(chat_body({ 'tags' => [] }))
    assert_equal(
      TaggingService::LocalBackend::DEFAULT_MAX_TOKENS,
      JSON.parse(requests.first.body)['max_tokens']
    )

    backend = TaggingService::LocalBackend.new
    settings = ->(key) { key == :local_max_tokens ? '4096' : nil }
    backend.stub(:setting, settings) do
      _, requests = propose_with(chat_body({ 'tags' => [] }), backend: backend)
    end
    assert_equal(4096, JSON.parse(requests.first.body)['max_tokens'])
  end

  test 'propose rejects invalid numeric settings before any request' do
    name = names(:bacillus)
    name.etymology_xx_description = 'a small rod'
    {
      local_timeout: [0, '-5', 'abc', '1.5'],
      local_max_tokens: [0, 'lots'],
      local_temperature: [-0.1, 'warm']
    }.each do |key, values|
      values.each do |value|
        backend = TaggingService::LocalBackend.new
        settings = ->(k) { value if k == key }
        error = backend.stub(:setting, settings) do
          Net::HTTP.stub(:new, ->(*) { flunk("Request with #{key}") }) do
            assert_raises(TaggingService::Error) { backend.propose(name) }
          end
        end
        assert_match("Invalid #{key}: #{value.inspect}", error.message)
      end
    end
  end

  test 'propose accepts numeric settings given as strings or numbers' do
    backend = TaggingService::LocalBackend.new
    values = {
      local_timeout: '60', local_max_tokens: 2048, local_temperature: '0'
    }
    requests = nil
    backend.stub(:setting, ->(key) { values[key] }) do
      _, requests = propose_with(chat_body({ 'tags' => [] }), backend: backend)
    end
    body = JSON.parse(requests.first.body)
    assert_equal(2048, body['max_tokens'])
    assert_equal(0.0, body['temperature'])
  end

  test 'model_label raises on invalid settings without any request' do
    backend = TaggingService::LocalBackend.new
    backend.stub(:setting, ->(key) { 0 if key == :local_max_tokens }) do
      TaggingService::LocalBackend.stub(:new, backend) do
        Net::HTTP.stub(:new, ->(*) { flunk('Unexpected request') }) do
          error = assert_raises(TaggingService::Error) do
            TaggingService::LocalBackend.model_label
          end
          assert_match('Invalid local_max_tokens', error.message)
        end
      end
    end
  end

  test 'propose sends temperature from local_temperature, or the default' do
    _, requests = propose_with(chat_body({ 'tags' => [] }))
    assert_equal(0.0, JSON.parse(requests.first.body)['temperature'])

    backend = TaggingService::LocalBackend.new
    settings = ->(key) { key == :local_temperature ? 0.7 : nil }
    backend.stub(:setting, settings) do
      _, requests = propose_with(chat_body({ 'tags' => [] }), backend: backend)
    end
    assert_equal(0.7, JSON.parse(requests.first.body)['temperature'])
  end

  test 'propose maps connection and SSL errors to TaggingService::Error' do
    [Errno::ECONNREFUSED, OpenSSL::SSL::SSLError].each do |klass|
      error = assert_raises(TaggingService::Error) do
        propose_with(chat_body({ 'tags' => [] }), raises: klass)
      end
      assert_match('Local model connection error', error.message)
    end
  end

  test 'propose maps timeouts and protocol errors to TaggingService::Error' do
    {
      Net::OpenTimeout => 'Local model timeout',
      Net::WriteTimeout => 'Local model timeout',
      Net::HTTPBadResponse => 'Local model protocol error'
    }.each do |klass, message|
      error = assert_raises(TaggingService::Error) do
        propose_with(chat_body({ 'tags' => [] }), raises: klass)
      end
      assert_match(message, error.message)
    end
  end

  test 'propose rejects an invalid local_url before any request' do
    name = names(:bacillus)
    name.etymology_xx_description = 'a small rod'
    ['127.0.0.1:8080', 'localhost:8080', 'ftp://host', 'http://'].each do |url|
      backend = TaggingService::LocalBackend.new
      error = backend.stub(:setting, ->(key) { url if key == :local_url }) do
        Net::HTTP.stub(:new, ->(*) { flunk("Connection opened for #{url}") }) do
          assert_raises(TaggingService::Error) { backend.propose(name) }
        end
      end
      assert_match("Invalid local_url: #{url}", error.message)
    end
  end

  test 'propose keeps the path prefix of local_url' do
    backend = TaggingService::LocalBackend.new
    settings = ->(key) { key == :local_url ? 'http://gpu:8080/llama' : nil }
    requests = nil
    backend.stub(:setting, settings) do
      _, requests = propose_with(chat_body({ 'tags' => [] }), backend: backend)
    end
    assert_equal('/llama/v1/chat/completions', requests.first.path)
  end

  test 'propose uses the default URL without a path prefix' do
    _, requests = propose_with(chat_body({ 'tags' => [] }))
    assert_equal('/v1/chat/completions', requests.first.path)
  end

  test 'propose totals the token usage, separating cached prompt tokens' do
    TaggingService.reset_usage
    usage = {
      'prompt_tokens' => 2030, 'completion_tokens' => 50,
      'prompt_tokens_details' => { 'cached_tokens' => 2000 }
    }
    2.times { propose_with(chat_body({ 'tags' => [] }, usage: usage)) }

    assert_equal(
      { 'requests' => 2, 'input_tokens' => 60,
        'cache_creation_input_tokens' => 0,
        'cache_read_input_tokens' => 4000, 'output_tokens' => 100 },
      TaggingService.usage
    )
  end

  test 'model_label reports the served model' do
    requests = []
    body = { 'data' => [{ 'id' => 'olmo-3-7b-instruct-q8_0.gguf' }] }
    Net::HTTP.stub(:new, fake_http(body, requests)) do
      assert_equal(
        'olmo-3-7b-instruct-q8_0.gguf',
        TaggingService::LocalBackend.model_label
      )
    end
    assert_equal('/v1/models', requests.first.path)
  end

  test 'model_label keeps only the file name of a model path' do
    body = { 'data' => [{ 'id' => '/srv/models/olmo-3-7b-q8_0.gguf' }] }
    Net::HTTP.stub(:new, fake_http(body, [])) do
      assert_equal(
        'olmo-3-7b-q8_0.gguf', TaggingService::LocalBackend.model_label
      )
    end
  end

  test 'model_label is unknown if the server reports no model' do
    [{ 'data' => [] }, { 'data' => [{}] }, []].each do |body|
      Net::HTTP.stub(:new, fake_http(body, [])) do
        assert_equal('unknown', TaggingService::LocalBackend.model_label)
      end
    end
  end

  test 'model_label raises if the server is unreachable or fails' do
    Net::HTTP.stub(:new, ->(*) { raise Errno::ECONNREFUSED }) do
      error = assert_raises(TaggingService::Error) do
        TaggingService::LocalBackend.model_label
      end
      assert_match('Local model connection error', error.message)
    end

    Net::HTTP.stub(:new, fake_http({ 'error' => 'boom' }, [], code: '500')) do
      error = assert_raises(TaggingService::Error) do
        TaggingService::LocalBackend.model_label
      end
      assert_match('Local model error 500', error.message)
    end
  end

  test 'requests carry the API key if configured' do
    backend = TaggingService::LocalBackend.new
    settings = ->(key) { key == :local_api_key ? 'secret' : nil }
    requests = []
    backend.stub(:setting, settings) do
      _, requests = propose_with(chat_body({ 'tags' => [] }), backend: backend)
      Net::HTTP.stub(:new, fake_http({ 'data' => [] }, requests)) do
        backend.server_model
      end
    end
    assert_equal(2, requests.size)
    requests.each { |req| assert_equal('Bearer secret', req['Authorization']) }

    _, requests = propose_with(chat_body({ 'tags' => [] }))
    assert_nil(requests.first['Authorization'])
  end

  # Fake HTTP client answering successive requests with +bodies+ in order
  def sequenced_http(bodies, requests)
    queue = bodies.dup
    Object.new.tap do |http|
      http.define_singleton_method(:use_ssl=) { |_| }
      http.define_singleton_method(:open_timeout=) { |_| }
      http.define_singleton_method(:read_timeout=) { |_| }
      http.define_singleton_method(:request) do |req|
        requests << req
        Net::HTTPOK.new('1.1', '200', '').tap do |res|
          res.instance_variable_set(:@read, true)
          res.instance_variable_set(:@body, JSON.generate(queue.shift))
        end
      end
    end
  end

  def propose_with_passes(bodies, name, passes)
    backend = TaggingService::LocalBackend.new
    requests = []
    result = nil
    settings = ->(key) { passes.include?(key) || nil }
    backend.stub(:setting, settings) do
      Net::HTTP.stub(:new, sequenced_http(bodies, requests)) do
        result = backend.propose(name)
      end
    end
    [result, requests]
  end

  def tag(slug, confidence = 'high', basis = 'rod')
    { 'slug' => slug, 'confidence' => confidence, 'basis' => basis }
  end

  test 'the review pass continues the conversation and adds new tags only' do
    name = names(:bacillus)
    name.etymology_xx_description = 'a small rod'
    result, requests = propose_with_passes(
      [chat_body({ 'tags' => [tag('geographic')] }),
       chat_body({ 'tags' => [tag('geographic'), tag('toponym', 'low')] })],
      name, [:local_review_pass]
    )

    assert_equal(2, requests.size)
    roles = JSON.parse(requests.last.body)['messages'].map { |m| m['role'] }
    assert_equal(%w[system user assistant user], roles)
    assert_equal(%w[geographic toponym], result.map { |p| p['slug'] })
    assert_equal('review', result.last['pass'])
    assert_nil(result.first['pass'])
  end

  test 'the gender pass asks when the only gender comes from the genus' do
    Tag.create!(name: 'neuter', slug: 'neuter', color: '#000000')
    name = names(:escherichia_coli)
    name.etymology_xx_grammar = 'gen. n.'
    name.etymology_xx_description = 'of the colon'
    result, requests = propose_with_passes(
      [chat_body({ 'tags' => [tag('masculine', 'high', 'Escherichia')] }),
       chat_body({ 'tags' => [tag('neuter', 'medium', 'colon, -i, n.')] })],
      name, [:local_gender_pass]
    )

    assert_equal(2, requests.size)
    question = JSON.parse(requests.last.body)['messages'].last['content']
    assert_match(/genitive.*never the gender of the genus/m, question)
    assert_equal(%w[masculine neuter], result.map { |p| p['slug'] })
    assert_equal('gender', result.last['pass'])
  end

  test 'the gender pass is skipped when a usable gender was proposed' do
    Tag.create!(name: 'neuter', slug: 'neuter', color: '#000000')
    name = names(:escherichia_coli)
    name.etymology_xx_grammar = 'gen. n.'
    name.etymology_xx_description = 'of the colon'
    _, requests = propose_with_passes(
      [chat_body({ 'tags' => [tag('neuter', 'medium', 'colon, -i, n.')] })],
      name, [:local_gender_pass]
    )

    assert_equal(1, requests.size)
  end

  test 'no passes run unless enabled' do
    name = names(:bacillus)
    name.etymology_xx_description = 'a small rod'
    _, requests = propose_with_passes(
      [chat_body({ 'tags' => [tag('geographic')] })], name, []
    )

    assert_equal(1, requests.size)
  end

  test 'a failed follow-up pass keeps the first answer' do
    name = names(:bacillus)
    name.etymology_xx_description = 'a small rod'
    result, requests = propose_with_passes(
      [chat_body({ 'tags' => [tag('geographic')] }),
       chat_body({ 'tags' => [] }, finish_reason: 'length')],
      name, [:local_review_pass]
    )

    assert_equal(2, requests.size)
    assert_equal(%w[geographic], result.map { |p| p['slug'] })
  end

  test 'follow-up passes use a smaller output limit' do
    name = names(:bacillus)
    name.etymology_xx_description = 'a small rod'
    _, requests = propose_with_passes(
      [chat_body({ 'tags' => [tag('geographic')] }), chat_body({ 'tags' => [] })],
      name, [:local_review_pass]
    )

    limits = requests.map { |r| JSON.parse(r.body)['max_tokens'] }
    assert_equal([1024, 512], limits)
  end
end

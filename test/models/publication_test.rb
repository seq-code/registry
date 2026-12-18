require 'test_helper'
require 'minitest/mock'

class PublicationTest < ActiveSupport::TestCase
  include ExternalHttpHelper

  test 'requires a title' do
    p = Publication.new(
      journal_date: Date.new(2020, 1, 1), pub_type: 'journal-article'
    )
    assert_not p.valid?
    assert_includes p.errors[:title], "can't be blank"
  end

  test 'requires a journal_date' do
    p = Publication.new(title: 'A Paper', pub_type: 'journal-article')
    assert_not p.valid?
    assert_includes p.errors[:journal_date], "can't be blank"
  end

  test 'requires a pub_type' do
    p = Publication.new(title: 'A Paper', journal_date: Date.new(2020, 1, 1))
    assert_not p.valid?
    assert_includes p.errors[:pub_type], "can't be blank"
  end

  test 'squishes whitespace and line breaks in journal names' do
    p = Publication.new(
      title: 'A Paper', journal_date: Date.new(2020, 1, 1),
      pub_type: 'journal-article',
      journal: " Journal of Agricultural\nand  Food Chemistry\n"
    )
    assert p.valid?
    assert_equal 'Journal of Agricultural and Food Chemistry', p.journal
  end

  test 'squished journal names can be routed' do
    p = Publication.new(
      title: 'A Paper', journal_date: Date.new(2020, 1, 1),
      pub_type: 'journal-article',
      journal: "Journal of Agricultural\nand Food Chemistry"
    )
    p.valid?
    assert_equal(
      '/journals/Journal%20of%20Agricultural%20and%20Food%20Chemistry',
      Rails.application.routes.url_helpers.journal_path(p.journal)
    )
  end

  test 'allows multiple publications without a doi' do
    a = Publication.new(
      title: 'A Paper', journal_date: Date.new(2020, 1, 1),
      pub_type: 'journal-article'
    )
    b = Publication.new(
      title: 'Another Paper', journal_date: Date.new(2021, 1, 1),
      pub_type: 'journal-article'
    )
    assert a.valid?
    assert b.valid?
  end

  test 'rejects a duplicate doi' do
    dup = Publication.new(
      title: 'Duplicate', journal_date: Date.new(2020, 1, 1),
      pub_type: 'journal-article', doi: publications(:one).doi
    )
    assert_not dup.valid?
    assert_includes dup.errors[:doi], 'has already been taken'
  end

  test 'link is nil without a doi' do
    assert_nil publications(:no_doi).link
    assert_equal(
      'https://doi.org/%s' % publications(:one).doi, publications(:one).link
    )
  end

  test 'doi_title falls back to an id-based key without a doi' do
    p = publications(:no_doi)
    assert_equal("id:#{p.id}: #{p.title}", p.doi_title(false))
  end

  test 'by_autocomplete resolves the id-based key back to the publication' do
    p = publications(:no_doi)
    found = Publication.by_autocomplete(p.doi_title(false))
    assert_equal p, found
  end

  test 'by_autocomplete still resolves a plain doi' do
    p = publications(:one)
    found = Publication.by_autocomplete(p.doi_title(false))
    assert_equal p, found
  end

  test 'long_citation omits the DOI clause when doi is blank' do
    p = publications(:no_doi)
    assert_not_includes p.long_citation(:text), 'DOI'
    assert_not_includes p.long_citation(:html), 'DOI'
    assert_not_includes p.long_citation(:wikispecies), 'Doi'
  end

  test 'long_citation includes the DOI clause when doi is present' do
    p = publications(:one)
    assert_includes p.long_citation(:text), "DOI: #{p.doi}"
    assert_includes p.long_citation(:html), "DOI: #{p.doi}"
    assert_includes p.long_citation(:wikispecies), "{{Doi|#{p.doi}}}"
  end

  test 'add_authors creates authors in order with a first/additional sequence' do
    p = publications(:no_doi)
    p.add_authors([['J.', 'Doe'], ['A.', 'Smith']])

    assert_equal ['Doe', 'Smith'], p.reload.authors.pluck(:family)
    sequences = p.publication_authors.order(:id).pluck(:sequence)
    assert_equal %w[first additional], sequences
  end

  test 'add_authors skips rows with a blank family name' do
    p = publications(:no_doi)
    assert_no_difference('Author.count') do
      p.add_authors([['', ''], [nil, '']])
    end
    assert_empty p.reload.authors
  end

  test 'add_authors does not duplicate an already-linked author' do
    p = publications(:no_doi)
    p.add_authors([['J.', 'Doe']])
    assert_no_difference('PublicationAuthor.count') do
      p.add_authors([['J.', 'Doe']])
    end
  end

  test 'pub_types is used for the manual-entry dropdown' do
    assert_includes Publication.pub_types.keys, 'journal-article'
    assert_equal 'Journal article', Publication.pub_types['journal-article']
  end

  test 'create_without_doi persists the publication and its authors together' do
    p = Publication.create_without_doi(
      {
        title: 'A Manually Entered Paper', journal_date: Date.new(1978, 6, 1),
        pub_type: 'journal-article'
      },
      authors: [['J.', 'Doe'], ['A.', 'Smith']]
    )

    assert p.persisted?
    assert_equal ['Doe', 'Smith'], p.authors.pluck(:family)
  end

  test 'create_without_doi returns an unsaved record with errors when invalid' do
    assert_no_difference('Publication.count') do
      p = Publication.create_without_doi(
        { title: '', journal_date: Date.new(1978, 6, 1),
          pub_type: 'journal-article' },
        authors: [['J.', 'Doe']]
      )

      assert_not p.persisted?
      assert_includes p.errors[:title], "can't be blank"
    end
  end

  test 'create_without_doi rolls back the publication if author creation fails' do
    Author.stub(
      :find_or_create, ->(*) { raise ActiveRecord::RecordInvalid, Author.new }
    ) do
      assert_no_difference('Publication.count') do
        assert_raises(ActiveRecord::RecordInvalid) do
          Publication.create_without_doi(
            { title: 'A Doomed Paper', journal_date: Date.new(1978, 6, 1),
              pub_type: 'journal-article' },
            authors: [['J.', 'Doe']]
          )
        end
      end
    end
  end

  test 'DataCite lookups are made within the time limits' do
    responder = lambda do |req|
      if req.path.start_with?('/ra/')
        http_response(Net::HTTPOK, '200', body: [{ RA: 'mEDRA' }].to_json)
      else
        http_response(Net::HTTPNotFound, '404')
      end
    end

    publication = nil
    sessions = with_external_http(responder) do
      publication = Publication.by_doi_datacite('10.1234/missing')
    end

    assert_equal(%w[api.datacite.org doi.org], sessions.map { |s| s[:host] })
    assert_external_http_limits(sessions)
    assert_includes(
      publication.errors[:doi], 'registered with mEDRA, which is not yet supported'
    )
  end

  test 'DataCite lookups do not hang past the deadline' do
    with_http_deadline(0.2) do
      with_external_http(->(_req) { sleep(5) }) do
        assert_raises(Timeout::Error) do
          Publication.by_doi_datacite('10.1234/slow')
        end
      end
    end
  end

  # Run the block with CrossRef answered by +status+ and +body+ through
  # Faraday's test adapter. Returns the request options of each connection
  # Serrano opened
  def with_crossref(status, body)
    connections = []
    stubs = Faraday::Adapter::Test::Stubs.new do |stub|
      body = body.to_json unless body.is_a?(String)
      stub.get(%r{/works}) { [status, {}, body] }
    end
    faraday_new = Faraday.method(:new)
    fake_new = lambda do |*args, **kwargs, &blk|
      faraday_new.call(*args, **kwargs) do |f|
        blk&.call(f)
        f.adapter(:test, stubs)
      end.tap { |conn| connections << conn.options }
    end
    Faraday.stub(:new, fake_new) { yield }
    connections
  end

  test 'CrossRef lookups are made within the time limits' do
    work = { status: 'ok', message: {} }
    connections = with_crossref(200, work) do
      assert_nil(Publication.by_doi_crossref('10.1234/x'))
    end

    limits = HasExternalResources.connection_timeouts
    assert_equal(1, connections.size)
    assert_equal(limits[:open_timeout], connections.first.open_timeout)
    assert_equal(limits[:read_timeout], connections.first.read_timeout)
    assert_equal(limits[:write_timeout], connections.first.write_timeout)
  end

  test 'CrossRef lookups of missing DOIs still return nil' do
    with_crossref(404, 'Resource not found.') do
      assert_nil(Publication.by_doi_crossref('10.1234/missing'))
    end
  end

  test 'CrossRef queries are made within the time limits' do
    page = { status: 'ok', message: { 'total-results': 0, items: [] } }
    connections = with_crossref(200, page) do
      assert_equal([], Publication.query_crossref(query: 'candidatus'))
    end

    assert_equal(1, connections.size)
    assert_equal(
      HasExternalResources.connection_timeouts[:read_timeout],
      connections.first.read_timeout
    )
  end

  test 'CrossRef lookups do not hang past the deadline' do
    slow = ->(**_args) { sleep(5) }
    with_http_deadline(0.2) do
      Serrano.stub(:works, slow) do
        assert_raises(Timeout::Error) do
          Publication.by_doi_crossref('10.1234/slow')
        end
      end
    end
  end

  test 'DOI lookups report CrossRef timeouts as errors' do
    with_crossref(200, {}) do
      Serrano.stub(:works, ->(**_args) { raise Faraday::TimeoutError }) do
        publication = Publication.by_doi('10.1234/slow')
        assert(publication.new_record?)
        assert_match(/did not respond in time/, publication.errors[:doi].first)
      end
    end
  end

  test 'DOI lookups report DataCite timeouts as errors' do
    publication = nil
    with_crossref(404, 'Resource not found.') do
      with_http_deadline(0.2) do
        with_external_http(->(_req) { sleep(5) }) do
          publication = Publication.by_doi('10.1234/slow')
        end
      end
    end

    assert(publication.new_record?)
    assert_match(/did not respond in time/, publication.errors[:doi].first)
  end

  test 'DOI lookups explain missing DOIs if the agency lookup fails' do
    responder = lambda do |req|
      raise(Net::OpenTimeout) if req.path.start_with?('/ra/')

      http_response(Net::HTTPNotFound, '404')
    end
    publication = nil
    with_crossref(404, 'Resource not found.') do
      with_external_http(responder) do
        publication = Publication.by_doi('10.1234/missing')
      end
    end

    assert_equal(['not in CrossRef or DataCite'], publication.errors[:doi])
  end
end

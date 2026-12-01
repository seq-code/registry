require 'test_helper'
require 'minitest/mock'

class PublicationTest < ActiveSupport::TestCase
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
end

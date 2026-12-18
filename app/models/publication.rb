require 'serrano'

class Publication < ApplicationRecord
  default_scope { order(journal_date: :desc) }

  # An empty string isn't the same as NULL for the DB's unique index on doi
  # (two blank-string dois would collide; two NULLs don't), so normalize
  # blank input before it ever reaches a validation or a save.
  before_validation { self.doi = nil if doi.blank? }

  # Crossref occasionally returns container titles with embedded line breaks
  # (e.g. "Journal of Agricultural\nand Food Chemistry"). Those break the
  # journal route (its :journal constraint doesn't match newlines) wherever
  # journal_path is generated, and would split one journal into two
  # distinct entries, so collapse all whitespace runs to a single space.
  before_validation { self.journal = journal.squish if journal }

  validates(:title, presence: true)
  validates(:journal_date, presence: true)
  validates(:pub_type, presence: true)
  validates(:doi, uniqueness: true, allow_nil: true)

  has_many(
    :publication_authors, -> { order('publication_authors.id ASC') },
    dependent: :destroy
  )
  has_many(:publication_subjects, dependent: :destroy)
  has_many(:publication_names, dependent: :destroy)
  has_many(:authors, through: :publication_authors)
  has_many(:subjects, through: :publication_subjects)
  has_many(:names, through: :publication_names)
  has_many(:registers)
  has_many(
    :proposed_names, class_name: 'Name',
    foreign_key: 'proposed_in_id', inverse_of: :proposed_in,
    dependent: :nullify
  )
  has_many(
    :corrigendum_names, class_name: 'Name',
    foreign_key: 'corrigendum_in_id', inverse_of: :corrigendum_in,
    dependent: :nullify
  )
  has_many(
    :assigned_names, class_name: 'Name',
    foreign_key: 'assigned_in_id', inverse_of: :assigned_in,
    dependent: :nullify
  )
  has_many(:placements, dependent: :nullify)
  has_many(:contacts)

  class << self

    def by_autocomplete(query)
      key = query&.sub(/: .*/, '')
      return nil unless key.present?

      key.start_with?('id:') ?
        by_id(key.delete_prefix('id:')) :
        by_doi(key)
    end

    def by_id(id)
      Publication.find_by(id: id) ||
        Publication.new.tap { |i| i.errors.add(:doi, 'publication not found') }
    end

    # Creates a Publication without going through DOI lookup (e.g. a
    # curator-entered legacy paper that never received one), with its
    # authors, atomically: if either the publication itself is invalid or
    # an author fails to save, nothing is persisted — avoids ever leaving
    # behind an author-less publication because add_authors partially
    # failed after the publication itself saved fine.
    def create_without_doi(params, authors: [])
      p = new(params)
      transaction do
        if p.save
          p.add_authors(authors)
        else
          raise ActiveRecord::Rollback
        end
      end
      p
    end

    def by_doi(doi, force_update = false)
      unless doi.present?
        return Publication.new.tap { |i| i.errors.add(:doi, 'cannot be empty') }
      end
      p = Publication.find_by(doi: doi)
      return p if p && !force_update

      by_doi_crossref(doi) || by_doi_datacite(doi)
    rescue *HasExternalResources.network_errors => e
      # CrossRef or DataCite could not be reached or did not respond in time
      Rails.logger.warn("DOI lookup for #{doi} failed: #{e.class}: #{e.message}")
      Publication.new.tap do |i|
        i.errors.add(
          :doi,
          'could not be looked up because CrossRef or DataCite did not ' \
          'respond in time, please try again later'
        )
      end
    end

    def by_doi_crossref(doi)
      works = crossref_works(ids: doi)
      work = works[0].fetch('message', {})
      by_serrano_work(work) if work['DOI']
    rescue Serrano::NotFound
      nil
    end

    # +Serrano.works+ (CrossRef) with the time limits of
    # HasExternalResources.external_http_timeouts: Serrano passes the
    # connection timeouts on to Faraday, and the whole call must finish
    # before the deadline (Faraday::TimeoutError or Timeout::Error otherwise)
    def crossref_works(**args)
      HasExternalResources.within_deadline(Serrano.base_url) do
        Serrano.works(
          **args, options: HasExternalResources.connection_timeouts
        )
      end
    end

    def by_doi_datacite(doi)
      url = 'https://api.datacite.org/dois/%s' % doi
      res = HasExternalResources.http_get(url)
      if res.is_a?(Net::HTTPSuccess) && res.body.present?
        p = by_datacite_work(JSON.parse(res.body))
        return p if p
      end

      Publication.new.tap do |i|
        ra = doi_registration_agency(doi)
        message = ra.present? ?
          "registered with #{ra}, which is not yet supported" :
          'not in CrossRef or DataCite'
        i.errors.add(:doi, message)
      end
    end

    def doi_registration_agency(doi)
      url = 'https://doi.org/ra/%s' % doi
      res = HasExternalResources.http_get(url)
      return unless res.is_a?(Net::HTTPSuccess) && res.body.present?

      json = JSON.parse(res.body)
      json.is_a?(Array) ? json.dig(0, 'RA') : nil
    rescue JSON::ParserError, *HasExternalResources.network_errors
      # Only used to explain why the DOI couldn't be found
      nil
    end

    def by_uniform_hash_work(params, subjects, authors)
      p = Publication.find_by(doi: params[:doi])
      if p
        p.update(params)
      else
        p = Publication.new(params)
        p.save or return p
      end

      subjects.each do |subject|
        next unless subject.present?
        s = Subject.find_by(name: subject)
        next if s and p.subjects.include? s
        s ||= Subject.new(name: subject).tap(&:save)
        PublicationSubject.new(publication: p, subject: s).save
      end

      authors.each do |author|
        author['family'] ||= author['name']
        next unless author['family']

        a = Author.find_or_create(author['given'], author['family'])
        next if p.authors.include? a

        PublicationAuthor.
          new(publication_id: p.id, author_id: a.id,
            sequence: author['sequence']).save
      end

      return p
    end

    def by_datacite_work(work)
      att = work&.dig('data', 'attributes')
      return unless att.present?

      abstract = att['descriptions']
        .find { |i| i['descriptionType'] == 'Abstract' }
        &.dig('description')
      params = {
        title: att['titles'].map { |i| i['title'] }.join('. '),
        journal: att['journal'] || att['publisher'],
        journal_loc: nil,
        journal_date: Date.new(att['publicationYear']),
        doi: work.dig('data', 'id'),
        url: att['url'],
        pub_type: att.dig('types', 'bibtex'),
        abstract: abstract,
        datacite_json: work.to_json
      }
      subjects = att.fetch('subjects', []).map { |i| i['subject'] }.compact
      authors  = att.fetch('creators', []).map do |author|
        {
          'name'     => author['name'],
          'family'   => author['familyName'],
          'given'    => author['givenName'],
          'sequence' => author['sequence']
        }
      end
      by_uniform_hash_work(params, subjects, authors)
    end

    def by_serrano_work(work)
      journal_loc = "#{work['volume']}"
      journal_loc += " (#{work['issue']})" if work['issue']
      date_h = work['published-print'] || work['published'] ||
               work['published-online'] || work['created']
      params = {
        title: (work['title'] || []).join('. '),
        journal: (work['container-title'] || []).join('. '),
        journal_loc: journal_loc,
        journal_date: Date.new(*date_h['date-parts'].first),
        doi: work['DOI'],
        url: work['URL'],
        pub_type: work['type'],
        abstract: work['abstract'],
        crossref_json: work.to_json
      }
      subjects = work.fetch('subject', [])
      authors  = work.fetch('author', [])
      by_uniform_hash_work(params, subjects, authors)
    end

    def query_crossref(query)
      publications = []
      query[:offset] ||= 0

      loop do
        works = crossref_works(**query)

        unless works['status'] == 'ok'
          raise "#{works['message-type']}: " +
            works['message'].map { |i| i['message'] }.join('; ')
        end

        # Parse results
        works['message']['items'].each do |work|
          p = Publication.by_serrano_work(work)
          p.new_record? and
            raise "Cannot save doi:#{work['DOI']}:\n#{p.errors.join("\n")}"
          publications << p
          yield(p) if block_given?
        end

        # Continue
        query[:offset] += 20
        break if query[:offset] > works['message']['total-results']
      end

      publications
    end

    def journals
      where.not(journal: ['', nil]).select(:journal).reorder(:journal).distinct
    end

    # Curated subset of the Crossref/DataCite `type` vocabulary offered in
    # the manual-entry dropdown. Values match what by_serrano_work/
    # by_datacite_work already store, so existing display code (e.g.
    # #citation, #journal_html) keeps working unchanged either way.
    def pub_types
      {
        'journal-article'     => 'Journal article',
        'book'                => 'Book',
        'book-chapter'        => 'Book chapter',
        'proceedings-article' => 'Conference proceedings',
        'report'              => 'Report',
        'other'               => 'Other'
      }
    end

  end

  ##
  # Attach authors given as an array of [given, family] pairs, in
  # authorship order. Mirrors the author-creation loop in
  # +by_uniform_hash_work+, so the same dedup/standardization rules
  # (Author.find_or_create) apply regardless of whether the author list
  # came from Crossref/DataCite or was hand-entered.
  def add_authors(pairs)
    pairs.each_with_index do |(given, family), i|
      next if family.blank?
      author = Author.find_or_create(given, family)
      next if authors.include?(author)
      PublicationAuthor.create!(
        publication_id: id, author_id: author.id,
        sequence: i.zero? ? 'first' : 'additional'
      )
    end
  end

  def authors_et_al(format = :text)
    family = authors_array(format)
    y =
      if family.count < 3
        family.join(', ')
      else
        family.first + ' et al.'
      end
    format == :html ? ERB::Util.h(y) : y
  end

  def authors_array(format = :text)
    family = authors.pluck(:family)
    family.map! { |a| "{{aut|#{a}}}" } if format == :wikispecies
    family.empty? ? ['Anonymous'] : family
  end

  def authors_et_al_html
    authors_et_al(:html)
  end

  def clean_abstract
    if abstract?
      @clean_abstract ||= abstract.gsub(/<([^>]+>|script[^>]+>?)/, '')
    end
  end

  def short_citation(format = :text)
    "#{authors_et_al(format)}, #{journal_date.year}"
  end

  def display(_html = true)
    short_citation
  end

  def citation
    "#{short_citation}, #{journal_raw || pub_type.tr('-', ' ')}"
  end

  def journal_html
    ERB::Util.h(journal_raw || '[%s]' % pub_type.tr('-', ' '))
  end

  def journal_raw
    CGI.unescapeHTML(journal)
  end

  def long_citation(format = :text)
    case format.to_sym
    when :html
      doi_html = doi.present? ?
        %(<a href="#{link}" target="_blank">DOI: #{doi}</a>) : ''
      <<~HTML.html_safe
        #{authors_et_al(format)} (#{journal_date.year}). #{title_html}.
        <i>#{journal_html}</i>.
        #{doi_html}
      HTML
    when :wikispecies
      "#{authors_array(format).join(', ')}. #{journal_date.year}: " \
        "#{title.gsub(/[\n\r\s]+/, ' ')}. #{journal_raw}" \
        "#{doi.present? ? ". {{Doi|#{doi}}}" : '.'}"
    else
      "#{authors_et_al(format)} (#{journal_date.year}). " \
        "#{title}. #{journal_raw}#{doi.present? ? ". DOI: #{doi}" : '.'}"
    end
  end

  def long_citation_html
    long_citation(:html)
  end

  def title_html
    ERB::Util.h(title)
      .gsub(/(?:&|\\u0026|&amp;)lt;(\/?(?:i|em|sup|sub))(?:&|\\u0026|&amp;)gt;/,
            '<\1>')
      .gsub(/\.$/, '')
      .html_safe
  end

  def emended_names
    publication_names.where(emends: true).map(&:name)
  end

  def prepub?
    !journal? || pub_type == 'posted-content' || datacite_json.present?
  end

  def link
    "https://doi.org/#{doi}" if doi.present?
  end

  def doi_title(html = true)
    key = doi.presence || "id:#{id}"
    html ? "#{key}: #{title_html}" : "#{key}: #{title}"
  end

  def include_term?(term)
    title.to_s.include?(term) || abstract.to_s.include?(term)
  end
end

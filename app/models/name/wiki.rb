module Name::Wiki
  def name_wiki(link: false, wiki: :pedia, eol: false, no_candidatus: false)
    wiki = wiki.to_sym
    y = link && wiki == :species ? wikispecies_disambiguation : base_name

    if link && eol && validated? && rank == 'genus'
      return "{{gbr|#{y}}}"
    end

    y = "[[#{y}]]" if link
    y = "''Candidatus'' #{y}" if !no_candidatus && candidatus?

    if validated?
      y = "''#{y}''"
      if rank == 'species' && parent&.nomenclatural_type_id&.==(id)
        y += " #{type_sup_text}"
      end
    else
      y = "\"#{y}\""
    end

    eol ? "#{y} <br/>" : y
  end

  def formal_wiki
    y = name_wiki
    y += ' corrig.' if corrigendum_from?
    if not_validly_proposed_in.any?
      y += ' (ex'
      y += not_validly_proposed_in
             .map { |i| " #{sanitize(i.short_citation(:wikispecies))}" }
             .join('; ')
      y += ')'
    end
    if authority || proposed_in
      y += " #{sanitize(authority || proposed_in.short_citation(:wikispecies))}"
    end
    if priority_date && priority_date.year != proposed_in&.journal_date&.year
      y += " (valid #{priority_date.year})"
    end
    if emended_in.any?
      cit = emended_in.map { |p| p.short_citation(:wikispecies) }.join('; ')
      y += " emend. #{cit}"
    end
    sanitize(y.gsub(/{{aut\|/, '{{a|'))
  end

  def wiki_url_name
    base_name.tr(' ', '_')
  end

  def wikispecies_title
    wikispecies_entry.present? ? wikispecies_entry : base_name
  end

  def wikispecies_url_name
    wikispecies_title.tr(' ', '_')
  end

  def wikispecies_disambiguation
    y = wikispecies_title
    return y if y == base_name

    y + '|' + base_name
  end

  def edit_wikispecies_page_link
    'https://species.wikimedia.org/w/index.php?title=%s&action=edit' %
      wikispecies_url_name
  end

  def edit_wikispecies_template_link
    'https://species.wikimedia.org/w/index.php?title=Template:%s&action=edit' %
      wikispecies_url_name
  end

  def wikispecies_url
    'https://species.wikimedia.org/wiki/%s' % wikispecies_url_name
  end

  def wikispecies_template_url
    'https://species.wikimedia.org/wiki/Template:%s' % wikispecies_url_name
  end

  def wikispecies_needs_template?
    at_or_above_rank? :genus
  end

  def wikispecies_checked_recently?
    wikispecies_checked_at.present? && wikispecies_checked_at > 6.months.ago
  end

  def wikispecies_submitted_recently?
    wikispecies_submitted_at.present? && wikispecies_submitted_at > 1.hour.ago
  end

  # Cache key set while Wikispecies requests are paused (see
  # +#wikispecies_request+)
  WIKISPECIES_BACKOFF_KEY = 'wikispecies_backoff'

  ##
  # Request the Wikispecies page at +url+, and return its contents, +:missing+
  # if the page doesn't exist, or +nil+ if it couldn't be checked. If
  # Wikispecies throttles the request, further requests are paused for the
  # time it asks for (or 10 minutes)
  def wikispecies_request(url)
    return if Rails.cache.read(WIKISPECIES_BACKOFF_KEY)

    res = external_response(url)
    return if res.nil?

    case res
    when Net::HTTPSuccess
      normalize_encoding(res.body.to_s)
    when Net::HTTPNotFound
      :missing
    when Net::HTTPTooManyRequests, Net::HTTPServiceUnavailable
      wait = res['Retry-After'].to_i
      wait = 10.minutes.to_i unless wait.positive?
      Rails.cache.write(WIKISPECIES_BACKOFF_KEY, true, expires_in: wait)
      nil
    end
  end

  ##
  # Check the Wikispecies page (and template, if needed) of the name, and
  # record any issues. If Wikispecies can't be checked (e.g., when throttled),
  # the previous results are kept, and checked again next time
  def check_wikispecies
    doc = wikispecies_request(wikispecies_url)
    return if doc.nil?

    issues = []
    if doc == :missing
      issues << 'missing page'
    else
      xml = Nokogiri::HTML.parse(doc)
      if xml.xpath("//a[@href='#{seqcode_url(true)}']").empty?
        issues << 'SeqCode entry not linked'
      end

      if parent && parent.validated? && parent != self
        i = parent.wikispecies_url_name
        unless xml.xpath("//a[@href='/wiki/#{i}']").any? ||
            xml.xpath("//a[starts-with(@href,'/w/index.php?title=#{i}&')]").any?
          issues << "parent not linked: #{parent.name}"
        end
      end

      valid_children.each do |child|
        i = child.wikispecies_url_name
        unless xml.xpath("//a[@href='/wiki/#{i}']").any? ||
            xml.xpath("//a[starts-with(@href,'/w/index.php?title=#{i}&')]").any?
          issues <<
            "child not linked: #{child.name}#{' (SeqCode)' if child.seqcode?}"
        end
      end
    end

    if wikispecies_needs_template?
      template = wikispecies_request(wikispecies_template_url)
      return if template.nil?

      issues << 'missing template' if template == :missing
    end

    update_columns(
      wikispecies_checked_at: DateTime.now,
      wikispecies_issues_text: issues.empty? ? nil : issues.join('; ')
    )
  end

  def wikispecies_issues(force: false)
    check_wikispecies if force || !wikispecies_checked_recently?
    (wikispecies_issues_text || '').split('; ')
  end

  def wikispecies_page_exists?
    !wikispecies_issues.include?('missing page')
  end

  def wikispecies_template_exists?
    !wikispecies_issues.include?('missing template')
  end

  # Rendered from the exact same partials used on the manual "Wiki code" page,
  # so submission always matches what a curator would see and copy by hand.
  def wikispecies_page_wikitext
    CGI.unescapeHTML(
      ApplicationController.renderer.render(
        partial: 'names/wiki/wikispecies_page', assigns: { name: self }
      )
    )
  end

  def wikispecies_template_wikitext
    CGI.unescapeHTML(
      ApplicationController.renderer.render(
        partial: 'names/wiki/wikispecies_template', assigns: { name: self }
      )
    )
  end

  ##
  # Creates the Wikispecies template (if needed) and page for this name,
  # using the passed Wikispecies::Client (already authenticated as a user
  # or bot). Returns a symbol describing what happened, and never
  # overwrites an existing page (create-only semantics enforced both here
  # and, redundantly, in the client itself).
  def submit_to_wikispecies!(client)
    update_column(:wikispecies_at, DateTime.now)

    # Non-validated names are sometimes needed. e.g., as ancestors
    # return :not_validated unless validated?
    action = :page_exists

    if parent.present? && parent.submit_to_wikispecies!(client) != :page_exists
      action = :parent_created
    end

    if wikispecies_needs_template? && !wikispecies_template_exists?
      client.create_page(
        title: "Template:#{wikispecies_url_name}",
        content: wikispecies_template_wikitext,
        summary:
          "Creating taxonavigation template " \
          "per SeqCode Registry #{register&.acc_url}"
      )
      action = :template_created
    end

    unless wikispecies_page_exists?
      client.create_page(
        title: wikispecies_url_name,
        content: wikispecies_page_wikitext,
        summary: "Creating page per SeqCode Registry #{register&.acc_url}"
      )
      action = :created
    end

    unless action == :page_exists
      sleep(1)
      check_wikispecies
    end
    action
  rescue WikispeciesClientService::Error => e
    Rails.logger.error(
      "Wikispecies submission failed for #{name}: #{e.message}"
    )
    :error
  end
end


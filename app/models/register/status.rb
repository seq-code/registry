module Register::Status
  # ============ --- GENERIC STATUS --- ============

  attr_accessor :status_alert

  def status_name
    validated? ? 'validated' :
      notified? ? 'notified' :
      endorsed? ? 'endorsed' :
      submitted? ? 'submitted' : 'draft'
  end

  def status_help_hash
    {
      draft:
        'This is a draft register list, currently in preparation',
      submitted:
        'This register list is currently being evaluated by expert curators ' \
        'or awaiting effective publication',
      endorsed:
        'All the names in this register list have been endorsed by expert ' \
        'curators, and the SeqCode is awaiting notification of publication',
      notified:
        'The SeqCode has been notified of effective publication and the ' \
        'request is currently being evaluated by expert curators',
      validated:
        'All names in this register list have been validly published ' \
        'with a registered effective publication'
    }
  end

  def status_help
    status_help_hash[status_name.to_sym]
  end

  def in_curation?
    notified? || endorsed? || submitted?
  end

  def before_notification?
    !validated? && !notified?
  end

  def endorsed?
    submitted? && all_endorsed?
  end

  def draft?
    status_name == 'draft'
  end

  def public?
    can_view?(nil)
  end

  def all_endorsed?
    names.all?(&:after_endorsement?)
  end

  # ============ --- CHANGE STATUS --- ============

  ##
  # Submit the list for evaluation
  # 
  # user: The user submitting the list (the current user, a contributor)
  def submit(user)
    unless user.contributor?
      @status_alert = 'User cannot submit list'
      return false
    end

    assert_status_with_alert(draft?, 'submit') or return false
    ActiveRecord::Base.transaction do
      par = { status: 10, submitted_at: Time.now, submitted_by: user }
      names.each { |name| name.update!(par) }
      update_status_with_alert(
        submitted: true, submitted_at: Time.now,
        genomics_review: false, nomenclature_review: false
      ) or return false
    end
    notify_status_change(:submit, user)
  end

  ##
  # Return the register (and all associated names) to the authors
  #
  # user: The user returning the list (the current user, a curator)
  # notes: Notes to add to the list, overwritting any old notes
  def return(user, notes)
    unless user.curator?
      @status_alert = 'User cannot return list'
      return false
    end

    assert_status_with_alert(in_curation?, 'return') or return false
    ActiveRecord::Base.transaction do
      names.each { |name| name.update!(status: 5) unless name.validated? }
      update_status_with_alert(
        submitted: false, notified: false, notes: notes
      ) or return false
    end
    notify_status_change(:return, user)
  end

  ##
  # Endorse the register (and all associated names)
  #
  # user: The user endorsing the list (the current user, a curator)
  def endorse(user)
    unless user.curator?
      @status_alert = 'User cannot endorse list'
      return false
    end

    ActiveRecord::Base.transaction do
      par = { status: 12, endorsed_by: user, endorsed_at: Time.now }
      names.each { |name| name.update!(par) unless name.after_endorsement? }
    end
    notify_status_change(:endorse, user)
  end

  ##
  # Notify the Registry of publication
  #
  # user: The user notifying the Registry (the current user)
  # params: The notification parameters
  # doi: DOI of the effective publication, or a doi_title-style "key: title"
  #      round-trip string identifying a DOI-less publication
  def notify(user, params, doi)
    publication = Publication.by_autocomplete(doi) || Publication.by_doi(doi)
    params[:publication] = publication

    if publication.new_record?
      errors.add(:doi, publication.errors[:doi].join('; '))
      return false
    end

    if !params[:publication_pdf] && !publication_pdf.attached?
      errors.add(:publication_pdf, 'cannot be empty')
      return false
    end

    ActiveRecord::Base.transaction do
      names.each do |name|
        unless name.after_endorsement?
          name.status = 10
          name.submitted_at = Time.now
          name.submitted_by = user
        end
        unless name.publications.include? publication
          name.publications << publication
        end
        name.proposed_in = publication
        name.save!
      end
      update_status_with_alert(params.merge(
        notified: true, notified_at: Time.now,
        genomics_review: false, nomenclature_review: false
      )) or return false
    end

    HeavyMethodJob.perform_later(:automated_validation, self)
    notify_status_change(:notify, user)
  end

  ##
  # Validate the register list and all associated names
  #
  # user: The user validating the list (the current user, a curator)
  def validate(user)
    unless user.curator?
      @status_alert = 'User cannot validate list'
      return false
    end

    ActiveRecord::Base.transaction do
      par = { validated_by: user, validated_at: Time.now }
      names.each { |name| name.update!(par.merge(status: 15)) }
      update!(par.merge(notes: nil, validated: true))
    end
    notify_status_change(:validate, user)
  end

  ##
  # Publish the register list and register it externally
  #
  # user: The user publishing the list (the current user, an editor)
  # action: The type of action to trigger on DataCite, one of: 'publish',
  #   'update', or 'none'.
  def publish(user, action)
    unless user.editor?
      @status_alert = 'User cannot publish list'
      return false
    end

    assert_status_with_alert(validated?, 'publish') or return false
    action = action.present? ? action.to_sym : :none

    # Generate Certificate PDF
    list_pdf = RegistersController.render(
      assigns: { register: self },
      template: 'registers/list.html.erb',
      pdf: "Register List #{acc_url}",
      header: { html: { template: 'layouts/_pdf_header' } },
      footer: { html: { template: 'layouts/_pdf_footer' } },
      page_size: 'A4'
    )

    # Register DOI
    unless action == :none
      doi = propose_doi
      register_doi_on_datacite(doi, action) or return false
    end

    # Update
    update!(
      published_at: Time.now, published_doi: doi, published_by: user,
      published: true, certificate_image: list_pdf
    )

    HeavyMethodJob.perform_later(:post_publication, self)
    true
    # No notification for published lists
  end

  ##
  # Transfer the register list and all associated names to +to_user+
  #
  # user: The user transferring the list (the current user, a curator)
  # to_user: New owner of the list (any user, ideally a contributor)
  def transfer(user, to_user)
    unless user.curator?
      @status_alert = 'User cannot transfer list'
      return false
    end

    ActiveRecord::Base.transaction do
      names.each do |name|
        unless name.transfer(user, to_user)
          @status_alert = "#{name.name}: #{name.status_alert}"
          return false
        end
      end
      update_status_with_alert(user: to_user) or return false
    end
    notify_status_change(:transfer, user)
  end

  # ============ --- TASKS ASSOCIATED TO STATUS CHANGE --- ============

  ##
  # Production tasks to be executed once a list is published
  def post_publication
    # TODO Distribute the certificate to mirrors
  end

  ##
  # Automated checks to prepare for validation, adding relevant notes
  # to the list
  def automated_validation
    # Trivial cases (not-yet-notified or already validated)
    return false unless notified?
    return true if validated?

    # Minimum requirements
    success = true
    unless publication && publication_pdf.attached?
      add_note('Missing publication or PDF files')
      success = false
    end

    # Check that all names have been endorsed
    unless names.all?(&:after_endorsement?)
      add_note('Some names have not been endorsed yet')
      success = false
    end

    success = check_pdf_files && success
    save && success
  end

  ##
  # Check if the PDF and XLSX file(s) include accession and all list names, and
  # report results as register list notes
  #
  # Returns boolean, with true indicating all checks passed and false otherwise
  #
  # IMPORTANT: Notes are soft-registered, remember to +save+ to make them
  # persistent, but the individual +Check+ entries are actually saved
  def check_pdf_files
    xnames = Hash[names.map { |n| [n, [false, false]] }]
    %i[publication supplementary].each do |file|
      next unless file?(file)
      break if xnames.values.flatten.all?

      file(file).open do |fh|
        if file_is_pdf?(file)
          render = PDF::Reader.new(fh.path)
          render.pages.each do |page|
            break if _search_names_in_text(
              xnames, names, accession,
              page.text.unicode_normalize(:nfkc)
            )
          end
        elsif file_is_xlsx?(file)
          xlsx = Roo::Spreadsheet.open(fh.path)
          xlsx.each do |row|
            break if _search_names_in_text(
              xnames, names, accession,
              row.select(&:present?).join(' ')
            )
          end
        end
      end
    end

    names.each do |n|
      par = { pass: xnames[n][0], user: nil }
      Check.create_with(par).find_or_create_by(
        name: n, kind: :effective_publication_missing_accession
      ).update(par)

      par = { pass: xnames[n][1], user: nil }
      Check.create_with(par).find_or_create_by(
        name: n, kind: :name_missing_in_effective_publication
      ).update(par)
    end

    add_note('The effective publication files have been parsed')
    xnames.values.flatten.all?
  rescue => e
    add_note('ERROR: The effective publication files could not be parsed')
    raise e
  end

  private

  ##
  # Send the +action+ (:publish, :hide, :republish, or :update) for +doi+ to
  # DataCite, returning +true+ on success. Otherwise, sets +@status_alert+
  # and returns +false+.
  #
  # Publishing creates the DOI. If DataCite created it but its answer was
  # lost (e.g., after a timeout), the DOI is updated instead of created
  # again, so publishing can always be retried
  def register_doi_on_datacite(doi, action)
    cite64 = Base64.strict_encode64(RegistersController.render(
      :cite, format: 'xml', assigns: { register: self }
    ))
    attributes = { xml: cite64, url: acc_url(true) }
    if action == :publish
      attributes[:event] = 'publish'
      attributes[:doi]   = doi
    else
      attributes[:event] = 'hide' if action == :hide
      attributes[:event] = 'publish' if action == :republish
    end
    created = false
    if action == :publish
      lookup = datacite_request('GET', "/#{doi}")
      created = lookup.is_a?(Net::HTTPNotFound)
      unless created || lookup.is_a?(Net::HTTPSuccess)
        return datacite_error(lookup)
      end
    end
    response = datacite_request(
      created ? 'POST' : 'PUT', created ? '' : "/#{doi}",
      JSON.generate(data: { type: 'dois', attributes: attributes })
    )

    response.is_a?(Net::HTTPSuccess) ? true : datacite_error(response)
  rescue *HasExternalResources.network_errors => e
    Rails.logger.error("DataCite request for #{doi} failed: #{e.class}: #{e.message}")
    @status_alert =
      'DataCite could not be reached or did not respond in time, so the ' \
      'list was not published. The DOI may have been registered anyway: ' \
      'publish again to complete it'
    false
  end

  ##
  # Report the DataCite error +response+ in +@status_alert+, with the titles
  # of the errors listed in its body (if JSON:API), and return +false+
  def datacite_error(response)
    error_type = response.class.to_s
      .sub(/^.*::(HTTP)?/, '').gsub(/([A-Z])/, ' \\1').strip
    errors =
      begin
        JSON.parse(response.body.presence || '{}')['errors']
      rescue JSON::ParserError, TypeError
        nil # E.g., an HTML error page from a proxy
      end
    errors &&= errors.map { |i| i['title'] }.join(', ')
    @status_alert = 'DataCite returned "%s": %s' % [error_type, errors]
    false
  end

  ##
  # Send a +verb+ request to the DataCite DOIs API at +path+ (under /dois),
  # with the JSON:API +payload+ if any, within the time limits of
  # HasExternalResources.external_http_timeouts
  def datacite_request(verb, path, payload = nil)
    datacite = Rails.configuration.datacite
    uri = URI.parse("#{datacite[:host]}/dois#{path}")
    cred64 = Base64.strict_encode64("#{datacite[:user]}:#{datacite[:password]}")
    headers = {
      'Content-Type' => 'application/vnd.api+json',
      'Authorization' => "Basic #{cred64}"
    }
    HasExternalResources.http_start(uri) do |http|
      http.send_request(verb, uri, payload, headers)
    end
  end

  def _search_names_in_text(xnames, names, accession, txt)
    xnames.each { |n, _| xnames[n][0] = true } if txt.index(accession)
    names.each do |n|
      xnames[n][0] ||= txt.index(n.seqcode_url(false)).present?
      xnames[n][1] ||= n.pdf_variants.find { |i| txt.index(i) }.present?
    end
    xnames.values.flatten.all?
  end
end


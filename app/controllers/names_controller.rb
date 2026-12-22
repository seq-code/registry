# frozen_string_literal: true

# Controller for managing names in the SeqCode Registry.
# Uses concerns for modularity and service objects for business logic.
class NamesController < ApplicationController
  include Paginatable
  include Filterable
  include NameFilterable

  before_action(:skip_session_cookie, only: %i[autocomplete])
  before_action(:set_tutorial)
  before_action(:set_name_and_notifications, only: %i[show])
  before_action(
    :set_name,
    only: %i[
      edit update destroy network wiki
      proposed_in not_validly_proposed_in emended_in assigned_in
      corrigendum_in corrigendum_orphan corrigendum
      edit_description edit_rank edit_notes edit_etymology edit_links edit_type
      edit_redirect autofill_etymology edit_parent
      return validate endorse claim unclaim demote temporary_editable
      transfer_user transfer_user_commit
      new_correspondence observe unobserve quality_checks
      observe_legacy unobserve_confirm
      add_paratype_strain add_paratype_strain_commit
    ]
  )
  before_action(
    :authenticate_can_edit!,
    only: %i[
      edit destroy
      proposed_in not_validly_proposed_in emended_in assigned_in
      corrigendum_in corrigendum_orphan corrigendum
      edit_description edit_rank edit_notes edit_etymology
      autofill_etymology edit_parent
    ]
  )
  before_action(:authenticate_can_edit_type!, only: [:edit_type])
  before_action(
    :authenticate_owner_or_curator!,
    only: %i[unclaim new_correspondence transfer_user transfer_user_commit]
  )
  before_action(:authenticate_contributor!, only: %i[new create claim])
  before_action(:authenticate_admin!, only: %i[demote temporary_editable])
  before_action(
    :authenticate_curator!,
    only: %i[
      unranked unknown_proposal submitted endorsed draft
      return validate endorse edit_redirect
      add_paratype_strain add_paratype_strain_commit
    ]
  )
  before_action(
    :authenticate_user!,
    only: %i[observe unobserve unobserve_confirm observing]
  )
  before_action(:authenticate_can_edit_validated!, only: %i[update edit_links])

  # GET /names/autocomplete.json?q=Maco
  # GET /names/autocomplete.json?q=Allo&ranks=genus
  # GET /names/autocomplete.json?q=Pseu&ranks=domain,phylum,class
  # GET /names/autocomplete.json?q=Esch&exclude=7302
  def autocomplete
    name = params[:q].downcase
    @names =
      Name.where('LOWER(name) LIKE ?', "#{name}%")
          .or(Name.where('LOWER(name) LIKE ?', "% #{name}%"))
          .limit(20)
    if params.key?(:ranks)
      @names = @names.where(rank: params[:ranks].downcase.split(','))
    end
    @names = @names.where.not(id: params[:exclude]) if params[:exclude].present?
    @names = @names.where(redirect: nil)
  end

  # GET /names
  # GET /names.json
  def index(opts = {})
    return user if params[:user].present? && !opts[:where].present?

    @user      ||= nil
    @submitted ||= false
    @endorsed  ||= false
    @draft     ||= false
    @sort      ||= params[:sort] || 'date'
    @status    ||= params[:status] || 'public'
    @status      = 'ICNafp' if @status == 'ICN'
    @title     ||= [
      @status == 'all' ? nil : @status.gsub(/^\S/, &:upcase),
      'Names',
      @user.present? ? "by #{@user.username}" : nil
    ].compact.join(' ')
    opts[:rank] = params[:rank] if params[:rank].present?

    opts[:status] ||= map_status_to_value(@status)

    @names ||= apply_name_sort(Name.all)
    @names = apply_name_filters(@names, {})
    @names = apply_name_filters(@names, opts)
    @names = @names.where(redirect: nil)
    @names = paginate(@names)

    @count = @names.count
    @count = @count.size if @count.is_a? Hash
    @crumbs = [['Names', names_path]]
    if @user.present?
      bu = "by #{@user.username}"
      if @status == 'all'
        @crumbs << bu
      else
        @crumbs << [bu, names_path(user: @user.username)]
        @crumbs << @status.gsub(/^\S/, &:upcase)
      end
    else
      if @status == 'public'
        @crumbs[0] = 'Names'
      else
        @crumbs << @status.gsub(/^\S/, &:upcase)
      end
    end
  end

  # GET /type-genomes
  # GET /type-genomes.json
  def type_genomes
    @names = Name.where(status: 15, nomenclatural_type_type: :Genome)
                 .reorder(priority_date: :desc, updated_at: :desc)
                 .paginate(page: params[:page], per_page: 50)
    @crumbs = [['Genomes', genomes_path], 'Type']
  end

  # GET /names/user
  # GET /names/user?user=abc
  def user
    @user = current_user
    if params[:user] && current_user&.admin?
      @user = User.find_by(username: params[:user])
    end
    params[:status] ||= 'all'
    index(where: { created_by: @user })
    render(:index)
  end

  # GET /names/observing
  def observing
    user = current_user
    if params[:user] && current_user.admin?
      user = User.find_by(username: params[:user])
    end
    @title  = 'Names with active alerts'
    @status = 'user'
    @names  = user.observing_names.reverse_order
    index
    render(:index)
  end

  # GET /names/submitted
  def submitted
    @submitted = true
    @status = 'submitted'
    index(status: 10)
    render(:index)
  end

  # GET /names/endorsed
  def endorsed
    @endorsed = true
    @status = 'endorsed'
    index(status: 12)
    render(:index)
  end

  # GET /names/draft
  def draft
    @draft = true
    @status = 'draft'
    index(status: 5)
    render(:index)
  end

  # GET /names/etymology_sandbox
  def etymology_sandbox
    @name = Name.new(name: params[:name] || '')
  end

  # GET /names/syllabify?name=Abc
  def syllabify
    @name = Name.new(name: params[:name] || '')
    @syllabification = @name.guess_syllabication
  end

  # GET /names/1
  # GET /names/1.json
  # GET /names/1.pdf
  def show
    if @name.redirect.present? && !params[:no_redirect]
      flash[:info] = 'Redirected from ' + @name.name
      redirect_to(name_url(@name.redirect, format: params[:format]))
      return
    end

    @publication_names =
      @name.publication_names_ordered
           .paginate(page: params[:page], per_page: 10)
    @oldest_publication = @name.publications.last
    @crumbs = [['Names', names_path], @name.abbr_name]
    respond_to do |format|
      format.html
      format.json
      format.pdf do
        response.set_header('Link', '<%s>; rel="canonical"' % url_for(@name))
        render_pdf(
          template: 'names/show_pdf.html.erb',
          pdf: "#{@name.name} | SeqCode Registry",
          header: { html: { template: 'layouts/_pdf_header' } },
          footer: { html: { template: 'layouts/_pdf_footer' } },
          page_size: 'A4'
        )
      end
    end
  end

  # GET /names/linkout.xml
  # GET /names/1/linkout.xml
  def linkout
    @provider_id = Rails.configuration.try(:linkout_provider_id)
    unless @provider_id.present?
      @provider_id = 'Define using config.linkout_provider_id'
    end

    @names =
      params[:id] ?
        Name.where(id: params[:id]) :
        Name.where('status >= 15')
            .where.not(ncbi_taxonomy: nil)
            .order(created_at: :asc)
    @names = paginate(@names, per_page: params[:per_page] || 10)
  end

  # GET /names/1/network
  def network
    respond_to do |format|
      format.html
      format.json do
        @nodes = @name.network_nodes
        @edges = @name.network_edges
      end
    end
  end

  # GET /names/1/wiki
  def wiki
    @crumbs = [['Names', names_path], [@name.abbr_name, @name], 'Wiki source']
    @name.check_wikispecies if current_user # Force re-check for logged users
    @name_page = :wiki
  end

  # GET /names/new
  def new
    @name = Name.new
  end

  # GET /names/1/edit
  def edit
  end

  # GET /names/1/edit_description
  def edit_description
  end

  # GET /names/1/edit_notes
  def edit_notes
  end

  # GET /names/1/edit_rank
  def edit_rank
  end

  # GET /names/1/edit_links
  def edit_links
  end

  # GET /names/1/edit_type
  def edit_type
    unless @name.rank?
      flash[:alert] = 'You must define the rank before the type material'
      redirect_to(@name)
    end
  end

  # GET /names/1/edit_redirect
  def edit_redirect
  end

  # GET /names/1/autofill_etymology
  def autofill_etymology
    @name.autofill_etymology
    render(:edit_etymology)
  end

  # POST /names
  # POST /names.json
  def create
    @name = Name.new(status: 5, created_by: current_user)
    @name.assign_attributes(name_params)

    respond_to do |format|
      if @name.save
        @name.add_observer(current_user)
        format.html { redirect_to @name, notice: 'Name was successfully created' }
        format.json { render :show, status: :created, location: @name }
      else
        format.html { render :new }
        format.json { render json: @name.errors, status: :unprocessable_entity }
      end
    end
  end

  # PATCH/PUT /names/1
  # PATCH/PUT /names/1.json
  def update
    name_params[:syllabication_reviewed] = true if name_params[:syllabication]
    name_params[:register] = nil if name_params[:register]&.==('')

    if name_params[:nomenclatural_type_type]&.==('Name')
      name_params[:genome_strain] = nil
    end

    if params[:edit].==('redirect')
      if name_params[:redirect].present?
        name_params[:redirect] = Name.find_by(name: name_params[:redirect])
        name_params[:status] = @name.status <= 15 ? 0 : @name.status
      else
        name_params[:redirect] = nil
      end
    end

    respond_to do |format|
      if @name.update(name_params)
        format.html do
          redirect_to(
            params[:return_to] || @name,
            notice: 'Name was successfully updated'
          )
        end
        format.json { render(:show, status: :ok, location: @name) }
      else
        format.html do
          render(
            if params[:edit] == 'redirect'
              :edit_redirect
            elsif name_params[:name]
              :edit
            elsif name_params.key?(:nomenclatural_type_type)
              :edit_type
            else
              :edit_etymology
            end
          )
        end
        format.json do
          render(json: @name.errors, status: :unprocessable_entity)
        end
      end
    end
  end

  # DELETE /names/1
  # DELETE /names/1.json
  def destroy
    @name.destroy
    respond_to do |format|
      format.html do
        redirect_to names_url, notice: 'Name was successfully destroyed'
      end
      format.json { head :no_content }
    end
  end

  # GET /names/unranked
  def unranked
    @names = Name.where(rank: nil).order(created_at: :asc)
    @names = paginate(@names)
  end

  # GET /names/unknown_proposal
  def unknown_proposal
    @names = Name.where(proposed_in: nil)
                 .where('name LIKE ?', 'Candidatus %')
                 .order(created_at: :asc)
    @names = paginate(@names)
  end

  # POST /names/1/proposed_in/2
  # POST /names/1/proposed_in/2?not=true
  def proposed_in
    @publication =
      params[:not] ? nil : Publication.where(id: params[:publication_id]).first
    @name.update(proposed_in: @publication)
    redirect_back(fallback_location: @name)
  end

  # POST /names/1/not_validly_proposed_in/2
  # POST /names/1/not_validly_proposed_in/2?not=true
  def not_validly_proposed_in
    @name.publication_names
      .where(publication_id: params[:publication_id])
      .update(not_valid_proposal: !params[:not])
    redirect_back(fallback_location: @name)
  end

  # GET /names/1/corrigendum_in
  # GET /names/1/corrigendum_in?publication_id=2
  def corrigendum_in
    @corrigendum_in_old = @name.corrigendum_in
    @publication = Publication.where(id: params[:publication_id]).first
    @name.corrigendum_in = @publication
  end

  # POST /names/1/assigned_in/2
  # POST /names/1/assigned_in/2?not=true
  def assigned_in
    @publication =
      params[:not] ? nil : Publication.where(id: params[:publication_id]).first
    @name.update(assigned_in: @publication)
    @name.placement.try(:update, publication: @publication)
    redirect_back(fallback_location: @name)
  end

  # POST /names/1/corrigendum
  def corrigendum
    par = params[:delete_corrigenda] ?
      { corrigendum_in_id: nil, corrigendum_from: nil } :
      params.require(:name).permit(
        :name, :corrigendum_in_id, :corrigendum_from, :corrigendum_kind
      )
    if @name.update(par)
      flash[:notice] = params[:delete_corrigenda] ?
        'Corrigendum removed successfully' :
        'Corrigendum successfully registered'
      redirect_to(name_path(@name))
    elsif params[:delete_corrigenda]
      flash[:alert] = 'Corrigendum could not be removed'
      redirect_to(name_path(@name))
    else
      flash.now[:alert] = 'There was an issue registering the corrigendum'
      params[:publication_id] = par[:corrigendum_in_id]
      render(:corrigendum_in)
    end
  end

  # POST /names/1/emended_in/2
  # POST /names/1/emended_in/2?not=true
  def emended_in
    @name.publication_names
      .where(publication_id: params[:publication_id])
      .update(emends: !params[:not])
    redirect_back(fallback_location: @name)
  end

  # GET /names/1/edit_parent
  def edit_parent
    if @name.placement
      redirect_to(edit_placement_path(@name.placement))
    else
      redirect_to(new_placement_path(@name))
    end
  end

  # POST /names/1/return
  def return
    change_status(:return, 'Name returned to author', current_user)
  end

  # POST /names/1/validate
  def validate
    change_status(
      :validate, 'Name successfully validated', current_user, params[:code]
    )
  end

  # POST /names/1/endorse
  def endorse
    change_status(:endorse, 'Name successfully endorsed', current_user)
  end

  # POST /names/1/claim
  def claim
    change_status(:claim, 'Name successfully claimed', current_user)
  end

  # POST /names/1/unclaim
  def unclaim
    change_status(:unclaim, 'Name successfully unclaimed', current_user)
  end

  # GET /names/1/transfer_user
  def transfer_user
  end

  # POST /names/1/transfer_user
  def transfer_user_commit
    old_user = @name.user
    username = params.require(:name)[:user]
    user = User.find_by_email_or_username(username)

    if !user.present?
      flash[:alert] = 'The user could not be found'
      render :transfer_user
    elsif @name.transfer(current_user, user)
      add_automatic_correspondence(
        'SeqCode Register transferred from %s to %s' % [
          old_user&.username, user&.username
        ]
      )
      flash[:notice] =
        'Name successfully transferred to the new user'
      redirect_to(@name)
    else
      flash[:alert] =
        'The list has not been transferred due to a failed check: ' +
        @name.status_alert
      render :transfer_user
    end
  end

  # POST /names/1/demote
  def demote
    change_status(:demote, 'Name successfully demoted', current_user)
  end

  # POST /names/1/temporary_editable
  def temporary_editable
    to_time = DateTime.now + (params[:stop] ? 0 : 10.minutes)
    unless @name.update_column(:temporary_editable_at, to_time)
      flash[:alert] = 'Impossible to temporary update name'
    end
    redirect_to(@name)
  end

  # POST /names/1/new_correspondence
  def new_correspondence
    @name_correspondence = NameCorrespondence.new(
      params.require(:name_correspondence).permit(:message, :notify)
    )
    unless @name_correspondence.message.empty?
      @name_correspondence.user = current_user
      @name_correspondence.name = @name
      if @name_correspondence.save
        @name.add_observer(current_user)
        @name.register.try(:unsnooze_curation!)
        flash[:notice] = 'Correspondence recorded'
      else
        flash[:alert] = 'An unexpected error occurred with the correspondence'
      end
    end
    redirect_to(@tutorial || @name)
  end

  # POST /names/1/observe
  def observe
    @name.add_observer(current_user)
    flash[:notice] = 'Email alerts enabled for this name'
    redirect_after_action
  end

  # DELETE /names/1/unobserve
  def unobserve
    @name.remove_observer(current_user)
    flash[:notice] = 'Email alerts disabled for this name'
    redirect_after_action
  end

  # GET /names/1/observe
  #
  # Legacy entry point for links created before +observe+ became a POST.
  # It must never write, because crawlers and link prefetchers follow it
  def observe_legacy
    redirect_to(@name)
  end

  # GET /names/1/unobserve
  #
  # Legacy entry point for the unsubscribe links in notification emails.
  # It must never write, so it only asks for confirmation and the button on
  # that page issues the DELETE
  def unobserve_confirm
    @crumbs = [
      ['Names', names_path], [@name.abbr_name, @name], 'Email alerts'
    ]
  end

  # GET /names/1/quality_checks
  def quality_checks
    @crumbs = [
      ['Names', names_path],
      [@name.abbr_name, @name],
      'Quality Checks'
    ]
    render('quality_checks', layout: !params[:content].present?)
  end

  # GET /names/1/add_paratype_strain?strain=2
  def add_paratype_strain
    @crumbs = [
      ['Names', names_path],
      [@name.abbr_name, @name],
      'Add paratype strain'
    ]
    @strain ||= params[:strain].present? ? Strain.find(params[:strain]) : nil
    @name_paratype ||=
      NameParatype.new(name: @name, nomenclatural_type: @strain)
    redirect_to(@name) unless @strain.present?
  end

  # POST /names/1/add_paratype_strain
  def add_paratype_strain_commit
    par = params.require(:name_paratype)
                .permit(:nomenclatural_type_id, :publication)
    @strain = Strain.find_by(id: par[:nomenclatural_type_id])
    @name_paratype = NameParatype.new(
      name: @name, nomenclatural_type: @strain,
      publication: Publication.by_autocomplete(par[:publication])
    )

    if @name_paratype.save
      redirect_to(@name, notice: 'Paratype was successfully registered')
    else
      render(:add_paratype_strain)
    end
  end

  private

    # Send the user back where the last button was clicked, possibly following
    # +from+
    def redirect_after_action
      from = params[:from].to_s
      if from.present? &&
          from.start_with?('/') &&
          !from.start_with?('//') &&
          RedirectSafely.safe?(from)
        redirect_to(from)
      else
        redirect_back(fallback_location: @name)
      end
    end

    # Use callbacks to share common setup or constraints between actions
    def set_name_and_notifications
      if set_name
        current_user
          &.unseen_notifications
          &.where(notifiable: @name)
          &.update(seen: true)
      end
    end

    def set_name
      @name = Name.find(params[:id])

      if @name&.can_view?(current_user, cookies[:reviewer_token])
        @register = @name.try(:register)
        true
      else
        render 'hidden'
        false
      end
    end

    def set_tutorial
      return if params[:tutorial].blank?
      @tutorial = Tutorial.find(params[:tutorial])
    end

    def authenticate_owner_or_curator!
      unless current_user.try(:curator?) || @name.user?(current_user)
        flash[:alert] = 'User is not the owner of the name'
        redirect_to(@name)
      end
    end

    def authenticate_can_edit_validated!
      unless @name.can_edit_validated?(current_user)
        flash[:alert] = 'User cannot edit this aspect of the name'
        redirect_to(@name)
      end
    end

    def authenticate_can_edit_type!
      unless @name.can_edit_type?(current_user)
        flash[:alert] = 'User cannot edit the nomenclatural type'
        redirect_to(@name)
      end
    end

    def authenticate_can_edit!
      unless @name.can_edit?(current_user)
        flash[:alert] = 'User cannot edit name'
        redirect_to(@name)
      end
    end

    # Never trust parameters from the scary internet, only allow the white list
    # through
    def name_params
      fields = []
      if @name.can_edit_validated?(current_user)
        fields += %i[
          notes ncbi_taxonomy lpsn_url gtdb_accession algaebase_species
          algaebase_taxonomy wikispecies_entry
        ]
        unless @name.type?
          fields += %i[
            nomenclatural_type_type nomenclatural_type_id
            nomenclatural_type_entry
          ]
        end
      end

      if @name.can_edit?(current_user)
        fields += %i[
          name rank description syllabication syllabication_reviewed
          nomenclatural_type_type nomenclatural_type_id nomenclatural_type_entry
          etymology_text register genome_strain
        ] + etymology_pars
      end

      fields << :redirect if current_user.try(:curator?)

      @name_params ||= params.require(:name).permit(*fields.uniq)
    end

    def etymology_pars
      Name.etymology_particles.map do |i|
        Name.etymology_fields.map { |j| :"etymology_#{i}_#{j}" }
      end.flatten
    end

    def change_status(fun, success_msg, *extra_opts)
      if @name.send(fun, *extra_opts)
        flash[:notice] = success_msg
      else
        flash[:alert] = @name.status_alert
      end
      redirect_to(@name)
    rescue ActiveRecord::RecordInvalid => inv
      flash['alert'] =
        'An unexpected error occurred while updating the name: ' +
        inv.record.errors.map { |e| "#{e.attribute} #{e.message}" }.to_sentence
      redirect_to(inv.record)
    end

    def add_automatic_correspondence(message)
      NameCorrespondence.new(
        message: message, notify: '0', automatic: true,
        user: current_user, name: @name
      ).save
    end
end

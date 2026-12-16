class Registers::HistoriesController < ApplicationController
  include HistorySince

  before_action(:set_register)

  # GET /registers/r:abcd/history
  # GET /registers/r:abcd/history?since=2024-01-31
  # GET /registers/r:abcd/history?since=2024-01-31T12:30
  def show
    @since = since_param
    @history = Name::PublicHistory.new(@register.names)
    @versions = @history.versions(page: params[:page], since: @since, by_name: true)
    @crumbs = [
      ['Lists', registers_url], [@register.acc_url, @register], 'History'
    ]
  end

  private

  def set_register
    @register = Register.find_by!(accession: params[:register_accession])
    return if @register.can_view?(current_user, cookies[:reviewer_token])

    flash[:alert] = 'User cannot access register list'
    redirect_to(root_path)
  end
end

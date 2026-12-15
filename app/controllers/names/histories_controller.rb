class Names::HistoriesController < ApplicationController
  include HistorySince

  before_action(:set_name)

  # GET /names/1/history
  # GET /names/1/history?since=2024-01-31
  # GET /names/1/history?since=2024-01-31T12:30
  def show
    @since = since_param
    @history = Name::PublicHistory.new(@name)
    @versions = @history.versions(page: params[:page], since: @since)
    @crumbs = [['Names', names_path], [@name.abbr_name, @name], 'History']
  end

  private

  def set_name
    @name = Name.find(params[:name_id])
    render('names/hidden') unless @name.can_view?(current_user, cookies[:reviewer_token])
  end
end

class Names::HistoriesController < ApplicationController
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

  # A date (2024-01-31) or a date and time (2024-01-31T12:30 or
  # 2024-01-31T12:30:00, optionally ending in Z), always in UTC. A date alone
  # means its start. Anything else is ignored.
  def since_param
    since = params[:since].to_s
    since.match?(/\A\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}(:\d{2})?Z?)?\z/) or return

    Date.iso8601(since) # Time.iso8601 rolls 2024-02-31 over to March
    ActiveSupport::TimeZone['UTC'].iso8601(since.delete_suffix('Z'))
  rescue ArgumentError # Including Date::Error
    nil
  end

  def set_name
    @name = Name.find(params[:name_id])
    render('names/hidden') unless @name.can_view?(current_user, cookies[:reviewer_token])
  end
end

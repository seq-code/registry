# Parse the since parameter of history pages.
module HistorySince
  extend ActiveSupport::Concern

  private

  # A date (2024-01-31) or a date and time (2024-01-31T12:30 or
  # 2024-01-31T12:30:00, optionally ending in Z), always in UTC. A date alone
  # means its start. Anything else is ignored.
  def since_param
    since = params[:since].to_s
    return unless since.match?(/\A\d{4}-\d{2}-\d{2}(T\d{2}:\d{2}(:\d{2})?Z?)?\z/)

    Date.iso8601(since) # Time.iso8601 rolls 2024-02-31 over to March
    ActiveSupport::TimeZone['UTC'].iso8601(since.delete_suffix('Z'))
  rescue ArgumentError # Including Date::Error
    nil
  end
end

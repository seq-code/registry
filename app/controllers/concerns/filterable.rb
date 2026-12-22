# frozen_string_literal: true

# A concern to handle filtering for controllers.
# Usage: Include this concern in your controller and call `apply_filters` on
# your query.
module Filterable
  extend ActiveSupport::Concern

  # Applies filters to a query based on the given filter parameters
  # @param query [ActiveRecord::Relation] The query to filter
  # @param filters [Hash] A hash of filter parameters
  #   (e.g., { rank: 'genus', status: 15 })
  # @return [ActiveRecord::Relation] The filtered query
  def apply_filters(query, filters)
    filters.each do |key, value|
      next if value.nil?
      query = query.where(key => value)
    end
    query
  end

  # Applies sorting to a query based on the given sort parameters
  # @param query [ActiveRecord::Relation] The query to sort
  # @param sort_by [String, nil] The field to sort by
  #   (defaults to params[:sort])
  # @param sort_direction [String, nil] The direction to sort
  #   ('asc' or 'desc')
  # @param sortable [Array, nil] The columns allowed for sorting
  #   (defaults to all columns of the model). Make sure to pass this parameter
  #   if any columns contain sensitive information that can be leaked by sorting
  #   such as password digests
  # @return [ActiveRecord::Relation] The sorted query
  def apply_sort(query, sort_by: nil, sort_direction: nil, sortable: nil)
    unless sortable
      sortable = %w[date] + query.model.column_names
      if query.model.reflect_on_association(:publication_names)
        sortable << 'citations'
      end
    end

    sort_by = (sort_by || params[:sort]).to_s.downcase
    return query unless sort_by.present?

    sort_by = 'date' unless sortable.include?(sort_by)
    sort_direction = (sort_direction || params[:direction]).to_s.downcase
    sort_direction = 'asc' unless %w[asc desc].include?(sort_direction)

    # Handle special sorting cases (e.g., 'citations' for Name model)
    case sort_by
    when 'citations'
      query.left_joins(:publication_names)
           .group(:id)
           .order("COUNT(publication_names.id) #{sort_direction.upcase}")
    when 'date'
      # Use validated_at if available, otherwise fall back to created_at
      if query.model.column_names.include?('validated_at')
        query.order(validated_at: sort_direction)
      else
        query.order(created_at: sort_direction)
      end
    else
      # Default sorting by the given field
      query.order(sort_by => sort_direction)
    end
  end
end

# One row of the chart builder, as the form renders it (§9: a form whose object
# is not a record still goes through TastaturFormBuilder, by way of an
# ActiveModel object like this one).
#
# NEVER SAVED, NEVER PERMITTED. The rows are rendered under their own
# `query_builder` param scope, outside `dashboard_widget[...]`, so the widget's
# `params.expect` cannot see them: the only thing a chart widget stores is the
# query text the builder writes into its `query` field. These exist to be
# clicked, and to be filled back in from a saved query by
# Analytics::Query::Builder.from_query.
class QueryBuilderLine
  include ActiveModel::Model

  attr_accessor :measure, :event, :funnel, :transform, :filter_dimension, :filter_value, :label

  def self.from(line)
    new(**line.to_h)
  end

  def self.blank
    from(Analytics::Query::Builder::Line.blank)
  end
end

# A dashboard widget that draws a chart query (Analytics::Query::Run).
#
# The query is stored as its TEXT, not as a parsed tree: the text is what the
# author wrote or the builder produced, it is what the editor shows back, and
# it is re-parsed on every render so a widget saved under an older version of
# the language is checked against the current one rather than trusted.
#
# The length bound matches Analytics::Query::Parser::MAX_LENGTH, so a row the
# model would refuse cannot be written around it either.
class AddChartWidgets < ActiveRecord::Migration[8.0]
  def up
    add_column :dashboard_widgets, :query, :text

    remove_check_constraint :dashboard_widgets, name: "dashboard_widgets_kind_check"
    add_check_constraint :dashboard_widgets,
                         "kind IN ('stat', 'timeseries', 'breakdown', 'goals', 'funnel', 'chart')",
                         name: "dashboard_widgets_kind_check"
    add_check_constraint :dashboard_widgets, "query IS NULL OR char_length(query) <= 2000",
                         name: "dashboard_widgets_query_length_check"
  end

  def down
    execute "DELETE FROM dashboard_widgets WHERE kind = 'chart'"
    remove_check_constraint :dashboard_widgets, name: "dashboard_widgets_query_length_check"
    remove_check_constraint :dashboard_widgets, name: "dashboard_widgets_kind_check"
    add_check_constraint :dashboard_widgets,
                         "kind IN ('stat', 'timeseries', 'breakdown', 'goals', 'funnel')",
                         name: "dashboard_widgets_kind_check"
    remove_column :dashboard_widgets, :query
  end
end

# A chart query plus the period it runs over. The query's own filters live
# inside it ({country="DE"}), so this takes no `filters` argument: two places to
# filter would be two places to disagree.
class McpChartQueryContract < McpPeriodContract
  json do
    required(:query).filled(:string, max_size?: Analytics::Query::Parser::MAX_LENGTH)
  end
end

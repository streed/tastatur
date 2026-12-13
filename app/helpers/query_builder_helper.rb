module QueryBuilderHelper
  # The chart builder's "Start from" menu: Analytics::Query::Builtins::TEMPLATES,
  # with the ones that need an event offered once per event the site has
  # recorded and the ones that need a funnel once per funnel. The option's
  # value is the finished query, so choosing one is just copying text.
  #
  # Events come from Analytics::KnownValues, which is k-anonymity filtered
  # (§9, §13), so a quiet site may be offered no event templates at all; the
  # free-standing ones are always there.
  TEMPLATE_EVENT_LIMIT = 8

  def chart_template_choices(site, known_values)
    templates = Analytics::Query::Builtins::TEMPLATES
    events = known_values.events.map(&:value).first(TEMPLATE_EVENT_LIMIT)
    funnels = site.funnels.ordered.pluck(:name)

    groups = [["Starting points", templates.reject { |t| t[:needs] }.map { |t| [t[:label], t[:query]] }]]

    templates.select { |t| t[:needs] == :event }.each do |template|
      next if events.empty?

      groups << [template[:label], events.map { |event| [event, Analytics::Query::Builtins.render_template(template, event: event)] }]
    end

    templates.select { |t| t[:needs] == :funnel }.each do |template|
      next if funnels.empty?

      groups << [template[:label], funnels.map { |name| [name, Analytics::Query::Builtins.render_template(template, funnel: name)] }]
    end

    groups
  end

  # The rows a chart widget's editor opens with: its saved query as rows when
  # the builder can represent it exactly, one blank row for a new chart, or
  # nil when the query is beyond the builder and the text is the editor.
  def chart_builder_lines(widget)
    return [QueryBuilderLine.blank] if widget.query.blank?

    Analytics::Query::Builder.from_query(widget.query)&.map { |line| QueryBuilderLine.from(line) }
  end
end

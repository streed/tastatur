# Chart queries

A chart widget stores one string, its query, and draws it on every render.
User documentation is at `/docs#chart-queries`; this is how it is built.

```
text ──Parser──▶ Ast::Program ──Run#check_program──▶ units ──Run#evaluate──▶ Chart
                                     │                              │
                          Builtins, site.funnels        MetricSeries, FunnelTimeseries
```

| Piece | File | Job |
|---|---|---|
| `Analytics::Query::Parser` | `app/lib/analytics/query/parser.rb` | Text to AST. Syntax only, with positions for error messages. |
| `Analytics::Query::Builtins` | `app/lib/analytics/query/builtins.rb` | The one table of metrics, functions, units and templates. The checker, the docs page, the builder and the MCP tool description all read it. |
| `Analytics::Query::Run` | `app/services/analytics/query/run.rb` | Checks names and units, then evaluates. `Run.check` does the check alone (on save, with no event reads). |
| `Analytics::MetricSeries` | `app/services/analytics/metric_series.rb` | visitors / sessions / pageviews / events per bucket for one filter set. Aggregates when unfiltered, raw otherwise. |
| `Analytics::FunnelTimeseries` | `app/services/analytics/funnel_timeseries.rb` | Funnel step counts per bucket of the time each visitor entered. Shares `Analytics::FunnelChain` with `FunnelReport`. |
| `Analytics::Buckets` | `app/lib/analytics/buckets.rb` | The x-axis, extracted from `Timeseries` so every series matches the same buckets. |
| `Analytics::Query::Builder` | `app/lib/analytics/query/builder.rb` | Rows ↔ text for the editor. Mirrored by `query_builder_controller.js`. |
| `QueryChartHelper` | `app/helpers/query_chart_helper.rb` | N-series inline SVG, with gaps for nil, formatted per unit. |

## Rules the design enforces

- **Units.** Every node has one: `unique` (visitors, sessions, funnel counts),
  `count` (pageviews, events), `percent`, `number` or `scalar`. They exist for
  two checks. `cumulative()` accepts only `count`, because CLAUDE.md §8 forbids
  summing distinct counts across buckets. Every series on a chart must be in one
  family (count, percent or number), because a chart has one y-axis.
- **One scan per filter set.** Metrics are fetched per distinct
  `(window, filters)` and cached for the evaluation, so `visitors; pageviews` is
  one query. At most `MAX_SCANS` (12) fetches per query.
- **Windows keep their interval.** `rolling(x, n)` evaluates `x` over a window
  extended `n - 1` buckets back, and `previous(x)` over the preceding window.
  `Analytics::Query::Window` pins the interval, because `Period` would re-derive
  it from the longer span and the buckets would stop lining up.
- **Nothing typed reaches SQL.** Filter keys go through `Analytics::Filters`
  (allowlist plus bound property names), funnels are looked up by name through
  the site and used by id, and every value is a bind.
- **Re-checked on render.** A funnel named in a query can be renamed after the
  save; the widget then shows the error (`WidgetResult` status `:query_error`)
  rather than failing the page.

## Adding a function

1. Add it to `Builtins::FUNCTIONS` (signature and description; the docs page
   and the MCP tool pick it up).
2. Give it a unit rule in `Run#check_call` and an evaluation in
   `Run#evaluate_call`.
3. Specs in `spec/services/analytics/query/run_spec.rb`, for both Success and
   Failure.
4. If the builder should offer it, add it to `Builder::TRANSFORMS` or
   `MEASURES`, to `Builder.line_to_query` / `measure_from`, **and** to
   `query_builder_controller.js#lineToQuery`. `builder_spec.rb` pins the shapes.

require "rails_helper"

# Chart widgets: a dashboard widget whose content is a chart query
# (Analytics::Query::Run), edited through rows that write the query text.
RSpec.describe "Chart widgets", type: :request do
  let(:user) { create(:user) }
  let(:account) { create(:account) }
  let(:site) { create(:site, :receiving, :no_suppression, account: account) }
  let(:dashboard) { create(:dashboard, site: site, name: "Growth") }
  let(:widget) { dashboard.dashboard_widgets.sole }

  before do
    delete_all_events
    create_events(site, count: 3, path: "/a", visitor_prefix: "v", at: 2.days.ago)
    create(:membership, account: account, user: user, role: "owner")
    sign_in user
  end

  def save(query, **extra)
    patch site_dashboard_widget_path(site, dashboard, widget),
          params: { dashboard_widget: { kind: "chart", query: query, **extra } }
  end

  describe "the editor" do
    it "offers the chart kind, the rows, the templates and the query field" do
      get edit_site_dashboard_widget_path(site, dashboard, widget)

      expect(response.body).to include(%(value="chart">Chart</option>))
      expect(response.body).to include('data-controller="query-builder"')
      expect(response.body).to include("Visitors and pageviews") # a template
      expect(response.body).to include("dashboard_widget[query]")
    end

    it "offers a funnel template for each of the site's funnels" do
      create(:funnel, site: site, name: "Checkout")
      get edit_site_dashboard_widget_path(site, dashboard, widget)

      expect(response.body).to include(CGI.escapeHTML('funnel("Checkout")'))
    end

    it "reopens a saved query as the rows that wrote it" do
      widget.update!(kind: "chart", query: "rolling(pageviews{country=\"DE\"}, 7) as \"Smoothed\"")
      get edit_site_dashboard_widget_path(site, dashboard, widget)

      expect(response.body).to include('data-query-builder-detached-value="false"')
      expect(response.body).to match(/<option selected="selected" value="rolling:7">/)
      expect(response.body).to include('value="Smoothed"')
    end

    it "opens a query beyond the rows with the rows detached and the text intact" do
      widget.update!(kind: "chart", query: "pageviews / sessions")
      get edit_site_dashboard_widget_path(site, dashboard, widget)

      expect(response.body).to include('data-query-builder-detached-value="true"')
      expect(response.body).to include("pageviews / sessions")
    end

    # The rows are clicked, never saved: they live outside the widget's params.
    it "ignores the rows when saving" do
      patch site_dashboard_widget_path(site, dashboard, widget), params: {
        dashboard_widget: { kind: "chart", query: "visitors" },
        query_builder: { lines: { "0" => { measure: "pageviews" } } }
      }

      expect(widget.reload.query).to eq("visitors")
    end
  end

  describe "saving" do
    it "stores the query and renders the chart in the widget's frame" do
      save("visitors\npageviews")

      expect(response).to have_http_status(:ok)
      expect(widget.reload).to have_attributes(kind: "chart", query: "visitors\npageviews")
      expect(response.body).to match(/<turbo-frame[^>]*id="widget-#{widget.public_id}"/)
      expect(response.body).to include('data-controller="series-chart"')
    end

    it "refuses a query that does not check out, and says why on the field" do
      save("cumulative(visitors)")

      expect(response).to have_http_status(:unprocessable_content)
      expect(widget.reload.kind).to eq("stat")
      expect(response.body).to include("Query has a problem").and include("cannot total")
    end

    it "refuses an empty query" do
      save("")

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "drops the query when the widget stops being a chart" do
      widget.update!(kind: "chart", query: "visitors")
      patch site_dashboard_widget_path(site, dashboard, widget),
            params: { dashboard_widget: { kind: "stat", metric: "visitors" } }

      expect(widget.reload.query).to be_nil
    end
  end

  describe "rendering" do
    it "explains a query that stopped working since it was saved" do
      funnel = create(:funnel, site: site, name: "Checkout")
      widget.update!(kind: "chart", query: 'funnel("Checkout")')
      funnel.update!(name: "Renamed")

      get site_dashboard_path(site, dashboard)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("This chart's query no longer works")
      expect(response.body).to include("no funnel named")
    end

    it "draws on a shared dashboard too" do
      widget.update!(kind: "chart", query: "visitors as \"People\"")
      link = create(:shared_link, site: site, dashboard: dashboard)
      sign_out user

      get "/share/#{link.slug}"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-controller="series-chart"').and include("People")
    end
  end

  describe "the funnel page" do
    it "charts the funnel over time" do
      funnel = create(:funnel, site: site)

      get site_funnel_path(site, funnel)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Over time").and include('data-controller="series-chart"')
    end
  end
end

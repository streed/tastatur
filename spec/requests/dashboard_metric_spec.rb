require "rails_helper"

# The dashboard's Count switch: Visitors or Pageviews, for the whole page.
RSpec.describe "Dashboard Count switch", type: :request do
  let(:account) { create(:account) }
  let(:user) { create(:user) }
  let!(:membership) { create(:membership, account: account, user: user, role: "owner") }
  let(:site) { create(:site, account: account, k_anonymity_threshold: 0) }

  before do
    sign_in user
    delete_all_events
    # /wide: four people, one page each. /deep: one person, nine pages.
    4.times { |i| create_event(site, path: "/wide", visitor: "w#{i}", at: 1.hour.ago) }
    9.times { create_event(site, path: "/deep", visitor: "d", at: 1.hour.ago) }
  end

  def top_pages
    body = response.body
    %w[/wide /deep].sort_by { |path| body.index(">#{path}<") || body.index(path) }
  end

  it "counts visitors by default, and leaves the default out of every link" do
    get site_path(site)

    expect(top_pages).to eq(%w[/wide /deep])
    expect(response.body).to match(%r{aria-current="true"[^>]*>Visitors</a>})
    expect(response.body).not_to include("metric=visitors")
  end

  it "ranks and counts the panels by pageviews when asked" do
    get site_path(site, metric: "pageviews")

    expect(top_pages).to eq(%w[/deep /wide])
    expect(response.body).to match(%r{aria-current="true"[^>]*>Pageviews</a>})
    expect(response.body).to include(%(<span class="label">Pageviews</span>))
  end

  it "keeps the metric on the period switcher and on drill-down links" do
    get site_path(site, metric: "pageviews")

    expect(response.body).to include(ERB::Util.h(site_path(site, period: "7d", metric: "pageviews")))
    expect(response.body).to include(ERB::Util.h(site_path(site, period: "30d", page: "/deep", metric: "pageviews")))
  end

  it "switches with a whole-page navigation, so the links outside the frame follow" do
    get site_path(site)

    expect(response.body).to match(/data-turbo-frame="_top"[^>]*href="[^"]*metric=pageviews/)
  end

  it "treats anything else as visitors" do
    get site_path(site, metric: "revenue")

    expect(response).to have_http_status(:ok)
    expect(top_pages).to eq(%w[/wide /deep])
  end

  it "calls the volume Events under an event filter" do
    create_event(site, event_name: "Signup", path: "/wide", visitor: "w0", at: 1.hour.ago)
    get site_path(site, event: "Signup", metric: "pageviews")

    expect(response.body).to match(%r{aria-current="true"[^>]*>Events</a>})
  end

  it "is not offered on a public shared dashboard, which takes nothing but the period" do
    link = create(:shared_link, site: site)
    sign_out user

    get shared_dashboard_path(link.slug, metric: "pageviews")

    expect(response.body).not_to include("metric=")
    expect(top_pages).to eq(%w[/wide /deep])
  end
end

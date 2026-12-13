# Read-only dashboards reachable without an account.
#
# This is the highest-risk controller in the application: it is unauthenticated
# and it renders another tenant's statistics. Every defence is therefore
# explicit rather than inherited.
#
#   - It NEVER reads params[:site], an id, or a domain. The only input is an
#     unguessable 143-bit slug, so there is nothing to enumerate and nothing to
#     tamper with. A wrong slug is a 404, indistinguishable from a revoked one.
#
#   - It resolves the site THROUGH the link, so the link is the sole authority
#     on which site is visible. There is no code path here that could be
#     tricked into pairing one tenant's link with another tenant's data.
#
#   - Expiry and password are checked before any query runs.
#
#   - Public dashboards are always held to the site's suppression threshold, and
#     filters are not offered — a filterable public dashboard is a
#     re-identification tool pointed at someone else's audience.
#
# On the session cookie: unlocking a password-protected dashboard sets one. That
# is a first-party cookie on OUR application, set for someone who typed a
# password, and it is unrelated to the promise made about visitors of measured
# sites — nobody's site gets a cookie because of this.
class SharedDashboardsController < ApplicationController
  skip_before_action :authenticate_user!
  skip_after_action :verify_authorized

  layout "public_dashboard"

  before_action :set_shared_link
  before_action :require_unlock, only: :show

  def show
    @site = @shared_link.site
    @period = Analytics::Period.parse(params[:period], site: @site)

    # Filters are deliberately not honoured here. See the class comment.
    #
    # A link can point at a custom dashboard, in which case that dashboard's
    # widgets are exactly what the link exposes — no more. The filters those
    # widgets carry were saved by the dashboard's AUTHOR, which is the opposite
    # of a viewer-supplied filter: Dashboards::Render takes no filter input at
    # all, so the no-viewer-filters rule holds by construction. k-anonymity
    # applies to every breakdown widget, exactly as it does one branch down.
    # Counts over time (timeseries, funnel and chart widgets) are not
    # suppressed per bucket, here or on the default dashboard; the /privacy
    # claim is about breakdown rows. Filters on those widgets are the
    # author's, so what they narrow to is the author's choice to publish.
    if (dashboard = @shared_link.dashboard)
      @report = Dashboards::Render.call(dashboard: dashboard, period: @period).value!
      @shared_link.record_view!
      return render :custom
    end

    @report = Analytics::Dashboard.call(site: @site, period: @period).value!
    @shared_link.record_view!
  end

  def unlock
    if @shared_link.authenticate_password(params[:password].to_s)
      session[unlock_key] = true
      redirect_to shared_dashboard_path(@shared_link.slug)
    else
      # NO SLEEP HERE, AND THE ONE THAT USED TO BE HERE WAS COUNTERPRODUCTIVE.
      #
      # It was a `sleep 0.5` meant as a constant-ish delay. But
      # `authenticate_password` is bcrypt, which already spends far longer than
      # that and already spends it evenly — so the sleep bought no timing
      # property that was not already there, and it bought it by parking a Puma
      # thread. On an unauthenticated endpoint anyone can reach, half a second
      # of held thread per wrong guess is a lever pointed at the server rather
      # than at the attacker.
      #
      # Rack::Attack is the control, and its key is now (slug, client) rather
      # than the slug alone — see the note there for why the slug alone let one
      # attacker lock the real audience out of somebody's dashboard.
      redirect_to shared_dashboard_path(@shared_link.slug), alert: "Incorrect password."
    end
  end

  private

  def set_shared_link
    @shared_link = SharedLink.find_by!(slug: params[:slug])
    # An expired link is a 404 rather than a 403: distinguishing them tells an
    # anonymous caller that the slug was once valid.
    raise ActiveRecord::RecordNotFound if @shared_link.expired?
  end

  def require_unlock
    return unless @shared_link.password_protected?
    return if session[unlock_key]

    render :locked, status: :unauthorized
  end

  def unlock_key
    "shared_link_#{@shared_link.id}_unlocked"
  end
end

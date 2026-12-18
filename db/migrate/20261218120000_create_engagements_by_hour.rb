# Engagement rows per site per hour, so the custom-event and usage totals read
# out of events_by_hour can leave them out.
#
# WHY A SECOND AGGREGATE RATHER THAN A CHANGED ONE.
#
# The engagement beacon (Event::ENGAGEMENT) is stored as a row in `events`, and
# events_by_hour.custom_events is `COUNT(*) FILTER (WHERE event_name <> 'pageview')`,
# so it counts them. The clean fix would be to redefine that column, but a
# continuous aggregate cannot be altered, only dropped and re-created, and
# events_by_hour keeps five years while the raw events it would be rebuilt from
# keep at most 790 days. Re-creating it would erase every hourly bucket older
# than that, which is the long-range history the aggregate exists to keep.
#
# So events_by_hour is left exactly as it is, and the readers that report
# custom_events (Analytics::MetricSeries, Analytics::SiteTotals,
# Billing::ReconcileUsage) subtract this one. It holds no identifiers, so it
# keeps events_by_hour's five years and refreshes on the same schedule.
#
# No engagement row exists before this migration, so the subtraction is exactly
# zero for all of history and nothing already reported changes.
class CreateEngagementsByHour < ActiveRecord::Migration[8.1]
  # CREATE MATERIALIZED VIEW ... WITH DATA and refresh_continuous_aggregate()
  # both refuse to run inside a transaction. See .claude/rules/timescaledb.md.
  disable_ddl_transaction!

  def up
    execute <<~SQL
      CREATE MATERIALIZED VIEW IF NOT EXISTS engagements_by_hour
      WITH (timescaledb.continuous) AS
      SELECT
        time_bucket(INTERVAL '1 hour', occurred_at) AS bucket,
        site_id,
        COUNT(*) AS engagements
      FROM events
      WHERE event_name = '$engagement'
      GROUP BY 1, 2
      WITH NO DATA;
    SQL

    # Real-time, like events_by_hour, or the subtraction would lag the thing it
    # is subtracted from by up to the end offset.
    execute "ALTER MATERIALIZED VIEW engagements_by_hour SET (timescaledb.materialized_only = false);"

    # Materialise before the policy is added, for the reason given in
    # CreateAnalyticsAggregates: a policy added first starts a refresh that
    # collides with this one.
    execute "CALL refresh_continuous_aggregate('engagements_by_hour', NULL, NULL);"

    execute <<~SQL
      SELECT add_continuous_aggregate_policy('engagements_by_hour',
        start_offset      => INTERVAL '3 days',
        end_offset        => INTERVAL '1 hour',
        schedule_interval => INTERVAL '5 minutes',
        if_not_exists     => true
      );
    SQL

    execute <<~SQL
      SELECT add_retention_policy('engagements_by_hour', drop_after => INTERVAL '5 years', if_not_exists => true);
    SQL
  end

  def down
    execute "DROP MATERIALIZED VIEW IF EXISTS engagements_by_hour CASCADE;"
  end
end

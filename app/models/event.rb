class Event < ApplicationRecord
  # The events hypertable has no primary key: TimescaleDB requires any unique
  # index to include the partitioning column, and there is no reason to give an
  # analytics event a durable identity. Tell ActiveRecord so it does not invent
  # an `id` column.
  self.primary_key = nil

  # With no primary key, ActiveRecord has nothing to order `first`/`last` by
  # and raises MissingRequiredOrderError. The partitioning column is the
  # natural ordering for a timeseries table anyway.
  self.implicit_order_column = "occurred_at"

  PAGEVIEW = "pageview".freeze

  # Sent by t.js when the page is hidden or closed: "the visitor was still here
  # until now". It exists for one reason, visit duration. Duration is the span
  # from a session's first row to its last, and before this the last row was
  # the last pageview, so the final page of every visit counted as 0s and a
  # one-page visit always lasted 0s. An engagement row moves the end of the
  # session to the moment the visitor actually left.
  #
  # It is NOT a custom event, and nothing that counts custom events may count
  # it: not the events panel, goals, funnels, Journeys, realtime, the events
  # series, or the account's quota. Every such place excludes it with
  # CUSTOM_SQL below, and the `$` keeps it from colliding with a name a
  # customer already sends. See docs/architecture/ingest.md, "Engagement".
  ENGAGEMENT = "$engagement".freeze

  # "A custom event", as SQL. Written as two inequalities rather than NOT IN so
  # the planner can still prove `event_name <> 'pageview'` and use the partial
  # index Analytics::Dashboard relies on.
  def self.custom_sql(table = nil)
    column = table ? "#{table}.event_name" : "event_name"
    "#{column} <> '#{PAGEVIEW}' AND #{column} <> '#{ENGAGEMENT}'"
  end
  DEVICE_TYPES = %w[desktop mobile tablet].freeze
  SCREEN_CLASSES = %w[xs sm md lg xl].freeze

  belongs_to :site

  # Writes go through Ingest::WriteBuffer, which issues batched multi-row
  # INSERTs. Creating events one at a time through ActiveRecord would be an
  # order of magnitude slower and is never what you want.
  def readonly?
    true
  end

  scope :pageviews, -> { where(event_name: PAGEVIEW) }
  scope :custom, -> { where.not(event_name: [PAGEVIEW, ENGAGEMENT]) }
  scope :for_site, ->(site) { where(site_id: site.id) }
  scope :between, ->(from, to) { where(occurred_at: from...to) }
  # Not `entries` — ActiveRecord::Relation already defines that method, and
  # Rails raises rather than letting a scope shadow it.
  scope :session_entries, -> { where(is_entry: true) }

  # Aggregate-backed reads. These are plain SQL views from ActiveRecord's point
  # of view; each is a TimescaleDB continuous aggregate. See
  # db/migrate/*_create_analytics_aggregates.rb for why only these three exist.
  class ByHour < ApplicationRecord
    self.table_name = "events_by_hour"
    self.primary_key = nil
    def readonly? = true
  end

  class VisitorDay < ApplicationRecord
    self.table_name = "visitor_days"
    self.primary_key = nil
    def readonly? = true
  end

  class SessionDay < ApplicationRecord
    self.table_name = "session_days"
    self.primary_key = nil
    def readonly? = true
  end
end

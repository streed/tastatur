Sidekiq.configure_server do |config|
  config.redis = { url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0") }
  config.concurrency = Integer(ENV.fetch("SIDEKIQ_CONCURRENCY", 5))

  config.on(:startup) do
    # A job with no cron entry is a job that never runs — the exact failure
    # spec/jobs/queue_names_spec.rb exists to prevent. `Tastatur.cron_schedule` is
    # also what that spec reads, so the two cannot drift.
    #
    # The sync also REMOVES entries the file no longer lists; see the service for
    # why that cannot be left to sidekiq-cron.
    case SyncCronSchedule.call
    # The splat is needed: dry-monads deconstructs an Array value into its elements.
    in Dry::Monads::Result::Success(*removed)
      config.logger.info("Removed orphaned cron entries: #{removed.join(", ")}") if removed.any?
    in Dry::Monads::Result::Failure(reason)
      raise "Cron schedule not synced: #{reason.inspect}"
    end
  end
end

Sidekiq.configure_client do |config|
  config.redis = { url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0") }
end

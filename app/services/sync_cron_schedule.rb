# Makes the cron entries in Redis match config/schedule.yml.
#
# THE FILE IS NOT THE SCHEDULE, REDIS IS. sidekiq-cron persists every entry it is
# given, so deleting a job and its YAML entry removes it from the repository and
# leaves it firing in production against a class that no longer exists. That is
# how `RotateVisitorSaltJob`, deleted in 3b53ba3, went on raising `NameError:
# uninitialized constant RotateVisitorSaltJob` for months.
#
# WHY `load_from_hash!` ALONE IS NOT ENOUGH. It only destroys entries marked
# `source: "schedule"`, and an entry loaded without that option is marked
# "dynamic". Ours were loaded that way, so the bang pruned nothing, and the
# orphans already in Redis stay "dynamic" forever. This application creates no
# cron entries at runtime, so anything the file does not name is an orphan,
# whatever it is marked.
class SyncCronSchedule < ApplicationService
  def initialize(schedule: Tastatur.cron_schedule)
    @schedule = schedule
  end

  # Success holds the names of the entries removed.
  def call
    # Empty means the file was not read, which is a deploy accident rather than
    # an instruction to stop running cron.
    return Failure(:empty_schedule) if @schedule.empty?

    removed = remove_orphans
    errors = Sidekiq::Cron::Job.load_from_hash(@schedule, source: "schedule")
    return Failure(invalid_entries: errors) if errors.any?

    Success(removed)
  end

  private

  def remove_orphans
    orphans = Sidekiq::Cron::Job.all("*").reject { |job| @schedule.key?(job.name) }
    orphans.each { |job| Sidekiq::Cron::Job.destroy(job.name, job.namespace) }
    orphans.map(&:name)
  end
end

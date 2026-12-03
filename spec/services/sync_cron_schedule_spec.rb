require "rails_helper"

# Runs against the test Redis, because the bug this guards against lived there:
# the right-looking call raised nothing and removed nothing.
RSpec.describe SyncCronSchedule do
  let(:schedule) { Tastatur.cron_schedule }

  before { Sidekiq::Cron::Job.destroy_all! }
  after { Sidekiq::Cron::Job.destroy_all! }

  def names = Sidekiq::Cron::Job.all("*").map(&:name)

  def orphan(**options)
    Sidekiq::Cron::Job.load_from_hash(
      { "rotate_visitor_salt" => { "cron" => "7 4 * * *", "class" => "RotateVisitorSaltJob" } },
      options
    )
  end

  it "loads every entry in the schedule" do
    expect(described_class.call).to be_success
    expect(names).to match_array(schedule.keys)
    expect(Sidekiq::Cron::Job.all("*").map(&:source).uniq).to eq([ "schedule" ])
  end

  # "dynamic" is what production holds: the old initializer saved everything so.
  [ "dynamic", "schedule" ].each do |source|
    it "removes a #{source} entry that the schedule no longer lists" do
      orphan(source: source)

      result = described_class.call

      expect(result.value!).to eq([ "rotate_visitor_salt" ])
      expect(names).to match_array(schedule.keys)
    end
  end

  it "leaves Redis alone when the schedule is empty" do
    orphan

    expect(described_class.call(schedule: {}).failure).to eq(:empty_schedule)
    expect(names).to eq([ "rotate_visitor_salt" ])
  end

  it "reports an entry sidekiq-cron rejects" do
    result = described_class.call(schedule: { "broken" => { "cron" => "nonsense", "class" => "FlushEventBufferJob" } })

    expect(result.failure[:invalid_entries]).to have_key("broken")
  end
end

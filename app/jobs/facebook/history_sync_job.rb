# Runs one step of Facebook::HistorySyncService, then queues the next one until the inbox history is copied.
class Facebook::HistorySyncJob < ApplicationJob
  queue_as :low

  NEXT_STEP_DELAY = 2.seconds
  RETRY_WAIT = 10.minutes
  MAX_ATTEMPTS = 30
  TRANSIENT_ERRORS = [Facebook::HistorySyncService::RateLimited, Koala::Facebook::ServerError, Faraday::Error].freeze

  # Rate limits, Meta outages and dropped connections pass by: wait and retry, then give up visibly instead of hanging on "running".
  retry_on(*TRANSIENT_ERRORS, wait: RETRY_WAIT, attempts: MAX_ATTEMPTS) do |job, error|
    InboxHistorySync.find_by(id: job.arguments.first)&.update!(status: :failed, error_message: error.message, finished_at: Time.current)
  end

  def perform(sync_id)
    sync = InboxHistorySync.find_by(id: sync_id)
    return if sync.blank? || !sync.running?

    self.class.set(wait: NEXT_STEP_DELAY).perform_later(sync.id) if Facebook::HistorySyncService.new(sync).perform
  end
end

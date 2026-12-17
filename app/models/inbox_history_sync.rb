# == Schema Information
#
# Table name: inbox_history_syncs
#
#  id                      :bigint           not null, primary key
#  cursor                  :string
#  error_message           :string
#  failed_conversations    :integer          default(0), not null
#  finished_at             :datetime
#  imported_messages       :integer          default(0), not null
#  processed_conversations :integer          default(0), not null
#  started_at              :datetime
#  status                  :integer          default("queued"), not null
#  total_conversations     :integer
#  created_at              :datetime         not null
#  updated_at              :datetime         not null
#  account_id              :integer          not null
#  inbox_id                :integer          not null
#
# Indexes
#
#  index_inbox_history_syncs_on_account_id  (account_id)
#  index_inbox_history_syncs_on_inbox_id    (inbox_id) UNIQUE
#
# Progress of copying a page's older conversations from Meta into an inbox. One row per inbox, rewritten on each run.
class InboxHistorySync < ApplicationRecord
  belongs_to :account
  belongs_to :inbox

  enum :status, { queued: 0, counting: 1, importing: 2, completed: 3, failed: 4 }

  validates :inbox_id, uniqueness: true

  RUNNING_STATUSES = %w[queued counting importing].freeze

  def self.start_for(inbox)
    sync = find_or_initialize_by(inbox_id: inbox.id)
    return sync if sync.persisted? && sync.running?

    sync.update!(
      account_id: inbox.account_id, status: :queued, total_conversations: nil, processed_conversations: 0, failed_conversations: 0,
      imported_messages: 0, cursor: nil, error_message: nil, started_at: Time.current, finished_at: nil
    )
    Facebook::HistorySyncJob.perform_later(sync.id)
    sync
  end

  def running?
    RUNNING_STATUSES.include?(status)
  end

  # nil while Meta's conversations are still being counted: the total is not known yet, so the UI shows a spinner.
  # Only a finished run reports 100, so a slow last batch never shows a full bar early.
  def progress_percent
    return 100 if completed?
    return nil unless importing? || failed?
    return 0 if total_conversations.to_i.zero?

    [processed_conversations * 100 / total_conversations, 99].min
  end
end

require 'rails_helper'

RSpec.describe InboxHistorySync do
  # The page factory subscribes to Messenger on create; these specs do not call Meta.
  before do
    allow(Facebook::Messenger::Subscriptions).to receive(:subscribe).and_return(true)
    allow(Facebook::Messenger::Subscriptions).to receive(:unsubscribe).and_return(true)
  end

  let(:channel) { create(:channel_facebook_page) }
  let(:inbox) { channel.inbox }

  describe 'when its inbox is deleted' do
    it 'is deleted with it' do
      described_class.start_for(inbox)

      expect { inbox.destroy! }.to change(described_class, :count).by(-1)
    end
  end

  describe '.start_for' do
    it 'queues the first step and reports a fresh run' do
      sync = nil
      expect { sync = described_class.start_for(inbox) }.to have_enqueued_job(Facebook::HistorySyncJob)

      expect(sync).to be_queued
      expect(sync.account_id).to eq(inbox.account_id)
      expect(sync.started_at).to be_present
    end

    it 'does not start a second run while one is going' do
      described_class.start_for(inbox).importing!

      expect { described_class.start_for(inbox) }.not_to have_enqueued_job(Facebook::HistorySyncJob)
      expect(described_class.where(inbox_id: inbox.id).count).to eq(1)
    end

    it 'restarts a finished run from zero' do
      sync = described_class.start_for(inbox)
      sync.update!(status: :failed, processed_conversations: 7, imported_messages: 90, error_message: 'boom', cursor: 'abc')

      described_class.start_for(inbox)

      expect(sync.reload).to have_attributes(status: 'queued', processed_conversations: 0, imported_messages: 0, error_message: nil, cursor: nil)
    end
  end

  describe '#progress_percent' do
    subject(:sync) { described_class.new(account_id: inbox.account_id, inbox_id: inbox.id, total_conversations: 40, processed_conversations: 10) }

    it 'is unknown until Meta\'s conversations are counted' do
      sync.status = :counting
      expect(sync.progress_percent).to be_nil
    end

    it 'is processed over total while importing' do
      sync.status = :importing
      expect(sync.progress_percent).to eq(25)
    end

    it 'never reaches 100 before the run is completed' do
      sync.assign_attributes(status: :importing, processed_conversations: 40)
      expect(sync.progress_percent).to eq(99)
    end

    it 'is 100 when completed, even for a page with no conversations' do
      sync.assign_attributes(status: :completed, total_conversations: 0, processed_conversations: 0)
      expect(sync.progress_percent).to eq(100)
    end

    it 'is 0 while importing a total of zero' do
      sync.assign_attributes(status: :importing, total_conversations: 0, processed_conversations: 0)
      expect(sync.progress_percent).to eq(0)
    end
  end
end

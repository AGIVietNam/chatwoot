require 'rails_helper'

RSpec.describe 'Inbox history sync API', type: :request do
  # The page factory subscribes to Messenger on create; these specs do not call Meta.
  before do
    allow(Facebook::Messenger::Subscriptions).to receive(:subscribe).and_return(true)
    allow(Facebook::Messenger::Subscriptions).to receive(:unsubscribe).and_return(true)
  end

  let(:account) { create(:account) }
  let(:admin) { create(:user, account: account, role: :administrator) }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:channel) { create(:channel_facebook_page, account: account) }
  let(:inbox) { create(:inbox, channel: channel, account: account) }
  let(:url) { "/api/v1/accounts/#{account.id}/inboxes/#{inbox.id}/history_sync" }

  describe 'GET /api/v1/accounts/{account.id}/inboxes/{inbox.id}/history_sync' do
    before { create(:inbox_member, user: agent, inbox: inbox) }

    it 'says not_started for an inbox that never ran a sync' do
      get url, headers: agent.create_new_auth_token, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include('status' => 'not_started', 'progress_percent' => nil, 'processed_conversations' => 0)
    end

    it 'reports the percentage and counters of a running sync' do
      InboxHistorySync.start_for(inbox).update!(status: :importing, total_conversations: 40, processed_conversations: 10, imported_messages: 123)

      get url, headers: agent.create_new_auth_token, as: :json

      expect(response.parsed_body).to include(
        'status' => 'importing', 'progress_percent' => 25, 'total_conversations' => 40, 'processed_conversations' => 10, 'imported_messages' => 123
      )
    end

    it 'is not available for inboxes of other channels' do
      widget_inbox = create(:channel_widget, account: account).inbox

      get "/api/v1/accounts/#{account.id}/inboxes/#{widget_inbox.id}/history_sync", headers: admin.create_new_auth_token, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end

    it 'requires a login' do
      get url, as: :json

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'POST /api/v1/accounts/{account.id}/inboxes/{inbox.id}/history_sync' do
    it 'starts the copy for an administrator' do
      expect { post url, headers: admin.create_new_auth_token, as: :json }.to have_enqueued_job(Facebook::HistorySyncJob)

      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body['status']).to eq('queued')
    end

    it 'does not start a second copy while one is running' do
      InboxHistorySync.start_for(inbox).importing!

      expect { post url, headers: admin.create_new_auth_token, as: :json }.not_to have_enqueued_job(Facebook::HistorySyncJob)
      expect(response.parsed_body['status']).to eq('importing')
    end

    it 'rejects an agent' do
      create(:inbox_member, user: agent, inbox: inbox)

      expect { post url, headers: agent.create_new_auth_token, as: :json }.not_to have_enqueued_job(Facebook::HistorySyncJob)
      expect(response).to have_http_status(:unauthorized)
    end
  end
end

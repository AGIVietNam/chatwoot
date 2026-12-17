require 'rails_helper'

RSpec.describe Facebook::HistorySyncJob do
  # The page factory subscribes to Messenger on create; these specs do not call Meta.
  before do
    allow(Facebook::Messenger::Subscriptions).to receive(:subscribe).and_return(true)
    allow(Facebook::Messenger::Subscriptions).to receive(:unsubscribe).and_return(true)
  end

  let(:sync) { InboxHistorySync.start_for(create(:channel_facebook_page).inbox) }

  it 'queues the next step while the service has more to do' do
    allow(Facebook::HistorySyncService).to receive(:new).with(sync).and_return(instance_double(Facebook::HistorySyncService, perform: true))

    expect { described_class.perform_now(sync.id) }.to have_enqueued_job(described_class).with(sync.id)
  end

  it 'stops when the copy is finished' do
    allow(Facebook::HistorySyncService).to receive(:new).with(sync).and_return(instance_double(Facebook::HistorySyncService, perform: false))

    expect { described_class.perform_now(sync.id) }.not_to have_enqueued_job(described_class)
  end

  it 'ignores a run that was deleted or already ended' do
    sync.completed!
    expect(Facebook::HistorySyncService).not_to receive(:new)

    described_class.perform_now(sync.id)
    described_class.perform_now(0)
  end

  it 'retries later while Meta rate limits or the connection drops' do
    allow(Facebook::HistorySyncService).to receive(:new).and_raise(Faraday::ConnectionFailed, 'connection refused')

    expect { described_class.perform_now(sync.id) }.to have_enqueued_job(described_class).with(sync.id)
    expect(sync.reload).to be_queued
  end

  it 'marks the run failed once the retries are used up, so the UI stops saying it is running' do
    allow(Facebook::HistorySyncService).to receive(:new).and_raise(Facebook::HistorySyncService::RateLimited, 'too many calls')
    job = described_class.new(sync.id)
    job.exception_executions[described_class::TRANSIENT_ERRORS.to_s] = described_class::MAX_ATTEMPTS - 1

    expect { job.perform_now }.not_to have_enqueued_job(described_class)

    expect(sync.reload).to have_attributes(status: 'failed', error_message: 'too many calls')
  end
end

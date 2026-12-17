require 'rails_helper'

describe Facebook::HistorySyncService do
  # Stands in for Koala's paged result: a list that knows its cursor and whether Meta has a next page.
  let(:page_class) do
    Struct.new(:items, :after, :more) do
      include Enumerable

      def each(&)
        items.each(&)
      end

      def size
        items.size
      end

      # Koala's page is an Array: to_a is the list itself, not the struct members.
      def to_a
        items
      end

      def paging
        more ? { 'cursors' => { 'after' => after }, 'next' => 'https://graph.facebook.com/next' } : {}
      end

      def next_page
        nil
      end
    end
  end
  let(:api) { instance_double(Koala::Facebook::API) }
  let(:channel) { create(:channel_facebook_page, page_id: 'PAGE1') }
  let(:inbox) { channel.inbox }
  let(:sync) { InboxHistorySync.start_for(inbox) }

  let(:conversation_one) { { 'id' => 't_1', 'participants' => { 'data' => [{ 'id' => 'PAGE1' }, { 'id' => 'PSID1', 'name' => 'Lan' }] } } }
  let(:conversation_two) { { 'id' => 't_2', 'participants' => { 'data' => [{ 'id' => 'PAGE1' }, { 'id' => 'PSID2', 'name' => 'Minh' }] } } }
  let(:messages_one) do
    [{ 'id' => 'm_1', 'created_time' => '2026-01-05T03:00:00+0000', 'from' => { 'id' => 'PSID1' }, 'message' => 'Hi' }]
  end
  let(:messages_two) do
    [{ 'id' => 'm_2', 'created_time' => '2026-01-06T03:00:00+0000', 'from' => { 'id' => 'PSID2' }, 'message' => 'Hello' },
     { 'id' => 'm_3', 'created_time' => '2026-01-06T03:01:00+0000', 'from' => { 'id' => 'PAGE1' }, 'message' => 'Yes?' }]
  end

  before do
    allow(Facebook::Messenger::Subscriptions).to receive(:subscribe).and_return(true)
    allow(Facebook::Messenger::Subscriptions).to receive(:unsubscribe).and_return(true)
    allow(Koala::Facebook::API).to receive(:new).and_return(api)
    allow(api).to receive(:get_connections).with('t_1', 'messages', anything).and_return(page_class.new(messages_one, nil, false))
    allow(api).to receive(:get_connections).with('t_2', 'messages', anything).and_return(page_class.new(messages_two, nil, false))
  end

  def stub_conversation_pages(by_fields)
    allow(api).to receive(:get_connections).with('PAGE1', 'conversations', hash_including(platform: 'messenger')) do |_id, _name, params|
      by_fields.fetch([params[:fields], params[:after]])
    end
  end

  def run_steps(count)
    count.times { described_class.new(sync.reload).perform }
    sync.reload
  end

  context 'with two pages of conversations' do
    before do
      stub_conversation_pages(
        ['id', nil] => page_class.new([{ 'id' => 't_1' }], 'c1', true),
        %w[id c1] => page_class.new([{ 'id' => 't_2' }], nil, false),
        ['id,participants', nil] => page_class.new([conversation_one], 'c1', true),
        ['id,participants', 'c1'] => page_class.new([conversation_two], nil, false)
      )
    end

    it 'counts the conversations first, with the percentage still unknown' do
      expect(described_class.new(sync).perform).to be(true)

      expect(sync.reload).to have_attributes(status: 'counting', total_conversations: 1, cursor: 'c1')
      expect(sync.progress_percent).to be_nil
    end

    it 'starts importing from the beginning once everything is counted' do
      run_steps(2)

      expect(sync).to have_attributes(status: 'importing', total_conversations: 2, cursor: nil)
      expect(sync.progress_percent).to eq(0)
    end

    it 'imports page by page and reports the percentage after each page' do
      run_steps(3)

      expect(sync).to have_attributes(processed_conversations: 1, imported_messages: 1, cursor: 'c1')
      expect(sync.progress_percent).to eq(50)
    end

    it 'completes with every message stored oldest first' do
      expect(described_class.new(run_steps(3)).perform).to be(false)

      expect(sync.reload).to have_attributes(status: 'completed', processed_conversations: 2, imported_messages: 3, failed_conversations: 0)
      expect(sync.progress_percent).to eq(100)
      expect(inbox.messages.order(:created_at).pluck(:content)).to eq(%w[Hi Hello Yes?])
    end
  end

  it 'finishes at once for a page with no conversations' do
    stub_conversation_pages(['id', nil] => page_class.new([], nil, false), ['id,participants', nil] => page_class.new([], nil, false))

    described_class.new(sync).perform
    expect(described_class.new(sync.reload).perform).to be(false)

    expect(sync.reload).to have_attributes(status: 'completed', total_conversations: 0, processed_conversations: 0)
  end

  it 'counts a broken conversation as failed and keeps going' do
    stub_conversation_pages(
      ['id', nil] => page_class.new([{ 'id' => 't_1' }, { 'id' => 't_2' }], nil, false),
      ['id,participants', nil] => page_class.new([conversation_one, conversation_two], nil, false)
    )
    allow(api).to receive(:get_connections).with('t_1', 'messages', anything).and_raise(StandardError, 'bad thread')

    2.times { described_class.new(sync.reload).perform }
    described_class.new(sync.reload).perform

    expect(sync.reload).to have_attributes(status: 'completed', processed_conversations: 2, failed_conversations: 1, imported_messages: 2)
  end

  it 'asks to be retried later when Meta rate limits the page' do
    error = Koala::Facebook::ClientError.new(400, '', { 'code' => 80_006, 'message' => 'too many calls' })
    allow(api).to receive(:get_connections).with('PAGE1', 'conversations', anything).and_raise(error)

    expect { described_class.new(sync).perform }.to raise_error(described_class::RateLimited)
    expect(sync.reload).to be_counting
  end

  it 'fails the run and flags the inbox when the page token no longer works' do
    error = Koala::Facebook::AuthenticationError.new(400, '', { 'code' => 190, 'message' => 'expired' })
    allow(api).to receive(:get_connections).with('PAGE1', 'conversations', anything).and_raise(error)
    allow(channel).to receive(:authorization_error!)
    allow(sync.inbox).to receive(:channel).and_return(channel)

    expect(described_class.new(sync).perform).to be(false)

    expect(sync.reload).to have_attributes(status: 'failed', error_message: a_string_including('Reconnect'))
    expect(channel).to have_received(:authorization_error!)
  end

  it 'does nothing for a run that is not going' do
    sync.completed!

    expect(described_class.new(sync).perform).to be(false)
    expect(api).not_to have_received(:get_connections)
  end
end

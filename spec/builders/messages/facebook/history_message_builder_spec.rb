require 'rails_helper'

describe Messages::Facebook::HistoryMessageBuilder do
  subject(:builder) { described_class.new(inbox, customer) }

  # The page factory subscribes to Messenger on create; these specs do not call Meta.
  before do
    allow(Facebook::Messenger::Subscriptions).to receive(:subscribe).and_return(true)
    allow(Facebook::Messenger::Subscriptions).to receive(:unsubscribe).and_return(true)
  end

  let(:channel) { create(:channel_facebook_page, page_id: 'PAGE1') }
  let(:inbox) { channel.inbox }
  let(:customer) { { 'id' => 'PSID9', 'name' => 'Lan Nguyen' } }
  let(:older) { { 'id' => 'm_1', 'created_time' => '2026-01-05T03:00:00+0000', 'from' => { 'id' => 'PSID9' }, 'message' => 'Hi, price?' } }
  let(:reply) { { 'id' => 'm_2', 'created_time' => '2026-01-05T03:05:00+0000', 'from' => { 'id' => 'PAGE1' }, 'message' => '2.5M per person' } }

  it 'stores both sides with Meta\'s timestamps, oldest first, in one resolved history conversation' do
    expect(builder.import([reply, older])).to eq(2)

    conversation = inbox.conversations.sole
    first, second = conversation.messages.order(:created_at).to_a
    expect(conversation).to be_resolved
    expect(conversation.created_at).to eq(Time.zone.parse('2026-01-05T03:00:00Z'))
    expect(inbox.contacts.sole.name).to eq('Lan Nguyen')
    expect(first).to have_attributes(
      content: 'Hi, price?', message_type: 'incoming', source_id: 'm_1', created_at: Time.zone.parse('2026-01-05T03:00:00Z')
    )
    expect(second).to have_attributes(content: '2.5M per person', message_type: 'outgoing', source_id: 'm_2')
    expect(second.content_attributes).to include('external_echo' => true)
  end

  it 'dates the history conversation by its newest message and leaves nobody waiting' do
    builder.import([older, reply])

    expect(inbox.conversations.sole).to have_attributes(
      last_activity_at: Time.zone.parse('2026-01-05T03:05:00Z'), last_message_at: Time.zone.parse('2026-01-05T03:05:00Z'), waiting_since: nil
    )
  end

  it 'leaves nothing unread in a history conversation' do
    builder.import([older, reply])

    conversation = inbox.conversations.sole
    expect(conversation.agent_last_seen_at).to eq(Time.zone.parse('2026-01-05T03:05:00Z'))
    expect(conversation.unread_incoming_messages).to be_empty
  end

  it 'skips messages that are already stored, so a rerun adds nothing' do
    builder.import([older, reply])

    expect(described_class.new(inbox, customer).import([older, reply])).to eq(0)
    expect(inbox.messages.count).to eq(2)
  end

  it 'puts older messages into the customer\'s newest conversation instead of opening another one' do
    contact_inbox = ContactInboxWithContactBuilder.new(source_id: 'PSID9', inbox: inbox, contact_attributes: { name: 'Lan Nguyen' }).perform
    live = create(:conversation, account: inbox.account, inbox: inbox, contact_inbox: contact_inbox, contact: contact_inbox.contact)

    live_activity = live.reload.last_activity_at

    builder.import([older])

    expect(inbox.conversations.pluck(:id)).to eq([live.id])
    expect(live.messages.pluck(:content)).to eq(['Hi, price?'])
    expect(live.reload).not_to be_resolved
    expect(live.last_activity_at).to eq(live_activity)
  end

  it 'ignores entries that cannot be shown: no id, no sender, nothing to display' do
    empty = { 'id' => 'm_3', 'created_time' => '2026-01-05T03:10:00+0000', 'from' => { 'id' => 'PSID9' } }
    no_sender = { 'id' => 'm_4', 'created_time' => '2026-01-05T03:11:00+0000', 'message' => 'orphan' }

    expect(builder.import([empty, no_sender, { 'message' => 'no id' }])).to eq(0)
    expect(inbox.conversations.count).to eq(0)
  end

  it 'keeps the message when its file can no longer be downloaded' do
    allow(Down).to receive(:download).and_raise(Down::NotFound)
    photo = older.merge('attachments' => { 'data' => [{ 'image_data' => { 'url' => 'https://cdn.example/a.jpg' } }] })

    expect(builder.import([photo])).to eq(1)

    message = inbox.messages.sole
    expect(message.attachments.sole).to have_attributes(file_type: 'image', external_url: 'https://cdn.example/a.jpg')
    expect(message.attachments.sole.file).not_to be_attached
  end

  describe 'live side effects' do
    before { allow(Rails.configuration.dispatcher).to receive(:dispatch) }

    it 'sends nothing to webhooks, bots, agents or the customer' do
      expect { builder.import([older, reply]) }.not_to have_enqueued_job(SendReplyJob)

      expect(Rails.configuration.dispatcher).not_to have_received(:dispatch).with(Events::Types::MESSAGE_CREATED, anything, anything)
      expect(Rails.configuration.dispatcher).not_to have_received(:dispatch).with(Events::Types::CONVERSATION_CREATED, anything, anything)
    end

    it 'still announces conversations and messages that arrive live' do
      contact_inbox = ContactInboxWithContactBuilder.new(source_id: 'PSID9', inbox: inbox, contact_attributes: { name: 'Lan' }).perform
      conversation = create(:conversation, account: inbox.account, inbox: inbox, contact_inbox: contact_inbox, contact: contact_inbox.contact)
      create(:message, conversation: conversation, account: inbox.account, inbox: inbox, message_type: :incoming)

      expect(Rails.configuration.dispatcher).to have_received(:dispatch).with(Events::Types::CONVERSATION_CREATED, anything, anything)
      expect(Rails.configuration.dispatcher).to have_received(:dispatch).with(Events::Types::MESSAGE_CREATED, anything, anything)
    end
  end
end

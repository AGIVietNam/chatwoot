require 'rails_helper'

describe Webhooks::InstagramEventsJob, 'ad referral' do
  before do
    stub_request(:post, /graph\.facebook\.com/)
  end

  let!(:account) { create(:account) }
  let!(:channel) { create(:channel_instagram_fb_page, account: account, instagram_id: 'chatwoot-app-user-id-1') }
  let!(:inbox) { create(:inbox, channel: channel, account: account, greeting_enabled: false) }
  let(:ad_referral) do
    { ref: 'summer', source: 'ADS', type: 'OPEN_THREAD', ad_id: '120200000000001', ads_context_data: { ad_title: 'Da Nang 4N3D' } }
  end

  def entry_with(messaging)
    [{ id: 'chatwoot-app-user-id-1', time: 1_700_000_000,
       messaging: [{ sender: { id: 'ig-user-1' }, recipient: { id: 'chatwoot-app-user-id-1' }, timestamp: 1_700_000_000 }.merge(messaging)] }]
  end

  before do
    fb_object = double
    allow(Koala::Facebook::API).to receive(:new).and_return(fb_object)
    allow(fb_object).to receive(:get_object).and_return(
      { name: 'Jane', id: 'ig-user-1', account_id: account.id, profile_pic: 'https://chatwoot-assets.local/sample.png',
        username: 'jane' }.with_indifferent_access
    )
  end

  it 'records the ad of a referral event without creating an empty message' do
    described_class.perform_now(entry_with(referral: ad_referral).map(&:with_indifferent_access))

    conversation = inbox.conversations.last
    expect(conversation.additional_attributes['referral']['ad_id']).to eq('120200000000001')
    expect(conversation.messages.incoming.count).to eq(0)
    expect(conversation.messages.activity.count).to eq(1)
  end

  it 'records the ad and keeps the message when the referral rides on a message' do
    described_class.perform_now(entry_with(message: { mid: 'mid.ad1', text: 'hello', referral: ad_referral }).map(&:with_indifferent_access))

    conversation = inbox.conversations.last
    expect(conversation.messages.incoming.last.content).to eq('hello')
    expect(conversation.messages.activity.last.content_attributes['referral']['ad_id']).to eq('120200000000001')
  end
end

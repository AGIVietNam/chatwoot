require 'rails_helper'

describe Messages::Messenger::AdReferralRecorder do
  let(:conversation) { create(:conversation) }
  let(:ad_referral) do
    {
      'ref' => 'summer', 'source' => 'ADS', 'type' => 'OPEN_THREAD', 'ad_id' => '120200000000001',
      'ads_context_data' => { 'ad_title' => 'Da Nang 4N3D', 'post_id' => '555_777', 'unknown' => 'dropped' },
      'unknown' => 'dropped'
    }
  end

  describe '.sanitize' do
    it 'keeps only the documented referral fields' do
      expect(described_class.sanitize(ad_referral)).to eq(
        'ref' => 'summer', 'source' => 'ADS', 'type' => 'OPEN_THREAD', 'ad_id' => '120200000000001',
        'ads_context_data' => { 'ad_title' => 'Da Nang 4N3D', 'post_id' => '555_777' }
      )
    end

    it 'returns nil for a blank referral' do
      expect(described_class.sanitize(nil)).to be_nil
      expect(described_class.sanitize({ 'unknown' => 'x' })).to be_nil
    end
  end

  describe '#perform' do
    it 'stores the ad on the conversation and adds an activity message carrying it' do
      described_class.new(conversation, ad_referral).perform

      expect(conversation.reload.additional_attributes['referral']['ad_id']).to eq('120200000000001')
      activity = conversation.messages.activity.last
      expect(activity.content).to eq('Customer opened the chat from an ad: Da Nang 4N3D')
      expect(activity.content_attributes['referral']['ads_context_data']['post_id']).to eq('555_777')
    end

    it 'describes an m.me link referral without an ad' do
      described_class.new(conversation, { 'source' => 'SHORTLINK', 'ref' => 'promo', 'type' => 'OPEN_THREAD' }).perform

      expect(conversation.messages.activity.last.content).to eq('Customer opened the chat from a link: promo')
    end

    it 'does nothing without a referral' do
      expect { described_class.new(conversation, nil).perform }.not_to change(Message, :count)
    end
  end
end

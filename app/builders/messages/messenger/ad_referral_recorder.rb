# Meta sends a `referral` object when a customer opens the chat from an ad or an m.me link.
# Keep it on the conversation (`additional_attributes['referral']`, last touch wins) and leave one
# activity message carrying it, so webhooks, automations and integrations can see which ad started the chat.
class Messages::Messenger::AdReferralRecorder
  REFERRAL_KEYS = %w[ref source type ad_id referer_uri].freeze
  ADS_CONTEXT_KEYS = %w[ad_title photo_url video_url post_id product_id].freeze

  def self.sanitize(referral)
    return if referral.blank?

    referral = referral.to_h.with_indifferent_access
    sanitized = referral.slice(*REFERRAL_KEYS)
    sanitized['ads_context_data'] = referral[:ads_context_data].to_h.slice(*ADS_CONTEXT_KEYS) if referral[:ads_context_data].present?
    sanitized.presence
  end

  def initialize(conversation, referral)
    @conversation = conversation
    @referral = self.class.sanitize(referral)
  end

  def perform
    return if @referral.blank?

    @conversation.update!(additional_attributes: (@conversation.additional_attributes || {}).merge('referral' => @referral))
    create_activity_message
  end

  private

  def create_activity_message
    @conversation.messages.create!(
      account_id: @conversation.account_id,
      inbox_id: @conversation.inbox_id,
      message_type: :activity,
      content: activity_content,
      content_attributes: { referral: @referral }
    )
  end

  def activity_content
    if @referral['source'] == 'ADS'
      title = @referral.dig('ads_context_data', 'ad_title')
      I18n.t('conversations.messages.ad_referral', ad: title.presence || @referral['ad_id'].presence || 'ad')
    else
      I18n.t('conversations.messages.link_referral', ref: @referral['ref'].presence || @referral['source'])
    end
  end
end

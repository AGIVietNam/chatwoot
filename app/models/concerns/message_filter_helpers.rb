module MessageFilterHelpers
  extend ActiveSupport::Concern

  def reportable?
    incoming? || outgoing?
  end

  # The ad referral activity is the only activity message that integrations need: it says which ad started the chat.
  def webhook_sendable?
    incoming? || outgoing? || template? || ad_referral_activity?
  end

  def ad_referral_activity?
    activity? && content_attributes['referral'].present?
  end

  def slack_hook_sendable?
    incoming? || outgoing? || template?
  end

  def notifiable?
    (incoming? || outgoing?) && !private?
  end

  def conversation_transcriptable?
    (incoming? || outgoing?) && !forwarded?
  end

  def email_reply_summarizable?
    incoming? || outgoing? || input_csat?
  end

  def instagram_story_mention?
    inbox.instagram? && try(:content_attributes)[:image_type] == 'story_mention'
  end
end

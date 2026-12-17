# Copies one Meta conversation's older messages into an inbox. Unlike the webhook builder it keeps Meta's timestamps
# and marks everything `history_import`, so nothing reaches webhooks, agents, bots or customers (see Message#history_import?).
class Messages::Facebook::HistoryMessageBuilder < Messages::Messenger::MessageBuilder
  SOURCE_ID_BATCH = 500

  def initialize(inbox, customer)
    super()
    @inbox = inbox
    @customer = customer
    @attachments = []
  end

  # `graph_messages` is Meta's page of messages for one conversation; returns how many new messages were stored.
  def import(graph_messages)
    messages = importable(graph_messages).sort_by { |graph_message| created_time(graph_message) }
    return 0 if messages.empty?

    contact_inbox = build_contact_inbox
    existing = newest_conversation(contact_inbox)
    conversation = existing || create_history_conversation(contact_inbox, created_time(messages.first))
    imported = messages.count { |graph_message| import_message(conversation, contact_inbox, graph_message) }
    settle_history_conversation(conversation, created_time(messages.last)) if existing.nil?
    imported
  end

  private

  def importable(graph_messages)
    known = known_source_ids(graph_messages)
    graph_messages.select do |graph_message|
      graph_message['id'].present? && known.exclude?(graph_message['id']) && graph_message['created_time'].present? &&
        graph_message.dig('from', 'id').present? && (graph_message['message'].present? || attachment_payloads(graph_message).any?)
    end
  end

  # Messages the webhook (or an earlier run) already stored are skipped, so a rerun never duplicates anything.
  def known_source_ids(graph_messages)
    graph_messages.filter_map { |graph_message| graph_message['id'] }.each_slice(SOURCE_ID_BATCH).flat_map do |ids|
      @inbox.messages.where(source_id: ids).pluck(:source_id)
    end
  end

  def build_contact_inbox
    ::ContactInboxWithContactBuilder.new(
      source_id: @customer['id'],
      inbox: @inbox,
      contact_attributes: { name: @customer['name'].presence || @customer['username'].presence || @customer['id'] }
    ).perform
  end

  # The newest conversation of the customer is the one Avory and the agents already know, so older messages go into it.
  # Its last activity stays as it is: Message#history_import? skips the activity update that would pull it back in time.
  def newest_conversation(contact_inbox)
    contact_inbox.conversations.order(created_at: :desc).first
  end

  # A customer with no conversation yet gets one resolved conversation that only holds the history.
  def create_history_conversation(contact_inbox, first_message_time)
    Conversation.create!(
      account_id: @inbox.account_id, inbox_id: @inbox.id, contact_id: contact_inbox.contact_id, contact_inbox_id: contact_inbox.id,
      status: :resolved, additional_attributes: { history_import: true }, created_at: first_message_time
    )
  end

  # Nobody is waiting on an old resolved conversation, its last activity is its newest copied message, and agents have
  # nothing unread in it: everything in it happened before the copy.
  def settle_history_conversation(conversation, last_message_time)
    attributes = {
      last_activity_at: last_message_time, last_message_at: last_message_time, waiting_since: nil,
      agent_last_seen_at: last_message_time, assignee_last_seen_at: last_message_time
    }
    conversation.update_columns(attributes) # rubocop:disable Rails/SkipsModelValidations
  end

  def import_message(conversation, contact_inbox, graph_message)
    incoming = graph_message.dig('from', 'id').to_s == @customer['id'].to_s
    @message = conversation.messages.create!(message_params(conversation, contact_inbox, graph_message, incoming))
    attachment_payloads(graph_message).each { |payload| import_attachment(payload) }
    true
  end

  def message_params(conversation, contact_inbox, graph_message, incoming)
    {
      account_id: conversation.account_id, inbox_id: conversation.inbox_id, message_type: incoming ? :incoming : :outgoing,
      status: incoming ? :sent : :delivered, content: graph_message['message'], source_id: graph_message['id'],
      created_at: created_time(graph_message), sender: incoming ? contact_inbox.contact : nil,
      additional_attributes: { history_import: true }, content_attributes: incoming ? {} : { external_echo: true }
    }
  end

  # A file that Meta no longer serves must not lose the message: the attachment row keeps the link, the file is left out.
  def import_attachment(payload)
    process_attachment(payload)
  rescue StandardError => e
    Rails.logger.warn("History import: attachment of message #{@message.id} skipped: #{e.class}")
  end

  def attachment_payloads(graph_message)
    payloads = Array(graph_message.dig('attachments', 'data')).filter_map { |attachment| attachment_payload(attachment) }
    payloads << { 'type' => 'image', 'payload' => { 'url' => graph_message['sticker'] } } if graph_message['sticker'].present?
    payloads
  end

  def attachment_payload(attachment)
    url = attachment.dig('image_data', 'url') || attachment.dig('video_data', 'url') || attachment['file_url']
    return if url.blank?

    { 'type' => attachment_type(attachment), 'payload' => { 'url' => url } }
  end

  def attachment_type(attachment)
    return 'image' if attachment['image_data'].present?
    return 'video' if attachment['video_data'].present?

    attachment['mime_type'].to_s.start_with?('audio') ? 'audio' : 'file'
  end

  def created_time(graph_message)
    Time.zone.parse(graph_message['created_time'])
  end
end

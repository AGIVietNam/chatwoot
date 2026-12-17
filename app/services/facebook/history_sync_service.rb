# Copies a Facebook page's older conversations from Meta into its inbox, one small step at a time (see Facebook::HistorySyncJob).
# Step 1 counts the conversations so the UI can show a percentage; step 2 imports them page by page. Both resume from the saved
# cursor, and importing skips messages that already exist, so a retry or a rerun never duplicates anything.
class Facebook::HistorySyncService
  class RateLimited < StandardError; end

  COUNT_PAGE_SIZE = 100
  IMPORT_PAGE_SIZE = 10
  MESSAGE_PAGE_SIZE = 25
  RATE_LIMIT_CODES = [4, 17, 32, 613, 80_006].freeze
  MESSAGE_FIELDS = 'id,created_time,from,to,message,sticker,attachments{id,mime_type,name,size,image_data,video_data,file_url}'.freeze

  def initialize(sync)
    @sync = sync
    @inbox = sync.inbox
    @channel = @inbox.channel
  end

  # Runs one step; returns true when more steps are left.
  def perform
    return false unless @sync.running?

    @sync.counting! if @sync.queued?
    @sync.counting? ? count_step : import_step
  rescue Koala::Facebook::AuthenticationError
    @channel.authorization_error!
    fail_sync('Facebook authorization expired. Reconnect the inbox, then start the sync again.')
  rescue Koala::Facebook::ClientError => e
    raise RateLimited, e.message if RATE_LIMIT_CODES.include?(e.fb_error_code)

    fail_sync("Facebook refused the request: #{e.fb_error_message || e.message}")
  end

  private

  def api
    @api ||= Koala::Facebook::API.new(@channel.page_access_token)
  end

  def conversations_page(fields:, limit:)
    api.get_connections(@channel.page_id, 'conversations', { platform: 'messenger', fields: fields, limit: limit, after: @sync.cursor }.compact)
  end

  def next_cursor(page)
    page.paging&.dig('cursors', 'after') if page.paging&.key?('next')
  end

  def count_step
    page = conversations_page(fields: 'id', limit: COUNT_PAGE_SIZE)
    cursor = next_cursor(page)
    @sync.update!(total_conversations: @sync.total_conversations.to_i + page.size, cursor: cursor, status: cursor ? :counting : :importing)
    true
  end

  def import_step
    page = conversations_page(fields: 'id,participants', limit: IMPORT_PAGE_SIZE)
    page.each { |graph_conversation| import_conversation(graph_conversation) }
    cursor = next_cursor(page)
    return finish unless cursor

    @sync.update!(cursor: cursor)
    true
  end

  def import_conversation(graph_conversation)
    imported = import_messages(graph_conversation)
    @sync.update!(processed_conversations: @sync.processed_conversations + 1, imported_messages: @sync.imported_messages + imported)
  rescue Koala::Facebook::ServerError, Koala::Facebook::AuthenticationError
    raise
  rescue Koala::Facebook::ClientError => e
    raise if RATE_LIMIT_CODES.include?(e.fb_error_code)

    skip_conversation(e)
  rescue StandardError => e
    skip_conversation(e)
  end

  def import_messages(graph_conversation)
    customer = customer_of(graph_conversation)
    return 0 if customer.blank?

    Messages::Facebook::HistoryMessageBuilder.new(@inbox, customer).import(all_messages(graph_conversation['id']))
  end

  # One broken conversation must not stop the whole copy: count it and move on.
  def skip_conversation(error)
    ChatwootExceptionTracker.new(error, account: @inbox.account).capture_exception
    @sync.update!(processed_conversations: @sync.processed_conversations + 1, failed_conversations: @sync.failed_conversations + 1)
  end

  def customer_of(graph_conversation)
    Array(graph_conversation.dig('participants', 'data')).find { |participant| participant['id'].to_s != @channel.page_id.to_s }
  end

  def all_messages(conversation_id)
    page = api.get_connections(conversation_id, 'messages', { fields: MESSAGE_FIELDS, limit: MESSAGE_PAGE_SIZE })
    messages = page.to_a
    while (page = page.next_page)
      messages.concat(page.to_a)
    end
    messages
  end

  def finish
    @sync.update!(status: :completed, cursor: nil, finished_at: Time.current)
    false
  end

  def fail_sync(message)
    @sync.update!(status: :failed, error_message: message, finished_at: Time.current)
    false
  end
end

namespace :facebook do
  desc 'Copy older Messenger conversations from Meta into Facebook inboxes. Usage: rake facebook:sync_history[INBOX_ID]'
  task :sync_history, [:inbox_id] => :environment do |_task, args|
    inboxes = Inbox.where(channel_type: 'Channel::FacebookPage')
    inboxes = inboxes.where(id: args[:inbox_id]) if args[:inbox_id].present?

    inboxes.find_each do |inbox|
      sync = InboxHistorySync.start_for(inbox)
      puts "inbox #{inbox.id} (#{inbox.name}): history sync #{sync.status}"
    end
  end
end

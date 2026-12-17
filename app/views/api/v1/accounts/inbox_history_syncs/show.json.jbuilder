json.status @history_sync&.status || 'not_started'
json.progress_percent @history_sync&.progress_percent
json.total_conversations @history_sync&.total_conversations
json.processed_conversations @history_sync&.processed_conversations || 0
json.failed_conversations @history_sync&.failed_conversations || 0
json.imported_messages @history_sync&.imported_messages || 0
json.error_message @history_sync&.error_message
json.started_at @history_sync&.started_at
json.finished_at @history_sync&.finished_at

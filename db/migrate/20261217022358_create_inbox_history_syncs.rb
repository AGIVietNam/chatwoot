class CreateInboxHistorySyncs < ActiveRecord::Migration[8.0]
  def change
    create_table :inbox_history_syncs do |t|
      t.integer :account_id, null: false
      t.integer :inbox_id, null: false
      t.integer :status, null: false, default: 0
      t.integer :total_conversations
      t.integer :processed_conversations, null: false, default: 0
      t.integer :failed_conversations, null: false, default: 0
      t.integer :imported_messages, null: false, default: 0
      t.string :cursor
      t.string :error_message
      t.datetime :started_at
      t.datetime :finished_at

      t.timestamps
    end

    add_index :inbox_history_syncs, :inbox_id, unique: true
    add_index :inbox_history_syncs, :account_id
    add_foreign_key :inbox_history_syncs, :inboxes, on_delete: :cascade
  end
end

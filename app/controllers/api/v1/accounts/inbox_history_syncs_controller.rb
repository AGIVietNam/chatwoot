class Api::V1::Accounts::InboxHistorySyncsController < Api::V1::Accounts::BaseController
  before_action :fetch_inbox
  before_action :ensure_facebook_inbox

  def show
    authorize @inbox, :show?
    @history_sync = InboxHistorySync.find_by(inbox_id: @inbox.id)
  end

  def create
    authorize @inbox, :update?
    @history_sync = InboxHistorySync.start_for(@inbox)
    render :show, status: :accepted
  end

  private

  def fetch_inbox
    @inbox = Current.account.inboxes.find(params[:inbox_id])
  end

  def ensure_facebook_inbox
    return if @inbox.facebook?

    render json: { error: 'History sync is only available for Facebook inboxes' }, status: :unprocessable_entity
  end
end

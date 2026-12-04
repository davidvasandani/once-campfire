class Native::MessagesController < Native::BaseController
  MAX_BODY_LENGTH = 10_000
  CLIENT_MESSAGE_ID_FORMAT = /\A[A-Za-z0-9-]{8,64}\z/

  before_action :set_room

  # A page of the room, oldest first: the latest, or the one before or after a message the app already has.
  def index
    render json: { messages: find_paged_messages.map { |message| Native::Serializer.message(message) } }
  rescue ActiveRecord::RecordNotFound
    render_error :message_not_found, :not_found
  end

  # Sending again with the same client_message_id returns the message it made the first time, so an app that never
  # heard back can retry without posting twice.
  def create
    if message = existing_message
      render json: Native::Serializer.message(message)
    elsif valid_message?
      message = @room.messages.create_with_attachment!(body: body_html, client_message_id: client_message_id)
      message.broadcast_create(html: render_message_html(message))
      deliver_webhooks_to_bots(message)

      render json: Native::Serializer.message(message), status: :created
    else
      render_error :invalid_message, :unprocessable_content
    end
  end

  private
    def find_paged_messages
      messages = @room.messages.with_presentation

      case
      when params[:before].present? then messages.page_before(@room.messages.find(params[:before]))
      when params[:after].present?  then messages.page_after(@room.messages.find(params[:after]))
      else                               messages.last_page
      end
    end

    def message_params
      @message_params ||= params.require(:message).permit(:body, :client_message_id)
    end

    def body_text
      message_params[:body].to_s
    end

    def client_message_id
      message_params[:client_message_id].presence
    end

    def valid_message?
      body_text.present? && body_text.length <= MAX_BODY_LENGTH &&
        (client_message_id.nil? || client_message_id.match?(CLIENT_MESSAGE_ID_FORMAT))
    end

    def existing_message
      if client_message_id&.match?(CLIENT_MESSAGE_ID_FORMAT)
        @room.messages.with_presentation.find_by(creator: Current.user, client_message_id: client_message_id)
      end
    end

    # The app sends what was typed. It's stored as the rich text the web composer would have made of it, with
    # nothing in it read as markup.
    def body_html
      ERB::Util.html_escape(body_text).gsub(/\r\n?|\n/, "<br>")
    end

    # The same markup the web controller broadcasts to the room's browsers.
    def render_message_html(message)
      ApplicationController.renderer.new(http_host: request.host_with_port, https: request.ssl?)
        .render(partial: "messages/message", formats: :html, locals: { message: message })
    end

    def deliver_webhooks_to_bots(message)
      bots = @room.direct? ? @room.users.active_bots : message.mentionees.active_bots
      bots.excluding(message.creator).each { |bot| bot.deliver_webhook_later(message) }
    end
end

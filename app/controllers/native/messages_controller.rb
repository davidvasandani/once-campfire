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
  # heard back can retry without posting twice. The lookup and the insert share a transaction, which holds SQLite's
  # write lock from its start, so a retry that overlaps the original waits for it and then finds its message.
  def create
    return render_error(:invalid_message, :unprocessable_content) unless valid_message?

    message, created = Message.transaction do
      if existing = existing_message
        [ existing, false ]
      else
        [ @room.messages.create_with_attachment!(body: body_html, client_message_id: client_message_id), true ]
      end
    end

    deliver(message) if created

    render json: Native::Serializer.message(message), status: created ? :created : :ok
  end

  private
    # Pages run in (created_at, id) order and from both, so two messages made in the same instant are never split
    # with one of them lost between pages.
    def find_paged_messages
      messages = @room.messages.with_presentation.reorder(:created_at, :id)

      case
      when params[:before].present?
        anchor = @room.messages.find(cursor(:before))
        messages.where("messages.created_at < :at OR (messages.created_at = :at AND messages.id < :id)", at: anchor.created_at, id: anchor.id).last(Message::PAGE_SIZE)
      when params[:after].present?
        anchor = @room.messages.find(cursor(:after))
        messages.where("messages.created_at > :at OR (messages.created_at = :at AND messages.id > :id)", at: anchor.created_at, id: anchor.id).first(Message::PAGE_SIZE)
      else
        messages.last(Message::PAGE_SIZE)
      end
    end

    # One message's id. A list would make the lookup return a list.
    def cursor(name)
      value = params[name]
      raise ActionController::BadRequest, "#{name} must be a message id" unless value.is_a?(String) && value.match?(/\A\d{1,18}\z/)
      value
    end

    def message_params
      @message_params ||= params.require(:message).then do |message|
        # JSON can put a string or a list where the object belongs.
        raise ActionController::BadRequest, "message must be an object" unless message.is_a?(ActionController::Parameters)
        message.permit(:body, :client_message_id)
      end
    end

    def body_text
      message_params[:body].to_s
    end

    def client_message_id
      message_params[:client_message_id].presence
    end

    # JSON can carry a number, a boolean or a list where the text belongs. A client_message_id that was sent has to
    # be usable: treating a malformed one as absent would post under a made-up id, and a retry would post again.
    def valid_message?
      message_params[:body].is_a?(String) && body_text.present? && body_text.length <= MAX_BODY_LENGTH && valid_client_message_id?
    end

    def valid_client_message_id?
      sent = params[:message][:client_message_id]
      sent.nil? || (sent.is_a?(String) && sent.match?(CLIENT_MESSAGE_ID_FORMAT))
    end

    def existing_message
      if client_message_id
        @room.messages.with_presentation.find_by(creator: Current.user, client_message_id: client_message_id)
      end
    end

    # The app sends what was typed. It's stored as the rich text the web composer would have made of it, with
    # nothing in it read as markup.
    def body_html
      ERB::Util.html_escape(body_text).gsub(/\r\n?|\n/, "<br>")
    end

    # The message is saved by now, and that's what the app is told. If telling everyone else fails, the answer is
    # still the message: an error would have the app send it again, and the retry finds it already made and has
    # nothing to deliver. Clients that missed the broadcast get the message when they next load or catch up.
    def deliver(message)
      message.broadcast_create(html: render_message_html(message))
      deliver_webhooks_to_bots(message)
    rescue => error
      Rails.logger.error "Could not deliver native message #{message.id}: #{error.class}"
      Sentry.capture_exception(error) if defined?(Sentry)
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

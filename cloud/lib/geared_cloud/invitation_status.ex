defmodule GearedCloud.InvitationStatus do
  use Phoenix.Component

  attr :invitation, :map, required: true

  def status(assigns) do
    ~H"""
    <span class="text-xs text-muted-foreground">
      <%= case @invitation.delivery do %>
        <% :failed -> %>
          <strong class="text-destructive">Send failed. Use Resend to try again.</strong>
        <% :sending -> %>
          No confirmation from the mail service yet
        <% delivery -> %>
          {if delivery == :submitted, do: "Accepted by mail service", else: "Send status unknown"}
          <span>· {expiry(@invitation.expires_at)}</span>
      <% end %>
    </span>
    """
  end

  defp expiry(at) do
    label = if DateTime.after?(at, DateTime.utc_now()), do: "Expires", else: "Expired"
    Calendar.strftime(at, label <> " %Y-%m-%d %H:%M UTC")
  end
end

defmodule GearedCloud.InvitationHTML do
  use GearedWeb, :html

  def show(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <.card id="invitation" title="Accept your Geared Cloud invitation" class="mx-auto max-w-md">
        <.form id="accept-invitation" for={@form} action={~p"/cloud/invitation"}>
          <input type="hidden" name={@form[:secret].name} value={@form[:secret].value} />
          <.input
            type="email"
            label="Email that received the invitation"
            field={@form[:email]}
            required
          />
          <.button variant="primary">Accept invitation</.button>
        </.form>
      </.card>
    </Layouts.app>
    """
  end

  def accepted(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <.card id="accepted" title="Invitation accepted">
        We reserved your organization.
        <.link class="underline" href={~p"/cloud/login"}>Log in to Geared Cloud</.link>
      </.card>
    </Layouts.app>
    """
  end

  def invalid(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <.card id="invalid" title="Cannot accept this invitation">
        Check your email address and use the latest link. Each link works once for 48 hours.
      </.card>
    </Layouts.app>
    """
  end
end

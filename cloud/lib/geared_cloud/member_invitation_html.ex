defmodule GearedCloud.MemberInvitationHTML do
  use GearedWeb, :html

  def show(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <.card id="member-invitation" title="Join an organization" class="mx-auto max-w-md">
        <.form id="accept-member-invitation" for={@form} action={~p"/cloud/member-invitation"}>
          <.input type="hidden" field={@form[:secret]} />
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
end

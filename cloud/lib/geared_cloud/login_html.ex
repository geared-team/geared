defmodule GearedCloud.LoginHTML do
  use GearedWeb, :html

  def show(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <.card id="cloud-login" title="Log in to Geared Cloud" class="mx-auto max-w-md">
        <.form
          :if={!@workos && is_binary(@form[:secret].value)}
          id="cloud-confirm"
          for={@form}
          action={~p"/cloud/login/confirm"}
        >
          <input type="hidden" name={@form[:secret].name} value={@form[:secret].value} />
          <.button variant="primary">Log in</.button>
        </.form>
        <.form
          :if={@workos}
          id="cloud-workos"
          for={@form}
          action={~p"/cloud/workos"}
        >
          <.button variant="primary">Continue with Google or email</.button>
        </.form>
        <.form
          :if={!@workos && !is_binary(@form[:secret].value)}
          id="cloud-send"
          for={@form}
          action={~p"/cloud/login"}
        >
          <.input field={@form[:email]} type="email" label="Email" required maxlength="160" />
          <.button variant="primary">Send a login link</.button>
        </.form>
      </.card>
    </Layouts.app>
    """
  end
end

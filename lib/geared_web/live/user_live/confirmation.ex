defmodule GearedWeb.UserLive.Confirmation do
  @moduledoc """
  The page of a magic link. The person clicks a button to log in, so a mail
  scanner that opens the link does not use it.
  """

  use GearedWeb, :live_view

  alias Geared.Accounts
  alias GearedWeb.LoginLimit

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-sm space-y-6 pt-8">
        <.page_header>
          Welcome
          <:subtitle>{@user.email}</:subtitle>
        </.page_header>

        <.card id="confirm" title="Log in">
          <.form
            for={@form}
            id="login_form"
            phx-submit="submit"
            phx-mounted={JS.focus_first()}
            action={~p"/users/log-in"}
            phx-trigger-action={@trigger_submit}
            class="space-y-2"
          >
            <input type="hidden" name={@form[:token].name} value={@form[:token].value} />
            <.button
              variant="primary"
              name={@form[:remember_me].name}
              value="true"
              phx-disable-with="Logging in..."
              class="w-full justify-center"
            >
              Keep me logged in on this device
            </.button>
            <.button phx-disable-with="Logging in..." class="w-full justify-center">
              Log me in only this time
            </.button>
          </.form>
        </.card>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"token" => "confirm", "secret" => token}, _session, socket) when is_binary(token) do
    confirm(token, socket)
  end

  # Links sent before the upgrade have the token in the path.
  def mount(%{"token" => token}, _session, socket), do: confirm(token, socket)

  defp confirm(token, socket) do
    with true <- LoginLimit.allow?(:preview, LoginLimit.client(socket)),
         %{} = user <- Accounts.get_user_by_magic_link_token(token) do
      form = to_form(%{"token" => token}, as: "user")

      {:ok, assign(socket, user: user, form: form, trigger_submit: false),
       temporary_assigns: [form: nil]}
    else
      false -> reject(socket, "Too many attempts. Try again in one minute.")
      nil -> reject(socket, "The link is invalid or it has expired.")
    end
  end

  defp reject(socket, message) do
    {:ok, socket |> put_flash(:error, message) |> push_navigate(to: ~p"/users/log-in")}
  end

  @impl true
  def handle_event("submit", %{"user" => params}, socket) do
    {:noreply, assign(socket, form: to_form(params, as: "user"), trigger_submit: true)}
  end
end

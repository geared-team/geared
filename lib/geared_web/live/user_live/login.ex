defmodule GearedWeb.UserLive.Login do
  @moduledoc "Sends a magic link to a person that an admin invited."

  use GearedWeb, :live_view

  alias Geared.Accounts
  alias GearedWeb.LoginLimit

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-sm space-y-6 pt-8">
        <.page_header>
          Log in
          <:subtitle>
            Enter your email. Geared sends you a link that logs you in. An admin must invite you first.
          </:subtitle>
        </.page_header>

        <div
          :if={local_mail_adapter?()}
          id="local-mailbox"
          class="flex gap-3 rounded-2xl border border-border bg-card p-4 text-sm"
        >
          <.icon name="hero-information-circle" class="size-5 shrink-0 text-accent-ink" />
          <p>
            This server keeps emails in memory. Open
            <.link href="/dev/mailbox" class="underline">the mailbox</.link>
            to see the link.
          </p>
        </div>

        <.form :if={@oidc_form} for={@oidc_form} id="login-oidc" action="/users/oidc" method="post">
          <.button type="submit" class="w-full justify-center">Log in with OpenID Connect</.button>
        </.form>

        <.card id="login" title="Magic link">
          <.form for={@form} id="login_form_magic" phx-submit="submit_magic">
            <.input
              field={@form[:email]}
              type="email"
              label="Email"
              autocomplete="username"
              spellcheck="false"
              required
              phx-mounted={JS.focus()}
            />
            <.button variant="primary" class="mt-2 w-full justify-center">
              Send the link <.icon name="hero-arrow-right-micro" class="size-4" />
            </.button>
          </.form>
        </.card>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       address: LoginLimit.client(socket),
       oidc_form: if(Geared.OIDC.config(), do: to_form(%{}, as: :oidc)),
       form: to_form(%{"email" => nil}, as: "user")
     )}
  end

  @impl true
  def handle_event("submit_magic", %{"user" => %{"email" => email}}, socket) do
    with true <- LoginLimit.send_link?(socket.assigns.address, email),
         %{} = user <- Accounts.get_user_by_email(email) do
      Accounts.deliver_login_instructions(
        user,
        &(Geared.Instance.base_url() <> ~p"/users/log-in/#{&1}")
      )
    end

    info = "If an admin invited this email, Geared sent a link to it."

    {:noreply,
     socket
     |> put_flash(:info, info)
     |> push_navigate(to: ~p"/users/log-in")}
  end

  defp local_mail_adapter? do
    Application.get_env(:geared, Geared.Mailer)[:adapter] == Swoosh.Adapters.Local
  end
end

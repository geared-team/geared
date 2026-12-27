defmodule GearedWeb.FirstAdminHTML do
  use GearedWeb, :html

  def show(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="mx-auto max-w-xl space-y-6 pt-8">
        <.page_header>
          Set up Geared
          <:subtitle>Only the server operator can create the first admin.</:subtitle>
        </.page_header>

        <.card id="first-admin-instructions" title="Get a setup link">
          <ol class="list-decimal space-y-4 pl-5 text-sm leading-6">
            <li>
              Run this command on the Compose host. <pre class="mt-2 whitespace-pre-wrap break-all rounded-lg bg-zinc-950 p-3 text-zinc-100"><code>docker compose exec geared bin/geared-server setup</code></pre>
            </li>
            <li>Open the private link in your browser within 15 minutes. Do not share the link.</li>
            <li>Enter your email address to create the first admin.</li>
          </ol>
        </.card>
      </div>
    </Layouts.app>
    """
  end

  def new(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="mx-auto max-w-sm space-y-6 pt-8">
        <.page_header>
          Create the first admin
          <:subtitle>
            Use an email address that you can access. Geared sends future login links to this address.
          </:subtitle>
        </.page_header>

        <.card id="first-admin" title="First admin">
          <.form for={@form} id="first-admin-form" action={@action}>
            <.input field={@form[:email]} type="email" label="Email" autocomplete="username" required />
            <.button variant="primary" class="mt-2 w-full justify-center">
              Create the admin and log in
            </.button>
          </.form>
        </.card>
      </div>
    </Layouts.app>
    """
  end
end

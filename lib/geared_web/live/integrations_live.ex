defmodule GearedWeb.IntegrationsLive do
  use GearedWeb, :live_view

  alias Geared.Accounts.User
  alias Geared.Integrations

  @impl true
  def mount(_params, _session, socket) do
    case socket.assigns.current_scope do
      %{user: %User{role: "admin"}} -> {:ok, load(socket)}
      _ -> {:ok, redirect(socket, to: ~p"/")}
    end
  end

  defp load(socket) do
    assign(socket,
      github: Integrations.status(:github),
      smtp: Integrations.status(:smtp),
      github_form: to_form(%{}, as: :github_secret),
      smtp_form: to_form(%{"port" => "587"}, as: :smtp_secret),
      revision: System.unique_integer([:positive])
    )
  end

  @impl true
  def handle_event("clear", %{"service" => name}, socket) when name in ["github", "smtp"] do
    service = if name == "github", do: :github, else: :smtp

    finish(socket, Integrations.clear(socket.assigns.current_scope.user, service))
  end

  defp finish(socket, result) do
    socket =
      case result do
        {:ok, action} ->
          put_flash(socket, :info, action <> ".")

        {:error, :forbidden} ->
          redirect(socket, to: ~p"/")

        {:error, :invalid} ->
          put_flash(
            socket,
            :error,
            "Check the values and enter all required fields again."
          )

        {:error, _} ->
          put_flash(socket, :error, "Geared could not change the settings.")
      end

    {:noreply, load(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      current_path={~p"/settings/integrations"}
    >
      <.page_header>
        Integrations
        <:line>These settings apply to everyone on this instance.</:line>
        <:actions>
          <.button id="slack-settings" navigate={~p"/settings"} variant="outline">Slack settings</.button>
        </:actions>
      </.page_header>
      <Layouts.settings_tabs active={:integrations} />
      <div
        id={"integration-fields-#{@revision}"}
        class="grid max-w-5xl items-start gap-6 lg:grid-cols-2"
      >
        <.integration service="github" title="GitHub" state={@github} env="GEARED_GITHUB_TOKEN">
          <.form
            for={@github_form}
            id="github-form"
            action={~p"/settings/integrations"}
            method="post"
          >
            <.input
              field={@github_form[:token]}
              label="Token with read access to pull requests and contents"
              type="password"
              autocomplete="new-password"
              required
              maxlength="512"
            />
            <.button id="save-github" type="submit" variant="primary" phx-disable-with="Saving…">Save token</.button>
          </.form>
        </.integration>
        <.integration service="smtp" title="SMTP for login email" state={@smtp} env="SMTP_HOST">
          <p class="mb-4 text-sm text-muted-foreground">
            Use a server that requires STARTTLS and authentication. Incorrect settings can prevent everyone from signing in.
          </p>
          <.form
            for={@smtp_form}
            id="smtp-form"
            action={~p"/settings/integrations"}
            method="post"
          >
            <div class="grid grid-cols-[1fr_6rem] gap-3">
              <.input
                field={@smtp_form[:host]}
                label="Host name without a URL"
                placeholder="smtp.example.com"
                required
                maxlength="253"
              />
              <.input field={@smtp_form[:port]} label="Port" type="number" min="1" required />
            </div>
            <.input
              field={@smtp_form[:from]}
              label="Sender address without a display name"
              type="email"
              required
              maxlength="254"
            />
            <.input field={@smtp_form[:username]} label="Username" autocomplete="off" required />
            <.input
              field={@smtp_form[:password]}
              label="Password"
              type="password"
              autocomplete="new-password"
              required
            />
            <.button id="save-smtp" type="submit" variant="primary" phx-disable-with="Saving…">Save SMTP settings</.button>
          </.form>
        </.integration>
      </div>
    </Layouts.app>
    """
  end

  defp integration(assigns) do
    ~H"""
    <section id={@service} class="rounded-xl border border-border bg-card p-5">
      <h2 class="font-semibold">{@title}</h2>
      <p id={"#{@service}-status"} class="my-3 text-sm text-muted-foreground">
        <%= case @state do %>
          <% :environment -> %>
            The environment variable <code>{@env}</code>
            overrides saved settings. Remove the variable to edit these settings.
          <% :saved -> %>
            Geared stores these settings in encrypted form. Enter all fields to replace them.
          <% :unreadable -> %>
            Geared cannot decrypt the saved settings. Enter them again.
          <% :unset -> %>
            No saved settings.
        <% end %>
      </p>
      {if @state != :environment, do: render_slot(@inner_block)}
      <.button
        :if={@state in [:saved, :unreadable]}
        id={"clear-#{@service}"}
        variant="outline"
        class="mt-3"
        phx-click="clear"
        phx-value-service={@service}
        data-confirm={
          if @service == "smtp",
            do: "Remove SMTP settings? Geared will stop sending login links.",
            else: "Remove the GitHub token and stop automatic sync?"
        }
      >
        Remove settings
      </.button>
    </section>
    """
  end
end

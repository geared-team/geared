defmodule GearedWeb.IntegrationsLive do
  use GearedWeb, :live_view

  alias Geared.Accounts.User
  alias Geared.Integrations

  @community not Application.compile_env(:geared, :cloud)

  @impl true
  def mount(params, _session, socket) do
    case socket.assigns.current_scope do
      %{user: %User{role: "admin"}} ->
        {:ok, socket |> assign(:setup, @community and params["setup"] == "1") |> load()}

      _ ->
        {:ok, redirect(socket, to: ~p"/")}
    end
  end

  if Application.compile_env(:geared, :cloud) do
    defp github_app do
      if Geared.Tenant.id() do
        GearedCloud.GitHubInstallations.current() ||
          if(GearedCloud.GitHubApp.configured?(), do: :available)
      end
    end
  else
    defp github_app, do: nil
  end

  defp load(socket) do
    assign(socket,
      community: @community,
      organization?: not is_nil(Geared.Tenant.id()),
      workspace: to_string(Geared.Tenant.id() || :default),
      github_app: github_app(),
      providers:
        for(
          {service, title} <- Integrations.providers(),
          do: %{
            service: service,
            title: title,
            state: Integrations.status(service),
            form: to_form(%{}, as: "#{service}_secret")
          }
        ),
      github: Integrations.status(:github),
      smtp: Integrations.status(:smtp),
      github_form: to_form(%{}, as: :github_secret),
      smtp_form: to_form(%{"port" => "587"}, as: :smtp_secret),
      revision: System.unique_integer([:positive])
    )
  end

  @impl true
  def handle_event("clear", %{"service" => name}, socket) do
    case Enum.find(Integrations.services(), &(Atom.to_string(&1) == name)) do
      nil -> {:noreply, socket}
      service -> finish(socket, Integrations.clear(socket.assigns.current_scope.user, service))
    end
  end

  def handle_event("test_email", _, socket) do
    user = socket.assigns.current_scope.user

    result =
      cond do
        not socket.assigns.community or not Geared.Accounts.admin?(user) ->
          redirect(socket, to: ~p"/")

        not GearedWeb.LoginLimit.allow?(:smtp_test, user.id) ->
          put_flash(socket, :error, "Too many requests. Try again in one minute.")

        Geared.Accounts.UserNotifier.test_email(user) == :ok ->
          put_flash(socket, :info, "The mail server accepted the test. Check #{user.email}.")

        true ->
          put_flash(
            socket,
            :error,
            "The test failed. Check your SMTP settings and sender address."
          )
      end

    {:noreply, result}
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
      <.page_header :if={@setup}>
        Set up login email
        <:line>
          <%= if @smtp in [:saved, :environment] do %>
            Send yourself a test email to check delivery.
          <% else %>
            You can set up email later. Admins with server access can sign in from the terminal.
          <% end %>
        </:line>
      </.page_header>
      <details :if={@setup} id="login-without-email" class="max-w-xl space-y-2 text-sm">
        <summary class="cursor-pointer font-medium">Sign in without email</summary>
        <p>For a single admin, run this command in the Compose directory on the server.</p>
        <pre class="select-all overflow-x-auto rounded-lg bg-muted p-3 text-xs"><code>docker compose exec geared bin/geared-server admin recover</code></pre>
        <p>For multiple admins, list the addresses first.</p>
        <pre class="select-all overflow-x-auto rounded-lg bg-muted p-3 text-xs"><code>docker compose exec geared bin/geared-server admin list</code></pre>
        <p>Replace the example address with yours.</p>
        <pre class="select-all overflow-x-auto rounded-lg bg-muted p-3 text-xs"><code>docker compose exec geared bin/geared-server admin recover admin@example.com</code></pre>
        <p>Open the private link within 15 minutes. You can use it once.</p>
      </details>
      <.page_header :if={!@setup}>
        Integrations
        <:line>
          {if @organization?,
            do: "These settings apply to your organization.",
            else: "These settings apply to everyone on this instance."}
        </:line>
        <:actions>
          <.button id="slack-settings" navigate={~p"/settings"} variant="outline">Slack settings</.button>
        </:actions>
      </.page_header>
      <Layouts.settings_tabs :if={!@setup} active={:integrations} />
      <.agent_setup :if={!@setup} />
      <div
        id={"integration-fields-#{@revision}"}
        class={if @setup, do: "max-w-xl", else: "grid max-w-5xl items-start gap-6 lg:grid-cols-2"}
      >
        <section
          :if={!@setup && @github_app}
          id="github-app"
          class="rounded-xl border border-border bg-card p-5"
        >
          <h2 class="font-semibold">GitHub App</h2>
          <p class="mt-3 text-sm text-muted-foreground">
            Geared Cloud uses the GitHub App to read pull requests, reviews and checks in the repositories you select.
          </p>
          <%= if @github_app == :available do %>
            <p class="my-3 text-sm text-muted-foreground">
              Connect the app for your organization. Select the repositories on GitHub.
              Then check the repository list in <.link href="/setup/organization" class="underline">Organization setup</.link>.
            </p>
            <.link
              id="install-github"
              href="/github/install"
              method="post"
              class="font-semibold text-primary hover:underline"
            >Connect GitHub</.link>
          <% else %>
            <p class="my-3 text-sm text-muted-foreground">
              Geared uses the installation for <strong>{@github_app.account}</strong>.
            </p>
            <p class="mb-3 text-sm">
              Open <.link href="/setup/organization" class="underline">Organization setup</.link>.
              Check the repository list and the last successful sync.
            </p>
            <p :if={@github == :saved} class="mb-3 text-sm">
              If you disconnect the app, Geared uses the saved token again.
            </p>
            <.link
              id="disconnect-github"
              href="/github/installation"
              method="delete"
              data-confirm="Disconnect this organization from the GitHub App?"
              class="font-semibold text-primary hover:underline"
            >Disconnect GitHub</.link>
          <% end %>
        </section>
        <.integration
          :if={!@setup and (is_nil(@github_app) or (@github_app == :available and @github != :unset))}
          service="github"
          title={if @community, do: "GitHub token for Geared Community", else: "GitHub token"}
          state={@github}
          env="GEARED_GITHUB_TOKEN"
        >
          <:help>
            <p :if={@organization?} class="mb-2 text-sm">
              Without a GitHub App installation, Geared Cloud uses a token that you save for this organization.
            </p>
            <p :if={!@organization? and @github != :environment} class="mb-2 text-sm">
              Save a token here or set <code>GEARED_GITHUB_TOKEN</code>
              on the server. Restart Geared after you change the variable. The variable takes priority.
            </p>
            <.token_access />
          </:help>
          <.form
            for={@github_form}
            id="github-form"
            action={~p"/settings/integrations"}
            method="post"
          >
            <input type="hidden" name="workspace" value={@workspace} />
            <.input
              field={@github_form[:token]}
              label="GitHub token"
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
            action={
              if @setup, do: ~p"/settings/integrations?setup=1", else: ~p"/settings/integrations"
            }
            method="post"
          >
            <input type="hidden" name="workspace" value={@workspace} />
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
        <div
          :if={@setup or (@community and @smtp in [:saved, :environment])}
          class="flex flex-wrap items-center gap-4 mt-4 lg:col-start-2"
        >
          <.button
            :if={@smtp in [:saved, :environment]}
            id="test-email"
            variant="outline"
            phx-click="test_email"
            phx-disable-with="Sending…"
          >Send me a test email</.button>
          <.link
            :if={@setup}
            id="next-setup"
            navigate={~p"/setup"}
            class="text-sm font-semibold underline"
          >
            {if @smtp in [:saved, :environment],
              do: "Connect a laptop",
              else: "Continue without login email"}
          </.link>
        </div>
      </div>
      <section :if={!@setup} id="provider-costs" class="max-w-5xl space-y-3">
        <h2 class="font-semibold">Enterprise spend</h2>
        <p class="max-w-2xl text-sm text-muted-foreground">
          Both connections are optional. Use a separate key for each provider.
          Geared reads usage when an admin opens the report. It stores the keys encrypted and discards the reports after use.
        </p>
        <.link
          navigate={~p"/spend/providers"}
          class="inline-block text-sm font-semibold text-accent-ink hover:underline"
        >
          View enterprise spend
        </.link>
        <div class="grid items-start gap-6 lg:grid-cols-2">
          <.integration
            :for={provider <- @providers}
            service={to_string(provider.service)}
            title={provider.title}
            state={provider.state}
          >
            <:help>
              <div class="mb-3 space-y-2 text-sm text-muted-foreground">
                <%= if provider.service == :chatgpt do %>
                  <p>
                    Create a ChatGPT Admin key for your workspace. Grant only <code class="break-all">enterprise.analytics.usage.read</code>.
                  </p>
                  <p>
                    Enable Daily Usage Analytics. The report includes ChatGPT and Codex. Your plan determines whether it shows USD or credits.
                  </p>
                <% else %>
                  <p>Create a Claude Enterprise key with only <code>read:analytics</code>.</p>
                  <p>
                    Geared reads Claude Code usage costs in USD after discounts and before credits.
                  </p>
                <% end %>
              </div>
            </:help>
            <.form
              for={provider.form}
              id={"#{provider.service}-form"}
              action={~p"/settings/integrations"}
              method="post"
            >
              <input type="hidden" name="workspace" value={@workspace} />
              <.input
                :if={provider.service == :chatgpt}
                field={provider.form[:workspace_id]}
                label="ChatGPT workspace ID"
                maxlength="160"
                required
              />
              <.input
                field={provider.form[:token]}
                type="password"
                label={"#{provider.title} admin key"}
                autocomplete="new-password"
                maxlength="1024"
                required
              />
              <.button
                id={"save-#{provider.service}"}
                type="submit"
                variant="primary"
                phx-disable-with="Saving…"
              >Save key</.button>
            </.form>
          </.integration>
        </div>
      </section>
    </Layouts.app>
    """
  end

  def agent_setup(assigns) do
    ~H"""
    <section id="agent-setup" class="space-y-1 text-sm">
      <h2 class="font-semibold">OpenTelemetry for Claude Code and Codex</h2>
      <div class="flex flex-wrap gap-x-5 gap-y-2">
        <.link id="agent-rollout" href={~p"/admin/rollout#rollout"} class="underline">Start guided setup for your organization</.link>
        <.link id="personal-setup" href={~p"/setup"} class="underline">Set up your laptop</.link>
      </div>
    </section>
    """
  end

  def token_access(assigns) do
    ~H"""
    <div id="github-access" class="mb-3 space-y-2 text-sm text-muted-foreground">
      <p>
        Give the token read access to Pull requests and Contents for each repository.
        Without read access to Checks, Geared syncs pull requests but cannot show check results.
      </p>
      <p>
        Open <.link href={~p"/delivery"} class="text-foreground underline">Delivery</.link>.
        Select “Sync with GitHub”. Check the state of a pull request from an agent session.
      </p>
    </div>
    """
  end

  slot :help
  slot :inner_block, required: true
  attr :service, :string, required: true
  attr :title, :string, required: true
  attr :state, :atom, required: true
  attr :env, :string, default: nil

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
      {render_slot(@help)}
      {if @state != :environment, do: render_slot(@inner_block)}
      <.button
        :if={@state in [:saved, :unreadable]}
        id={"clear-#{@service}"}
        variant="outline"
        class="mt-3"
        phx-click="clear"
        phx-value-service={@service}
        data-confirm={
          case @service do
            "smtp" -> "Remove SMTP settings? Geared will stop sending login links."
            "github" -> "Remove the GitHub token and stop automatic sync?"
            _ -> "Remove the #{@title} key and disconnect the cost report?"
          end
        }
      >
        Remove settings
      </.button>
    </section>
    """
  end
end

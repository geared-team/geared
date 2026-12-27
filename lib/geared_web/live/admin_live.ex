defmodule GearedWeb.AdminLive do
  @moduledoc """
  Admins manage the org on two tabs. People (`/admin`): invite people, set
  their roles and manage the optional teams. People come first: one token
  for the org is enough, and teams are an option on top
  (`Geared.Accounts.teams?/0`). Rollout (`/admin/rollout`): org and team
  ingest tokens, the agent configuration for many laptops and the GitHub
  access. The tabs are one LiveView, so the token that the admin made last
  stays in the rollout configuration.
  """

  use GearedWeb, :live_view

  alias Geared.{Accounts, Ingest}
  alias GearedWeb.{AgentConfig, ClientController}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:public?, is_nil(Geared.Tenant.id()))
     |> assign(invite_form: to_form(Accounts.change_invite(), as: :invite))
     |> assign(team_form: to_form(Accounts.change_team(), as: :team))
     |> assign(token_form: token_form(), new_token: nil, agents: "both", signals: MapSet.new())
     |> load()}
  end

  # The address that agents send to, as on the setup page.
  @impl true
  def handle_params(_params, uri, socket),
    do: {:noreply, assign(socket, url: uri |> URI.parse() |> ClientController.server_url())}

  # The rollout configuration has the token that the admin made last, else
  # a placeholder for it.
  defp rollout(url, {_record, token}), do: %{url: url, token: token}
  defp rollout(url, nil), do: %{url: url, token: "<org or team token>"}

  defp load(socket) do
    users = Accounts.list_users()
    member_teams = for u <- users, t <- u.teams, into: MapSet.new(), do: t.id

    assign(socket,
      users: users,
      teams: Accounts.list_teams(),
      data_teams: if(Accounts.teams?(), do: [], else: Accounts.data_teams()),
      member_teams: member_teams,
      tokens: Accounts.list_ingest_tokens()
    )
  end

  defp owner(%{user: %{email: email}}), do: email
  defp owner(%{kind: "person"}), do: "Removed person"
  defp owner(%{team: %{name: name}}), do: "Team #{name}"
  defp owner(_token), do: "Whole org"

  defp token_form,
    do: to_form(%{"team_id" => "", "name" => "OpenTelemetry", "agents" => "both"}, as: :token)

  # Names in quotes, so a space at the end shows.
  defp quoted(names), do: Enum.map_join(names, ", ", &~s("#{&1}"))

  @impl true
  def handle_event(event, _, %{assigns: %{public?: false}} = socket)
      when event in ["invite", "set_role", "delete_user"], do: {:noreply, socket}

  def handle_event("invite", %{"invite" => params}, socket) do
    inviter = socket.assigns.current_scope.user.email

    case Accounts.invite_user(
           params,
           &(Geared.Instance.base_url() <> ~p"/users/log-in/#{&1}"),
           inviter
         ) do
      {:ok, user} ->
        {:noreply,
         socket
         |> put_flash(:info, "Geared sent an invitation to #{user.email}.")
         |> assign(invite_form: to_form(Accounts.change_invite(), as: :invite))
         |> load()}

      {:error, changeset} ->
        {:noreply, assign(socket, invite_form: to_form(changeset, as: :invite))}
    end
  end

  def handle_event("create_team", %{"team" => params}, socket) do
    case Accounts.create_team(params) do
      {:ok, _team} ->
        {:noreply,
         socket |> assign(team_form: to_form(Accounts.change_team(), as: :team)) |> load()}

      {:error, changeset} ->
        {:noreply, assign(socket, team_form: to_form(changeset, as: :team))}
    end
  end

  def handle_event("create_data_teams", _params, socket) do
    socket =
      case Accounts.create_data_teams() do
        0 -> put_flash(socket, :error, "None of the names can be a team name.")
        1 -> put_flash(socket, :info, "Teams are on, with 1 team from the data.")
        n -> put_flash(socket, :info, "Teams are on, with #{n} teams from the data.")
      end

    {:noreply, load(socket)}
  end

  def handle_event("delete_team", %{"id" => id}, socket) do
    {:ok, _} = Accounts.delete_team(Accounts.get_team!(id))
    {:noreply, load(socket)}
  end

  def handle_event("set_role", %{"row" => %{"user_id" => id, "role" => role}}, socket) do
    case Accounts.update_user_role(Accounts.get_user!(id), role) do
      {:ok, _} ->
        Geared.Instance.audit(
          socket.assigns.current_scope.user,
          "Changed the role of user #{id} to #{role}"
        )

        {:noreply, load(socket)}

      {:error, :last_admin} ->
        {:noreply, put_flash(socket, :error, "Assign another admin first.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not update this account.")}
    end
  end

  def handle_event("add_member", %{"row" => %{"user_id" => _, "team_id" => ""}}, socket),
    do: {:noreply, socket}

  def handle_event("add_member", %{"row" => %{"user_id" => id, "team_id" => team_id}}, socket) do
    Accounts.add_member(Accounts.get_user!(id), Accounts.get_team!(team_id))
    {:noreply, load(socket)}
  end

  def handle_event("remove_member", %{"user-id" => id, "team-id" => team_id}, socket) do
    Accounts.remove_member(Accounts.get_user!(id), Accounts.get_team!(team_id))
    {:noreply, load(socket)}
  end

  def handle_event("delete_user", %{"id" => id}, socket) do
    case Accounts.delete_user(Accounts.get_user!(id)) do
      {:ok, _} ->
        Geared.Instance.audit(socket.assigns.current_scope.user, "Removed user #{id}")
        {:noreply, load(socket)}

      {:error, :last_admin} ->
        {:noreply, put_flash(socket, :error, "Assign another admin first.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not update this account.")}
    end
  end

  def handle_event("finish_rollout", _, socket), do: {:noreply, reset_rollout(socket)}

  def handle_event("create_token", %{"token" => params}, %{assigns: %{new_token: nil}} = socket) do
    team = if params["team_id"] in [nil, ""], do: nil, else: Accounts.get_team!(params["team_id"])

    case Accounts.create_ingest_token(team, params) do
      {:ok, token, record} ->
        Geared.Instance.audit(
          socket.assigns.current_scope.user,
          "Created ingestion token #{record.id}"
        )

        Phoenix.PubSub.subscribe(Geared.PubSub, Ingest.rollout_topic(record.token_hash))

        {:noreply,
         socket
         |> assign(
           new_token: {record, token},
           agents: Map.get(params, "agents", "both"),
           token_form: token_form()
         )
         |> load()}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Give the token a name.")}
    end
  end

  def handle_event("create_token", _, socket), do: {:noreply, socket}

  def handle_event("revoke_token", %{"id" => id}, socket) do
    Accounts.revoke_ingest_token(id)
    Geared.Instance.audit(socket.assigns.current_scope.user, "Revoked ingestion token #{id}")

    socket =
      case socket.assigns.new_token do
        {%{id: current}, _} ->
          if(to_string(current) == id, do: reset_rollout(socket), else: socket)

        _ ->
          socket
      end

    {:noreply, load(socket)}
  end

  defp reset_rollout(socket) do
    if current = socket.assigns.new_token do
      {record, _} = current
      Phoenix.PubSub.unsubscribe(Geared.PubSub, Ingest.rollout_topic(record.token_hash))
    end

    assign(socket, new_token: nil, agents: "both", signals: MapSet.new())
  end

  @impl true
  def handle_info(
        {:rollout, hash, signal, agents},
        %{assigns: %{new_token: {%{token_hash: hash}, _}}} = socket
      ) do
    signals = Enum.reduce(agents, socket.assigns.signals, &MapSet.put(&2, {&1, signal}))
    {:noreply, assign(socket, signals: signals)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :rollout, rollout(assigns.url, assigns.new_token))

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} current_path={~p"/admin"}>
      <.page_header>
        Admin
        <:line>{if @live_action == :rollout, do: "Roll out to many laptops", else: "People"}</:line>
        <:subtitle :if={@live_action == :people}>
          Admins and leads see every person. A member sees the org totals and their own page.
        </:subtitle>
      </.page_header>

      <nav id="admin-tabs" aria-label="Admin">
        <.pill_group>
          <.link
            :for={
              {action, label, path} <- [
                {:people, "People", ~p"/admin"},
                {:rollout, "Rollout", ~p"/admin/rollout"}
              ]
            }
            id={"admin-tab-#{action}"}
            patch={path}
            aria-current={action == @live_action && "page"}
            class={pill_class()}
          >
            {label}
          </.link>
        </.pill_group>
      </nav>

      <.card :if={@live_action == :people} id="people" title="People">
        <.form
          :if={@public?}
          for={@invite_form}
          id="invite-form"
          phx-submit="invite"
          class="mb-4 flex flex-wrap items-end gap-2"
        >
          <div class="w-72">
            <.input field={@invite_form[:email]} type="email" label="Email" required />
          </div>
          <div class="w-36">
            <.input
              field={@invite_form[:role]}
              type="select"
              label="Role"
              options={Geared.Accounts.User.roles()}
            />
          </div>
          <.button variant="primary" class="mb-2">Send the invitation</.button>
        </.form>

        <div class="overflow-x-auto">
          <table :if={@users != []} class="w-full text-sm">
            <thead>
              <tr>
                <.th>Email</.th>
                <.th>Role</.th>
                <.th>Status</.th>
                <.th :if={@teams != []}>Teams</.th>
                <.th></.th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={user <- @users}
                id={"user-#{user.id}"}
                class="border-t border-border align-top"
              >
                <td class="py-2.5 pr-4 text-xs">{user.email}</td>
                <td class="py-2 pr-4">
                  <span :if={!@public?}>{user.role}</span>
                  <.form
                    :if={@public?}
                    for={to_form(%{"user_id" => user.id, "role" => user.role}, as: :row)}
                    id={"role-#{user.id}"}
                    phx-change="set_role"
                  >
                    <input type="hidden" name="row[user_id]" value={user.id} />
                    <.input
                      type="select"
                      name="row[role]"
                      id={"role-select-#{user.id}"}
                      value={user.role}
                      options={Geared.Accounts.User.roles()}
                    />
                  </.form>
                </td>
                <td class="py-2.5 pr-4 text-xs text-muted-foreground">
                  {if user.confirmed_at, do: "active", else: "invited"}
                </td>
                <td :if={@teams != []} class="py-2 pr-4">
                  <div class="flex flex-wrap items-center gap-1.5">
                    <span
                      :for={team <- user.teams}
                      class="inline-flex items-center gap-1 rounded-full border border-border px-2 py-0.5 text-xs"
                    >
                      {team.name}
                      <button
                        type="button"
                        phx-click="remove_member"
                        phx-value-user-id={user.id}
                        phx-value-team-id={team.id}
                        class="cursor-pointer text-muted-foreground hover:text-destructive"
                        aria-label={"Remove from #{team.name}"}
                      >
                        <.icon name="hero-x-mark-micro" class="size-3" />
                      </button>
                    </span>
                  </div>
                  <.form
                    for={to_form(%{"user_id" => user.id, "team_id" => ""}, as: :row)}
                    id={"member-#{user.id}"}
                    phx-change="add_member"
                    class="mt-1.5 max-w-48"
                  >
                    <input type="hidden" name="row[user_id]" value={user.id} />
                    <.input
                      type="select"
                      name="row[team_id]"
                      id={"member-select-#{user.id}"}
                      value=""
                      options={
                        [{"Add to a team", ""}] ++
                          for(
                            t <- @teams,
                            t.id not in Enum.map(user.teams, & &1.id),
                            do: {t.name, t.id}
                          )
                      }
                    />
                  </.form>
                </td>
                <td class="py-2 text-right">
                  <.button
                    :if={@public?}
                    variant="ghost"
                    phx-click="delete_user"
                    phx-value-id={user.id}
                    data-confirm={"Remove #{user.email}?"}
                  >
                    Remove
                  </.button>
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@users == []}>
            Nobody yet. Geared is open to everyone until the first person exists, so invite yourself first, as an admin.
          </.empty>
        </div>
      </.card>

      <.card :if={@live_action == :rollout} id="rollout" title="Set up OpenTelemetry">
        <p class="max-w-3xl text-sm">
          Collect logs and metrics without installing the Geared client. Members can see shared settings. Use an organization or team token.
        </p>
        <h3 id="tokens" class="mt-4 font-semibold">1. Choose agents and create an ingest token</h3>
        <p :if={!@new_token} class="my-2 text-sm text-muted-foreground">
          Leave the team blank for organization-wide settings. After you create the first token, Geared rejects requests without a token.
        </p>
        <.form
          :if={!@new_token}
          for={@token_form}
          id="token-form"
          phx-submit="create_token"
          class="flex flex-wrap items-end gap-2"
        >
          <div>
            <.input
              type="select"
              field={@token_form[:agents]}
              label="Agents"
              options={[
                {"Claude Code and Codex", "both"},
                {"Claude Code", "claude_code"},
                {"Codex", "codex"}
              ]}
            />
          </div>
          <div class="w-64">
            <.input field={@token_form[:name]} label="Name" required />
          </div>
          <div :if={@teams != []} class="w-48">
            <.input
              field={@token_form[:team_id]}
              type="select"
              label="Team (optional)"
              options={[{"No team", ""}] ++ Enum.map(@teams, &{&1.name, &1.id})}
            />
          </div>
          <.button variant="primary" class="mb-2" phx-disable-with="Creating…">Create token and settings</.button>
        </.form>

        <details :if={@new_token} id="new-token" class="mt-3 text-sm">
          <summary class="cursor-pointer">
            Show token for {elem(@new_token, 0).name} · {owner(elem(@new_token, 0))}
          </summary>
          <pre class="mt-2 select-all overflow-x-auto"><code>{elem(@new_token, 1)}</code></pre>
        </details>
        <p :if={@new_token} class="mt-2 text-sm">
          Keep this page open. Reloading hides the token and stops this check.
        </p>
        <details
          id={if @new_token, do: "rollout-settings", else: "rollout-preview"}
          open={@new_token != nil}
          class="mt-5"
        >
          <summary class="cursor-pointer font-semibold">
            {if @new_token,
              do: "2. Apply the settings",
              else: "Preview the settings or use an existing token"}
          </summary>
          <p :if={!@new_token} class="mt-2 text-sm text-muted-foreground">
            Create a token above to fill the templates and start verification. For an existing token, replace each placeholder manually.
          </p>
          <section
            :if={@agents in ["both", "claude_code"]}
            id="claude-guide"
            class="border-b border-border pb-5"
          >
            <h3 class="mt-4 text-sm font-semibold">Claude Code on Team or Enterprise</h3>
            <ol class="mt-1 max-w-3xl list-decimal space-y-1 pl-5 text-sm text-muted-foreground">
              <li>
                As an owner, open Organization settings &gt; Claude Code &gt; Managed settings. See the <a
                  href="https://code.claude.com/docs/en/server-managed-settings"
                  class="underline"
                  target="_blank"
                  rel="noreferrer"
                >Claude Code guide</a>.
              </li>
              <li>Merge these keys into one <code>env</code> object. Keep unrelated settings.</li>
              <li>
                Check for separate endpoints, protocols or headers for logs and metrics. If the Enterprise console sets a collector, check its destination first.
              </li>
              <li>Save the settings.</li>
            </ol>
            <pre
              id="claude-console"
              class="mt-3 select-all overflow-x-auto rounded-xl border border-border bg-background p-4 font-mono text-xs leading-relaxed"
            ><code>{AgentConfig.claude_settings(@rollout)}</code></pre>

            <div :if={@new_token} class="mt-3 flex flex-wrap gap-3">
              <GearedWeb.Table.copy
                id={"copy-claude-#{elem(@new_token, 0).id}"}
                text="claude-console"
              />
              <a
                href="https://claude.ai/admin-settings/claude-code"
                target="_blank"
                rel="noreferrer"
                class="inline-flex items-center gap-1 font-medium text-primary underline hover:no-underline"
              >Open Claude Code settings
              <.icon name="hero-arrow-top-right-on-square-micro" class="size-4" /></a>
            </div>
          </section>
          <section :if={@agents in ["both", "codex"]} id="codex-guide">
            <h3 class="mt-4 text-sm font-semibold">Codex in supported ChatGPT workspaces</h3>
            <ol class="mt-1 max-w-3xl list-decimal space-y-1 pl-5 text-sm text-muted-foreground">
              <li>
                Open Admin Console &gt; Agent security &gt; Edit as TOML. Select Global <code>requirements.toml</code>. Check the
                <a
                  href="https://learn.chatgpt.com/docs/enterprise/managed-configuration"
                  class="underline"
                  target="_blank"
                  rel="noreferrer"
                >supported settings</a>
                for your workspace.
              </li>
              <li>
                Merge these keys into one <code>[otel]</code>
                block. Keep unrelated requirements. Do not duplicate keys.
              </li>
              <li>
                Apply the policy. Only supported Codex clients receive it when users sign in to the workspace.
              </li>
            </ol>
            <pre
              id="codex-console"
              class="mt-3 select-all overflow-x-auto rounded-xl border border-border bg-background p-4 font-mono text-xs leading-relaxed"
            ><code>{AgentConfig.codex_toml(@rollout)}</code></pre>

            <div :if={@new_token} class="mt-3 flex flex-wrap gap-3">
              <GearedWeb.Table.copy id={"copy-codex-#{elem(@new_token, 0).id}"} text="codex-console" />
              <a
                href="https://admin.openai.com/"
                target="_blank"
                rel="noreferrer"
                class="inline-flex items-center gap-1 font-medium text-primary underline hover:no-underline"
              >Open OpenAI Admin Console
              <.icon name="hero-arrow-top-right-on-square-micro" class="size-4" /></a>
            </div>
          </section>
        </details>
        <section :if={@new_token} id="verify-rollout" class="mt-6 border-t border-border pt-4">
          <h3 class="font-semibold">3. Verify the connection</h3>
          <p class="my-2 text-sm">
            Restart each agent on a test computer. Send a prompt. Metrics can take a minute. This check only counts data sent with the new token while this page is open.
          </p>
          <div aria-live="polite">
            <div
              :for={{agent, label} <- [{"claude_code", "Claude Code"}, {"codex", "Codex"}]}
              :if={@agents in ["both", agent]}
              id={"verify-#{agent}"}
              class="grid gap-2 py-2 text-sm sm:grid-cols-3"
            >
              <strong>{label}</strong>
              <span
                :for={signal <- ["logs", "metrics"]}
                id={"verify-#{agent}-#{signal}"}
                class={
                  if MapSet.member?(@signals, {agent, signal}),
                    do: "font-semibold text-primary",
                    else: "text-muted-foreground"
                }
              >
                {if MapSet.member?(@signals, {agent, signal}),
                  do: "#{String.capitalize(signal)} received",
                  else: "Waiting for #{signal}"}
              </span>
            </div>
          </div>
          <p class="my-3 text-sm text-muted-foreground">
            If nothing arrives, check the workspace, endpoint and token. A single connection does not confirm every laptop.
          </p>
          <.button id="finish-rollout" phx-click="finish_rollout">Finish and hide token</.button>
        </section>
      </.card>

      <.card :if={@live_action == :rollout and @tokens != []} id="ingest-tokens" title="Ingest tokens">
        <div class="mt-4 overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Name</.th>
                <.th>For</.th>
                <.th>Made</.th>
                <.th>Last used</.th>
                <.th>Status</.th>
                <.th></.th>
              </tr>
            </thead>
            <tbody>
              <tr :for={t <- @tokens} id={"token-#{t.id}"} class="border-t border-border">
                <td class="py-2.5 pr-4">{t.name}</td>
                <td class="py-2.5 pr-4 text-xs">{owner(t)}</td>
                <td class="py-2.5 pr-4 text-xs text-muted-foreground">
                  {Calendar.strftime(t.inserted_at, "%Y-%m-%d")}
                </td>
                <td class="py-2.5 pr-4 text-xs text-muted-foreground">{last_used(t)}</td>
                <td class="py-2.5 pr-4 text-xs">
                  {if t.revoked_at, do: "revoked", else: "active"}
                </td>
                <td class="py-2 text-right">
                  <.button
                    :if={is_nil(t.revoked_at)}
                    variant="ghost"
                    phx-click="revoke_token"
                    phx-value-id={t.id}
                    data-confirm={"Revoke #{t.name}? Agents that use it stop sending data."}
                  >
                    Revoke
                  </.button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </.card>

      <.card :if={@live_action == :rollout} id="managed-devices" title="Device management and hooks">
        <ol class="max-w-3xl list-decimal space-y-1 pl-5 text-sm text-muted-foreground">
          <li>
            Use your device management tool to install <code>geared</code>
            on each laptop. Put it on each user's PATH.
          </li>
          <li>
            For local settings, run <code>geared install --server {@url} --token-stdin</code>
            as each user. Supply the same ingest token through standard input.
          </li>
          <li>
            The client configures hooks and OpenTelemetry for Claude Code. It also configures Codex if
            <code>~/.codex</code>
            exists.
          </li>
        </ol>
        <p class="mt-3 max-w-3xl text-sm text-muted-foreground">
          For managed files, skip the install command. Back up the files before you distribute the blocks below. In each user's <code>~/.geared/config.json</code>, set
          <code>server</code>
          to <code>{@url}</code>. Set <code>token</code>
          to the same ingest token. Restrict access to that user.
        </p>
        <p class="mt-2 max-w-3xl text-sm text-muted-foreground">
          Keep unrelated settings and hooks. Add each Geared hook only once.
        </p>

        <h3 class="mt-4 text-sm font-semibold">Claude Code: managed-settings.json</h3>
        <p class="mt-1 max-w-3xl text-sm text-muted-foreground">
          Merge the <code>env</code>
          keys and <code>hooks</code>
          lists into <code>managed-settings.json</code>. If the console supplies OpenTelemetry, merge only the hooks. Use
          <code>/Library/Application Support/ClaudeCode/</code>
          on macOS, <code>/etc/claude-code/</code>
          on Linux or <code>C:\Program Files\ClaudeCode\</code>
          on Windows.
        </p>
        <pre
          id="claude-managed"
          class="mt-3 select-all overflow-x-auto rounded-xl border border-border bg-background p-4 font-mono text-xs leading-relaxed"
        ><code>{AgentConfig.claude_managed(@rollout)}</code></pre>

        <h3 class="mt-4 text-sm font-semibold">Codex: config.toml and hooks.json</h3>
        <p class="mt-1 max-w-3xl text-sm text-muted-foreground">
          If the console does not supply OpenTelemetry, merge the
          <a href="#codex-console" class="underline">[otel] block</a>
          into <code>~/.codex/config.toml</code>. Merge these hook lists into
          <code>~/.codex/hooks.json</code>
          or <code>/etc/codex/hooks.json</code>
          for all users.
        </p>
        <pre
          id="codex-managed"
          class="mt-3 select-all overflow-x-auto rounded-xl border border-border bg-background p-4 font-mono text-xs leading-relaxed"
        ><code>{AgentConfig.codex_hooks(@rollout)}</code></pre>
        <p class="mt-3 max-w-3xl text-sm">
          Ask users to restart each agent. In Codex, open <code>/hooks</code>. Trust the Geared hooks. Send a prompt to each agent. In <.link
            navigate={~p"/setup#first-event"}
            class="underline"
          >Setup</.link>, check for new times under OpenTelemetry and Hook for each agent.
        </p>
      </.card>

      <.card :if={@live_action == :rollout} id="cursor" title="Cursor">
        <p id="cursor-export" class="mt-1 max-w-3xl text-sm text-muted-foreground">
          Enterprise plan: in the Cursor team settings, point the OpenTelemetry export at
          <code>{@url}</code>
          with an org or team token as the bearer header. It adds tokens and cost.
        </p>
      </.card>

      <.card :if={@live_action == :rollout} id="github" title="Link pull requests">
        <.link
          :if={!@public?}
          href="/setup/organization"
          class="font-semibold text-primary hover:underline"
        >Check GitHub access and linked pull requests</.link>
        <p :if={@public?} class="max-w-3xl text-sm text-muted-foreground">
          <.link :if={@current_scope.user} navigate={~p"/settings/integrations"} class="underline">Save a GitHub token in Integrations</.link><span :if={
            @current_scope.user
          }> or use the server variable below. </span>Give the token read access to Pull requests and Contents. Restart Geared if you change the variable.
        </p>
        <pre
          :if={@public?}
          class="mt-3 select-all overflow-x-auto rounded-xl border border-border bg-background p-4 font-mono text-xs"
        ><code>GEARED_GITHUB_TOKEN=&lt;a token that can read pull requests&gt;</code></pre>
      </.card>

      <.card
        :if={@live_action == :people && @data_teams != []}
        id="data-teams"
        title="Team names in your data"
      >
        <p class="mb-3 text-sm text-muted-foreground">
          Create these teams to turn on the team filter and breakdowns. A team gets every session that carries its name.
        </p>
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Name</.th>
                <.th>People</.th>
                <.th>Last seen</.th>
                <.th>Note</.th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={{row, i} <- Enum.with_index(@data_teams)}
                id={"data-team-#{i}"}
                class="border-t border-border align-top"
              >
                <td class="py-2.5 pr-4">{row.name || hd(row.spellings)}</td>
                <td class="py-2.5 pr-4 tabular-nums">{row.people}</td>
                <td class="py-2.5 pr-4 text-xs text-muted-foreground">
                  {row.last_seen && Calendar.strftime(row.last_seen, "%b %-d, %Y")}
                </td>
                <td class="space-y-1 py-2.5 text-xs text-muted-foreground">
                  <p :if={is_nil(row.name)} id={"data-team-#{i}-invalid"}>
                    Geared cannot make a team with this name. The team filter still shows it.
                  </p>
                  <p :if={row.name && length(row.spellings) > 1} id={"data-team-#{i}-spellings"}>
                    Also sent as {quoted(List.delete(row.spellings, row.name))}. The team gets the data of every spelling.
                  </p>
                  <p :if={row.shared > 0} id={"data-team-#{i}-shared"}>
                    {if row.shared == 1,
                      do: "1 person also sends",
                      else: "#{row.shared} people also send"} under another name.
                  </p>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <.button
          :if={Enum.any?(@data_teams, & &1.name)}
          id="create-data-teams"
          variant="primary"
          class="mt-4"
          phx-click="create_data_teams"
        >
          Create these teams
        </.button>
      </.card>

      <.card :if={@live_action == :people} id="teams" title="Teams (optional)" class="max-w-3xl">
        <p class="mb-3 text-sm text-muted-foreground">
          Teams add a team filter and breakdowns to the pages.
        </p>
        <.form for={@team_form} id="team-form" phx-submit="create_team" class="flex items-end gap-2">
          <div class="flex-1">
            <.input
              field={@team_form[:name]}
              label="New team, the same as team.name"
              placeholder="platform"
            />
          </div>
          <.button class="mb-2">Add the team</.button>
        </.form>
        <ul :if={@teams != []} class="mt-3 divide-y divide-border text-sm">
          <li
            :for={team <- @teams}
            id={"team-#{team.id}"}
            class="flex flex-wrap items-center justify-between gap-2 py-2"
          >
            <span>
              {team.name}
              <span
                :if={!team.admin_made and !MapSet.member?(@member_teams, team.id)}
                id={"team-#{team.id}-unused"}
                class="ml-2 text-xs text-muted-foreground"
              >
                Made by the old setup page. It does not turn the team views on.
              </span>
            </span>
            <.button
              variant="ghost"
              phx-click="delete_team"
              phx-value-id={team.id}
              data-confirm={"Remove the team #{team.name}? Its tokens keep working without a team."}
            >
              Remove
            </.button>
          </li>
        </ul>
      </.card>
    </Layouts.app>
    """
  end
end

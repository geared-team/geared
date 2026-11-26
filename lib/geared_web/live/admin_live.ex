defmodule GearedWeb.AdminLive do
  @moduledoc "Admins invite people, set their roles and teams, and manage teams and ingest tokens."

  use GearedWeb, :live_view

  alias Geared.Accounts

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(invite_form: to_form(Accounts.change_invite(), as: :invite))
     |> assign(team_form: to_form(Accounts.change_team(), as: :team))
     |> assign(token_form: token_form(), new_token: nil)
     |> load()}
  end

  defp load(socket) do
    assign(socket,
      users: Accounts.list_users(),
      teams: Accounts.list_teams(),
      tokens: Accounts.list_ingest_tokens()
    )
  end

  defp token_form, do: to_form(%{"team_id" => "", "name" => ""}, as: :token)

  @impl true
  def handle_event("invite", %{"invite" => params}, socket) do
    case Accounts.invite_user(params, &url(~p"/users/log-in/#{&1}")) do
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

  def handle_event("set_role", %{"row" => %{"user_id" => id, "role" => role}}, socket) do
    {:ok, _} = Accounts.update_user_role(Accounts.get_user!(id), role)
    {:noreply, load(socket)}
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
    {:ok, _} = Accounts.delete_user(Accounts.get_user!(id))
    {:noreply, load(socket)}
  end

  def handle_event("create_token", %{"token" => %{"team_id" => ""}}, socket),
    do: {:noreply, put_flash(socket, :error, "Choose a team for the token.")}

  def handle_event("create_token", %{"token" => %{"team_id" => team_id} = params}, socket) do
    case Accounts.create_ingest_token(Accounts.get_team!(team_id), params) do
      {:ok, token, record} ->
        {:noreply,
         socket
         |> assign(new_token: {record, token}, token_form: token_form())
         |> load()}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Give the token a name.")}
    end
  end

  def handle_event("revoke_token", %{"id" => id}, socket) do
    Accounts.revoke_ingest_token(id)
    {:noreply, socket |> assign(new_token: nil) |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow="Admin">
        People and teams
        <:subtitle>
          Invite people by email. A lead sees the data of their teams. A member sees the aggregate pages of their teams and their own person page. An admin sees everything.
        </:subtitle>
      </.page_header>

      <div class="grid gap-6 lg:grid-cols-3">
        <.card id="invite" title="Invite a person">
          <.form for={@invite_form} id="invite-form" phx-submit="invite">
            <.input field={@invite_form[:email]} type="email" label="Email" required />
            <.input
              field={@invite_form[:role]}
              type="select"
              label="Role"
              options={Geared.Accounts.User.roles()}
            />
            <.button variant="primary" class="mt-2">Send the invitation</.button>
          </.form>
        </.card>

        <.card id="teams" title="Teams" class="lg:col-span-2">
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
          <div class="mt-3 flex flex-wrap gap-2">
            <span
              :for={team <- @teams}
              id={"team-#{team.id}"}
              class="rounded-full border border-border px-3 py-1 font-mono text-xs"
            >
              {team.name}
            </span>
            <.empty :if={@teams == []}>No teams yet.</.empty>
          </div>
        </.card>
      </div>

      <.card id="tokens" title="Ingest tokens">
        <p class="mb-4 max-w-3xl text-sm text-muted-foreground">
          Agents send a token in <code>Authorization: Bearer &lt;token&gt;</code>. The token decides the team of the data, whatever
          <code>team.name</code>
          the agent sends. After the first token, Geared refuses data without a valid token, also when you revoke all tokens.
        </p>

        <div
          :if={@new_token}
          id="new-token"
          class="mb-4 rounded-xl border border-ring bg-background p-4"
        >
          <p class="text-sm">
            The token for <strong>{elem(@new_token, 0).team.name}</strong>. Copy it now. Geared shows it only once.
          </p>
          <pre class="mt-2 select-all overflow-x-auto font-mono text-xs"><code>{elem(@new_token, 1)}</code></pre>
        </div>

        <.form
          :if={@teams != []}
          for={@token_form}
          id="token-form"
          phx-submit="create_token"
          class="flex flex-wrap items-end gap-2"
        >
          <div class="w-48">
            <.input
              field={@token_form[:team_id]}
              type="select"
              label="Team"
              options={[{"Choose a team", ""}] ++ Enum.map(@teams, &{&1.name, &1.id})}
            />
          </div>
          <div class="w-64">
            <.input field={@token_form[:name]} label="Name" placeholder="laptops" />
          </div>
          <.button variant="primary" class="mb-2">Make a token</.button>
        </.form>
        <.empty :if={@teams == []}>Add a team first.</.empty>

        <div :if={@tokens != []} class="mt-4 overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Name</.th>
                <.th>Team</.th>
                <.th>Made</.th>
                <.th>Status</.th>
                <.th></.th>
              </tr>
            </thead>
            <tbody>
              <tr :for={t <- @tokens} id={"token-#{t.id}"} class="border-t border-border">
                <td class="py-2.5 pr-4">{t.name}</td>
                <td class="py-2.5 pr-4 font-mono text-xs">{t.team.name}</td>
                <td class="py-2.5 pr-4 font-mono text-xs text-muted-foreground">
                  {Calendar.strftime(t.inserted_at, "%Y-%m-%d")}
                </td>
                <td class="py-2.5 pr-4 font-mono text-xs">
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

      <.card id="people" title="People">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Email</.th>
                <.th>Role</.th>
                <.th>Teams</.th>
                <.th>Status</.th>
                <.th></.th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={user <- @users}
                id={"user-#{user.id}"}
                class="border-t border-border align-top"
              >
                <td class="py-2.5 pr-4 font-mono text-xs">{user.email}</td>
                <td class="py-2 pr-4">
                  <.form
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
                <td class="py-2 pr-4">
                  <div class="flex flex-wrap items-center gap-1.5">
                    <span
                      :for={team <- user.teams}
                      class="inline-flex items-center gap-1 rounded-full border border-border px-2 py-0.5 font-mono text-xs"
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
                    :if={@teams != []}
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
                <td class="py-2.5 pr-4 font-mono text-xs text-muted-foreground">
                  {if user.confirmed_at, do: "active", else: "invited"}
                </td>
                <td class="py-2 text-right">
                  <.button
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
    </Layouts.app>
    """
  end
end

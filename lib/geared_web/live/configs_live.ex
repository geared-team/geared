defmodule GearedWeb.ConfigsLive do
  @moduledoc """
  Compares sessions by the configuration that the agent started with
  (`Geared.Analytics.Configs`): one `GearedWeb.Table` of configurations,
  and the named groups of configurations side by side. An admin selects
  configurations and names them as a group, for example "with the
  security MCP".
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Activity
  alias Geared.Analytics.Configs
  alias GearedWeb.Table

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, selected: MapSet.new(), form: group_form(), saved: 0)}
  end

  defp number_columns,
    do: [
      %{key: "sessions", label: "Sessions", numeric: true, csv: & &1.sessions},
      %{
        key: "spend_per_session",
        label: "Spend per session (USD)",
        numeric: true,
        csv: & &1.spend_per_session
      },
      %{key: "merged", label: "Merged changes", numeric: true, csv: & &1.merged},
      %{
        key: "spend_per_change",
        label: "Spend per merged pull request (variant, USD)",
        numeric: true,
        csv: & &1.spend_per_change
      },
      %{key: "survival", label: "Survival", numeric: true, csv: & &1.survival}
    ]

  @doc "The columns of the configuration table and of its CSV export."
  def columns do
    [
      %{key: "fingerprint", label: "Fingerprint", numeric: false, csv: & &1.fingerprint},
      %{key: nil, label: "Files", numeric: false, csv: &files/1},
      %{key: "first_seen", label: "First seen", numeric: false, csv: & &1.first_seen}
    ] ++ number_columns()
  end

  @doc "The columns of the group table and of its CSV export."
  def group_columns do
    [
      %{key: nil, label: "Group", numeric: false, csv: &group_name/1},
      %{key: nil, label: "Configurations", numeric: true, csv: &length(&1.fingerprints)}
    ] ++ Enum.map(number_columns(), &%{&1 | key: nil})
  end

  @doc "All rows of the configuration or the group table for `params`, for the CSV export."
  def export(range, access, params) do
    page = Configs.page(DateRange.filters(range, access), Configs.list_groups())

    case params["table"] do
      "config-groups" ->
        {:ok, "config-groups", group_columns(), page.groups}

      _ ->
        {:ok, "configs", columns(), Table.sort(page.configs, table(params), columns())}
    end
  end

  defp table(params), do: Table.params(params, columns(), {"first_seen", "desc"})

  defp files(c), do: c.parts |> Map.keys() |> Enum.sort() |> Enum.join(", ")
  defp group_name(%{group: nil}), do: "In no group"
  defp group_name(%{group: g}), do: g.name

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load(&1, params))
  end

  @impl true
  def handle_info({:ingested, _}, socket),
    do: {:noreply, load(socket, socket.assigns.range.query)}

  @impl true
  def handle_event("toggle", %{"fingerprint" => fp}, socket) do
    selected = socket.assigns.selected

    selected =
      if MapSet.member?(selected, fp),
        do: MapSet.delete(selected, fp),
        else: MapSet.put(selected, fp)

    {:noreply, assign(socket, selected: selected)}
  end

  def handle_event(event, params, socket) when event in ["save_group", "delete_group"] do
    if admin?(socket.assigns.current_scope),
      do: admin_event(event, params, socket),
      else: {:noreply, put_flash(socket, :error, "Only an admin can name or delete groups.")}
  end

  defp admin_event("save_group", %{"group" => %{"name" => name}}, socket) do
    attrs = %{name: name, fingerprints: MapSet.to_list(socket.assigns.selected)}

    case Configs.create_group(attrs) do
      {:ok, group} ->
        {:noreply,
         socket
         |> assign(selected: MapSet.new(), form: group_form(), saved: socket.assigns.saved + 1)
         |> put_flash(:info, "Saved the group #{group.name}.")
         |> load(socket.assigns.range.query)}

      {:error, changeset} ->
        {:noreply,
         assign(socket, form: to_form(Map.put(changeset, :action, :insert), as: :group))}
    end
  end

  defp admin_event("delete_group", %{"id" => id}, socket) do
    Configs.delete_group(id)
    {:noreply, load(socket, socket.assigns.range.query)}
  end

  defp admin?(%{role: "admin"}), do: true
  defp admin?(_scope), do: false

  defp group_form, do: to_form(Configs.change_group(), as: :group)

  defp load(socket, params) do
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access)
    page = Configs.page(filters, Configs.list_groups())
    {rows, t} = page.configs |> Table.sort(table(params), columns()) |> Table.slice(table(params))

    assign(socket,
      rows: rows,
      table: t,
      groups: page.groups,
      columns: columns(),
      admin?: admin?(socket.assigns.current_scope),
      gap: if(page.configs == [], do: Geared.Analytics.Health.gap(filters, :config)),
      min: Configs.min_sessions(),
      synced: GearedWeb.Freshness.pull_requests()
    )
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Configurations">
        Did the change pay off?
        <:subtitle>
          The hook sends hashes of CLAUDE.md and AGENTS.md and the names of the installed skills when a session starts. Sessions with the same files form a configuration. An admin can name a set of configurations as a group, and the page compares the groups.
        </:subtitle>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <.card id="config-groups" title="Named groups">
        <div :if={@groups != []} class="mb-3">
          <Table.tools
            for="config-groups-table"
            export="config-groups"
            range={@range}
            total={length(@groups)}
          />
        </div>
        <div :if={@groups != []} class="relative overflow-x-auto">
          <table id="config-groups-table" class="w-full min-w-[760px] text-sm">
            <thead>
              <tr>
                <.th :for={c <- group_columns()} numeric={c.numeric}>{c.label}</.th>
                <.th :if={@admin?}><span class="sr-only">Delete</span></.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={g <- @groups}
                id={"group-#{if g.group, do: g.group.id, else: "none"}"}
                class="border-t border-border"
              >
                <td class={["py-2.5 pr-4 font-medium", !g.group && "text-muted-foreground"]}>
                  {group_name(g)}
                  <.low_confidence
                    :if={g.sessions < @min}
                    id={"group-#{if g.group, do: g.group.id, else: "none"}-low-confidence"}
                    class="block"
                    n={g.sessions}
                    unit="sessions"
                  />
                </td>
                <td
                  class="py-2.5 pr-4 text-right tabular-nums"
                  title={Enum.join(g.fingerprints, ", ")}
                >
                  {length(g.fingerprints)}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  <.link
                    :if={g.group && g.sessions > 0}
                    navigate={Filters.path(@range, @access, "/sessions", config_group: g.group.name)}
                    class="underline decoration-border underline-offset-2 hover:text-accent-ink"
                  >
                    {g.sessions}
                  </.link>
                  <span :if={!g.group || g.sessions == 0}>{g.sessions}</span>
                </td>
                <.numbers row={g} />
                <td :if={@admin?} class="py-2.5 text-right">
                  <button
                    :if={g.group}
                    id={"delete-group-#{g.group.id}"}
                    type="button"
                    phx-click="delete_group"
                    phx-value-id={g.group.id}
                    data-confirm={"Delete the group #{g.group.name}? The configurations stay."}
                    class="rounded p-1 text-muted-foreground transition hover:bg-muted hover:text-foreground"
                    aria-label={"Delete the group #{g.group.name}"}
                  >
                    <.icon name="hero-trash-micro" class="size-4" />
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <.empty :if={@groups == []}>
          No named group yet. {if @admin?,
            do: "Select configurations in the table below and name them.",
            else: "An admin can name a set of configurations."}
        </.empty>
        <p class="mt-3 text-xs text-muted-foreground">
          A group has the sessions of all its configurations, each session once. A group with fewer than {@min} sessions is low confidence, and the page shows its numbers. "In no group" has the sessions of the other configurations. A difference between groups is what Geared observed, not a cause.
        </p>
      </.card>

      <.card id="configs" title={"#{Table.count(@table.total)} configurations"} synced={@synced}>
        <.form
          :if={@admin? and @rows != []}
          for={@form}
          id="group-form"
          phx-submit="save_group"
          class="mb-4 flex flex-wrap items-end gap-3"
        >
          <div class="w-full max-w-xs">
            <%!-- A new ID after a save gives an empty field, also when it has the focus. --%>
            <.input
              id={"group-name-#{@saved}"}
              field={@form[:name]}
              type="text"
              label="Name the selected configurations"
              placeholder="With the security MCP"
            />
          </div>
          <.button id="save-group" disabled={MapSet.size(@selected) == 0} class="mb-2">
            Save group of {MapSet.size(@selected)}
          </.button>
          <p
            :for={msg <- Enum.map(@form[:fingerprints].errors, &translate_error/1)}
            class="mb-2 text-xs text-destructive"
          >
            {String.capitalize(msg)}.
          </p>
        </.form>

        <div :if={@rows != []} class="mb-3">
          <Table.tools for="configs-table" export="configs" range={@range} total={@table.total} />
        </div>
        <div class="relative overflow-x-auto">
          <table :if={@rows != []} id="configs-table" class="w-full min-w-[860px] text-sm">
            <thead>
              <tr>
                <.th :if={@admin?}><span class="sr-only">Select</span></.th>
                <Table.header :for={c <- @columns} column={c} table={@table} range={@range} />
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr :for={c <- @rows} id={"config-#{c.fingerprint}"} class="border-t border-border">
                <td :if={@admin?} class="py-2.5 pr-3">
                  <input
                    id={"select-#{c.fingerprint}"}
                    type="checkbox"
                    phx-click="toggle"
                    phx-value-fingerprint={c.fingerprint}
                    checked={MapSet.member?(@selected, c.fingerprint)}
                    aria-label={"Select #{c.fingerprint}"}
                    class="size-4 rounded border-input accent-[var(--primary)]"
                  />
                </td>
                <td class="py-2.5 pr-4">
                  {c.fingerprint}
                  <.low_confidence
                    :if={c.sessions < @min}
                    id={"config-#{c.fingerprint}-low-confidence"}
                    class="block"
                    n={c.sessions}
                    unit="sessions"
                  />
                </td>
                <td class="py-2.5 pr-4 text-muted-foreground">{files(c)}</td>
                <td class="py-2.5 pr-4 text-muted-foreground">{ago(c.first_seen)}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  <.link
                    id={"config-#{c.fingerprint}-sessions"}
                    navigate={Filters.path(@range, @access, "/sessions", config: c.fingerprint)}
                    class="underline decoration-border underline-offset-2 hover:text-accent-ink"
                  >
                    {c.sessions}
                  </.link>
                </td>
                <.numbers row={c} />
              </tr>
            </tbody>
          </table>
          <Table.pager :if={@rows != []} id="configs-pager" table={@table} range={@range} />
          <.empty :if={@rows == []}>
            No configuration yet. The SessionStart hook from the setup page sends it.
          </.empty>
          <GearedWeb.HealthLive.gap id="configs-gap" signal={:config} gap={@gap} />
        </div>
        <p class="mt-3 text-xs text-muted-foreground">
          A configuration with fewer than {@min} sessions is low confidence. The kind of task explains much of a difference, so compare groups of the same team and repository.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  attr :row, :map, required: true

  # The numbers after the sessions, in the order of the columns.
  defp numbers(assigns) do
    ~H"""
    <td class="py-2.5 pr-4 text-right tabular-nums">{money(@row.spend_per_session)}</td>
    <td class="py-2.5 pr-4 text-right tabular-nums">{@row.merged}</td>
    <td class="py-2.5 pr-4 text-right tabular-nums">{money(@row.spend_per_change)}</td>
    <td class="py-2.5 pr-4 text-right tabular-nums">
      {if @row.survival, do: "#{round(@row.survival * 100)}%", else: "–"}
    </td>
    """
  end

  defp money(nil), do: "–"
  defp money(v), do: usd(v)
end

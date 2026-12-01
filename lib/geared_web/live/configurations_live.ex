defmodule GearedWeb.ConfigurationsLive do
  @moduledoc """
  What each configuration of the window holds, and what changed from the
  configuration before it (`Geared.Analytics.Configs.configs/1`). The
  practices page links here with one line. Only admins and leads can open
  the page, as for the practices page.

  Admins select configurations here and name them as a group. The
  practices page then compares the sessions of each group with the other
  sessions. Only admins name groups: the server checks the role on each
  save, not only the form.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "90d"}

  alias Geared.Analytics.Configs
  alias GearedWeb.{PageAnswer, Table}

  @doc """
  The columns of the CSV export of the configuration list. A list that the
  client did not send is empty, and a list that it sent empty is "none".
  """
  def columns do
    [
      %{key: nil, label: "Configuration", numeric: false, csv: & &1.fingerprint},
      %{key: nil, label: "Files", numeric: false, csv: &Enum.join(&1.contents.files, ", ")},
      %{key: nil, label: "Skills", numeric: false, csv: &names(&1.contents.skills)},
      %{key: nil, label: "MCP servers", numeric: false, csv: &names(&1.contents.mcp_servers)},
      %{key: nil, label: "Plugins", numeric: false, csv: &names(&1.contents.plugins)},
      %{key: nil, label: "Allow rules", numeric: true, csv: & &1.contents.rules["allow"]},
      %{key: nil, label: "Deny rules", numeric: true, csv: & &1.contents.rules["deny"]},
      %{key: nil, label: "Change", numeric: false, csv: &change_text/1},
      %{key: nil, label: "People", numeric: true, csv: & &1.people},
      %{key: nil, label: "Repositories", numeric: false, csv: &Enum.join(&1.repos, ", ")},
      %{key: nil, label: "First seen", numeric: false, csv: & &1.first_seen},
      %{key: nil, label: "Sessions", numeric: true, csv: & &1.sessions}
    ]
  end

  @doc "All configurations of the window, for the CSV export. Only admins and leads get them."
  def export(range, %{visible: :all} = access, _params),
    do: {:ok, "configs", columns(), Configs.configs(DateRange.filters(range, access))}

  def export(_range, _access, _params), do: :error

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, selected: MapSet.new(), form: group_form(), saved: 0)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load/1)
  end

  defp load(socket) do
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access)
    configs = Configs.configs(filters)

    socket
    |> assign(
      configs: configs,
      groups: Configs.list_groups(),
      admin?: admin?(socket.assigns.current_scope)
    )
    # The gap line loads after the table, so it does not hold the page.
    |> assign_async(:config_gap, fn ->
      {:ok, %{config_gap: if(configs == [], do: Geared.Analytics.Health.gap(filters, :config))}}
    end)
  end

  @impl true
  def handle_event("toggle", %{"fingerprint" => fp}, socket) do
    selected = socket.assigns.selected

    selected =
      if MapSet.member?(selected, fp),
        do: MapSet.delete(selected, fp),
        else: MapSet.put(selected, fp)

    {:noreply, assign(socket, selected: selected)}
  end

  def handle_event("save_group", %{"group" => %{"name" => name}}, socket) do
    if admin?(socket.assigns.current_scope),
      do: save_group(name, socket),
      else: {:noreply, put_flash(socket, :error, "Only an admin can name groups.")}
  end

  defp save_group(name, socket) do
    attrs = %{name: name, fingerprints: MapSet.to_list(socket.assigns.selected)}

    case Configs.create_group(attrs) do
      {:ok, group} ->
        {:noreply,
         socket
         |> assign(selected: MapSet.new(), form: group_form(), saved: socket.assigns.saved + 1)
         |> put_flash(:info, "Saved the group #{group.name}.")
         |> load()}

      {:error, changeset} ->
        {:noreply,
         assign(socket, form: to_form(Map.put(changeset, :action, :insert), as: :group))}
    end
  end

  defp admin?(%{role: "admin"}), do: true
  defp admin?(_scope), do: false

  defp group_form, do: to_form(Configs.change_group(), as: :group)

  defp names(nil), do: nil
  defp names([]), do: "none"
  defp names(list), do: Enum.join(list, ", ")

  # The change from the previous configuration of the first person.
  defp change_text(%{change: nil}), do: "No earlier configuration"
  defp change_text(%{change: %{items: []}}), do: "No list to compare"
  defp change_text(%{change: %{person: p, items: items}}), do: "#{p}: #{Enum.join(items, ", ")}"

  # The lines of what a configuration holds. A list that the client did not
  # send has no line.
  defp contents(%{contents: c}) do
    [
      {"Files", if(c.files == [], do: "none", else: Enum.join(c.files, ", "))},
      {"Skills", short(c.skills)},
      {"MCP servers", short(c.mcp_servers)},
      {"Plugins", short(c.plugins)},
      {"Rules", c.rules && "#{c.rules["allow"]} allow, #{c.rules["deny"]} deny"}
    ]
    |> Enum.reject(&is_nil(elem(&1, 1)))
  end

  defp short(nil), do: nil
  defp short([]), do: "none"
  defp short(list) when length(list) <= 5, do: Enum.join(list, ", ")
  defp short(list), do: "#{list |> Enum.take(5) |> Enum.join(", ")} and #{length(list) - 5} more"

  defp changed(configs), do: Enum.count(configs, &(&1.change && &1.change.items != []))

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Configurations
        <:line>What does each configuration hold, and what changed from the one before?</:line>
        <:actions>
          <.button navigate={Filters.path(@range, @access, "/practices")} variant="ghost">
            <.icon name="hero-arrow-left-micro" class="size-4" /> Practices
          </.button>
        </:actions>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <PageAnswer.answer range={@range}>
        <%= if @configs == [] do %>
          No session sent a configuration {PageAnswer.window_words(@range)}.
        <% else %>
          {Table.count(length(@configs))} configurations started sessions {PageAnswer.window_words(
            @range
          )}. {changed(@configs)} of them changed a file, a skill, an MCP server or a plugin from the configuration before.
        <% end %>
      </PageAnswer.answer>
      <.how id="configurations-how">
        <p>
          The hook sends hashes of CLAUDE.md and AGENTS.md and the names of the installed skills when a session starts. From Claude Code, it also sends the names of the MCP servers and plugins and the number of allow and deny rules. It never sends the content of a file. Sessions with the same files, skills, MCP servers and plugins have the same configuration.
        </p>
        <p class="mt-2">
          The rule counts come from the newest session, because people add allow rules often. The change compares a configuration with the configuration that its first person used before it, in the last 13 weeks. A list that an older client did not send does not count as a change.
        </p>
      </.how>

      <.card id="configurations" title={"#{Table.count(length(@configs))} configurations"}>
        <p id="groups-rule" class="text-sm text-muted-foreground">
          {if @admin?,
            do:
              "Select configurations and name them as a group. Practices then compares the sessions of the group with the other sessions.",
            else:
              "An admin can name a set of configurations as a group. Practices then compares the sessions of the group with the other sessions."}
        </p>
        <p :if={@groups != []} id="group-names" class="mt-2 text-sm">
          Named groups: {Enum.map_join(@groups, ", ", & &1.name)}.
        </p>
        <.form
          :if={@admin? and @configs != []}
          for={@form}
          id="group-form"
          phx-submit="save_group"
          class="mt-4 flex flex-wrap items-end gap-3"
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
        <div class="mb-3 mt-4">
          <Table.tools for="configs-table" export="configs" range={@range} total={length(@configs)} />
        </div>
        <div class="overflow-x-auto">
          <table id="configs-table" class="w-full min-w-[960px] text-sm">
            <thead>
              <tr>
                <.th :if={@admin?}><span class="sr-only">Select</span></.th>
                <.th>Configuration</.th>
                <.th>What it holds</.th>
                <.th>Change from before</.th>
                <.th numeric>People</.th>
                <.th>Repositories</.th>
                <.th>First seen</.th>
                <.th numeric>Sessions</.th>
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr :for={c <- @configs} id={"config-#{c.fingerprint}"} class="border-t border-border">
                <td :if={@admin?} class="py-2.5 pr-3 align-top">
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
                <td class="py-2.5 pr-4 align-top font-mono">{c.fingerprint}</td>
                <td id={"config-#{c.fingerprint}-contents"} class="py-2.5 pr-4 align-top">
                  <p :for={{label, value} <- contents(c)} class="leading-5">
                    <span class="text-muted-foreground">{label}:</span> {value}
                  </p>
                </td>
                <td
                  id={"config-#{c.fingerprint}-change"}
                  class={[
                    "max-w-xs py-2.5 pr-4 align-top",
                    (c.change == nil or c.change.items == []) && "text-muted-foreground"
                  ]}
                >
                  {change_text(c)}
                </td>
                <td class="py-2.5 pr-4 text-right align-top tabular-nums">{c.people}</td>
                <td class="py-2.5 pr-4 align-top text-muted-foreground">
                  {if c.repos == [], do: "none", else: short(c.repos)}
                </td>
                <td class="py-2.5 pr-4 align-top text-muted-foreground">{ago(c.first_seen)}</td>
                <td class="py-2.5 text-right align-top tabular-nums">
                  <.link
                    id={"config-#{c.fingerprint}-sessions"}
                    navigate={Filters.path(@range, @access, "/sessions", config: c.fingerprint)}
                    class="underline decoration-border underline-offset-2 hover:text-accent-ink"
                  >
                    {c.sessions}
                  </.link>
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@configs == []}>
            No configuration yet. The SessionStart hook from the setup page sends it.
          </.empty>
          <GearedWeb.HealthLive.gap id="configs-gap" signal={:config} gap={@config_gap.result} />
        </div>
      </.card>
    </Layouts.app>
    """
  end
end

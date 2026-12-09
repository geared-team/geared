defmodule GearedWeb.Filters do
  @moduledoc """
  The filters of the URL, from page to page:

  - Page filters: the range (`GearedWeb.DateRange`), `team`, `person` and
    `agent`. `team` holds one team or several teams with commas
    (`team=web,api`, `Geared.Accounts.team_names/1`).
  - Dimensions: the filter of the thing that the reader clicked, for
    example `skill` on `/sessions` or `slip` on `/delivery`. A list page
    names the dimensions that it applies.

  `path/4` is the one builder of drill links: the target page with the
  page filters that the current page applied, plus the clicked dimension.
  `nav_path/2` builds the links of the menu: the page with the page
  filters of the current URL, and no dimension.
  `bar/1` shows the team filter and the applied filters as chips, each
  with a link that removes it, and "Clear all".
  """

  use GearedWeb, :html

  alias GearedWeb.Table

  @dimensions %{
    "skill" => "Skill",
    "approval" => "Approved by hand",
    "tool_error" => "Tool errors",
    "delivered" => "Delivered",
    "error_kind" => "Error kind",
    "tool" => "Tool",
    "mcp_server" => "MCP server",
    "subagent" => "Subagent",
    "model" => "Model",
    "repo" => "Repository",
    "issue" => "Issue",
    "mode" => "Mode",
    "outcome" => "Outcome",
    "slip" => "Step"
  }

  @page_filters ~w(range from to team person agent)

  @doc """
  The URL of `path` with the page filters of the URL query `query` (string
  keys, as `URI.decode_query/1` gives), for a link of the menu. The
  dimensions, the sort and the tab of the current page do not go along.
  """
  def nav_path(path, query) do
    case page_query(query) do
      carried when carried == %{} -> path
      carried -> path <> "?" <> URI.encode_query(carried)
    end
  end

  @doc """
  The page filters of a page with `range`, for its links: the window of
  the range, also the default one, and the team, the person and the agent
  of its URL.
  """
  def page_query(%DateRange{} = range) do
    range.query
    |> page_query()
    |> Map.drop(~w(range from to))
    |> Map.merge(Map.new(DateRange.query(range), fn {k, v} -> {to_string(k), v} end))
  end

  def page_query(query) when is_map(query), do: Map.take(query, @page_filters)

  @doc """
  Whether `link` opens the page at `path` as it is: the same path, and
  only page filters in the query. A link with a dimension, a tab or an
  anchor shows something more.
  """
  def same_page?(link, path) do
    uri = URI.parse(link)

    uri.path == path and uri.fragment == nil and
      Map.keys(URI.decode_query(uri.query || "")) -- @page_filters == []
  end

  @doc """
  The URL of `target` with the page filters that `access` applied on the
  current page, the range of `range`, and the `dims` of the clicked thing.
  `range` is a `GearedWeb.DateRange` or its query (`DateRange.query/1`),
  and `access` can be the analytics filters, which hold the access.
  A nil value is no filter. `target` can have a fragment:
  `"/delivery#pull-requests"`.
  """
  def path(range, access, target, dims \\ []) do
    query =
      range
      |> carry(access)
      |> Map.merge(Map.new(dims, fn {k, v} -> {to_string(k), v} end))
      |> Map.reject(fn {_, v} -> v in [nil, ""] end)

    URI.to_string(%{URI.parse(target) | query: URI.encode_query(query)})
  end

  # A member always sees only their own data, so their person is no filter
  # to carry.
  defp carry(range, access) do
    range
    |> range_query()
    |> Map.new(fn {k, v} -> {to_string(k), v} end)
    |> Map.merge(%{
      "team" => access.chosen_teams && Enum.join(access.chosen_teams, ","),
      "person" => if(access.visible == :all, do: access.person),
      "agent" => access.agent
    })
  end

  defp range_query(%DateRange{} = range), do: DateRange.query(range)
  defp range_query(query) when is_map(query), do: query

  @doc "The label of a dimension key, for a chip."
  def dimension_label(key), do: Map.fetch!(@dimensions, key)

  @doc """
  The team filter, the applied filters as chips, and "Clear all".
  `teams` are the teams that the viewer may pick (`known_teams` of
  `GearedWeb.Access`). `dims` are the dimension keys that the page applies.
  """
  attr :range, :map, required: true
  attr :access, :map, required: true
  attr :teams, :list, default: []
  attr :dims, :list, default: []

  attr :labels, :map,
    default: %{},
    doc: "a label for a dimension value: `%{{key, value} => label}`"

  attr :page_filters, :boolean,
    default: true,
    doc: "false for the chips of the dimensions only, on the card that they filter"

  attr :id, :string, default: "filters"

  def bar(assigns) do
    chips = chips(assigns.range, assigns.access, assigns.dims)
    page? = assigns.page_filters

    assigns =
      assign(assigns,
        chips: if(page?, do: chips, else: Enum.filter(chips, &(&1.key in assigns.dims))),
        teams: if(page?, do: assigns.teams, else: [])
      )

    ~H"""
    <div
      :if={@teams != [] or @chips != []}
      id={@id}
      class="flex flex-wrap items-center gap-2"
    >
      <.teams
        :if={@teams != []}
        range={@range}
        chosen={@access.chosen_teams || []}
        teams={@teams}
      />
      <div :if={@chips != []} id={"#{@id}-chips"} class="flex flex-wrap items-center gap-1.5 text-xs">
        <span class="text-muted-foreground">Filtered by</span>
        <span
          :for={chip <- @chips}
          id={"chip-#{chip.id}"}
          class="inline-flex max-w-full items-center gap-1 rounded-lg border border-input bg-card py-1 pr-1 pl-2.5"
        >
          <span class="truncate">
            {chip.label}:
            <span class="font-medium">{@labels[{chip.key, chip.value}] || chip.value}</span>
          </span>
          <.link
            patch={chip.remove}
            aria-label={"Remove the filter #{chip.label}: #{chip.value}"}
            class="rounded p-0.5 text-muted-foreground transition hover:bg-muted hover:text-foreground"
          >
            <.icon name="hero-x-mark-micro" class="size-3.5" />
          </.link>
        </span>
        <.link
          id={"#{@id}-clear"}
          patch={Table.with_query(@range, Enum.map(@chips, &{&1.key, nil}) ++ [page: nil])}
          class="ml-1 font-medium text-accent-ink hover:underline"
        >
          Clear all
        </.link>
      </div>
    </div>
    """
  end

  defp chips(range, access, dims) do
    teams = access.chosen_teams || []

    team_chips =
      for team <- teams do
        rest = Enum.join(teams -- [team], ",")
        chip("team", "Team", team, Table.with_query(range, team: blank(rest), page: nil))
      end

    # A person page has its person in the path, so only a person of the
    # query is a filter to remove.
    person_chips =
      for person <- [access.person],
          person && access.visible == :all && range.query["person"] == person,
          do: chip("person", "Person", person, Table.with_query(range, person: nil, page: nil))

    agent_chips =
      for agent <- [access.agent],
          agent,
          do: chip("agent", "Agent", agent_label(agent), Table.with_query(range, agent: nil))

    dim_chips =
      for key <- dims,
          value = blank(range.query[key]),
          value,
          do:
            chip(
              key,
              dimension_label(key),
              value,
              Table.with_query(range, [{key, nil}, page: nil])
            )

    team_chips ++ person_chips ++ agent_chips ++ dim_chips
  end

  defp chip(key, label, value, remove) do
    %{
      id: "#{key}-#{String.replace(value, ~r/[^\w-]/, "-")}",
      key: key,
      label: label,
      value: value,
      remove: remove
    }
  end

  defp blank(value) when value in [nil, ""], do: nil
  defp blank(value) when is_binary(value), do: value
  defp blank(_value), do: nil

  @doc """
  The team filter: "All teams" and one pill for each team. A pill adds
  its team to the filter or removes it, so the reader can pick several
  teams.
  """
  attr :range, :map, required: true
  attr :chosen, :list, required: true, doc: "the teams of the filter"
  attr :teams, :list, required: true

  def teams(assigns) do
    ~H"""
    <div id="team-filter" class="flex flex-wrap items-center gap-2">
      <.pill_group>
        <.pill id="team-all" active={@chosen == []} patch={team_path(@range, nil)}>
          All teams
        </.pill>
        <.pill
          :for={team <- @teams}
          id={"team-#{team}"}
          active={team in @chosen}
          patch={team_path(@range, toggle(@chosen, team))}
        >
          <span class="inline-flex items-center gap-1">
            <.icon :if={team in @chosen} name="hero-check-micro" class="size-3.5" />{team}
          </span>
        </.pill>
      </.pill_group>
      <span class="text-xs text-muted-foreground">Select one or more teams.</span>
    </div>
    """
  end

  defp toggle(chosen, team), do: if(team in chosen, do: chosen -- [team], else: chosen ++ [team])

  defp team_path(range, teams) do
    team = if teams in [nil, []], do: nil, else: Enum.join(teams, ",")
    Table.with_query(range, team: team, page: nil)
  end
end

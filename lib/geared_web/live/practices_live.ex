defmodule GearedWeb.PracticesLive do
  @moduledoc """
  Which ways of working go with more delivered changes or a lower cost? The page follows the page anatomy of
  `docs/vision.md`:

  1. The question, as the title.
  2. The answer in plain words (`answer/1`) with the clearest difference
     of all comparisons and metrics, "How sure is this?" with its interval
     (`how_sure/1`), and one freshness line.
  3. Breakdown: the difference of each comparison from the sessions
     without it, sorted, with its 95% interval as a range, and the weeks
     of each team (of the org when the org does not use teams) with the
     rank correlation of each practice with each outcome.
  4. Findings: the differences whose interval excludes 0.
     Then the reverted or failed share of the delivered sessions by
     their relay share (`Geared.Analytics.AttentionFlow.relay_bands/1`),
     which moved from the attention page. The bands do not have the
     with and without shape, so they stay a small table.
  5. Rows: one table of the comparisons with all metrics.

  A comparison is a practice, a skill that sessions ran, or a named
  configuration group (`Geared.Analytics.SessionDrivers`). All comparisons share one gate
  (#{30} sessions and #{10} deliveries on each side) and one interval
  (95%). Below the rows, admins name sets of configurations as groups.

  Only admins and leads can open the page (`GearedWeb.UserAuth`), as for
  the drivers page before it. Only admins name or delete groups.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "90d"}

  alias Geared.Analytics
  alias Geared.Analytics.{AttentionFlow, Configs, Drivers, SessionDrivers, TurnClasses}
  alias GearedWeb.{Metrics, Table}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       metric: hd(SessionDrivers.metrics()),
       selected: MapSet.new(),
       form: group_form(),
       saved: 0
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load/1)
  end

  defp load(socket) do
    %{range: range, access: access, teams?: teams?} = socket.assigns
    filters = DateRange.filters(range, access)
    weeks = max(round(DateRange.days(range) / 7), 1)
    groups = Configs.list_groups()

    data =
      Analytics.concurrently(%{
        comparison: fn -> SessionDrivers.table(filters, groups) end,
        weeks: fn ->
          Drivers.team_weeks(access, weeks, filters.until, if(teams?, do: :team, else: :org))
        end,
        configs: fn -> Configs.configs(filters) end,
        relay: fn -> AttentionFlow.relay_bands(filters) end,
        synced: fn -> GearedWeb.Freshness.pull_requests() end
      })

    plan = Enum.find(data.comparison, &(&1.key == :plan))
    mode_gap? = plan.known == 0 or Enum.all?(data.weeks, &is_nil(&1.plan_share))
    config_gap? = data.configs == []

    socket
    |> assign(
      comparison: data.comparison,
      team_weeks: length(data.weeks),
      cells: Drivers.matrix(data.weeks),
      configs: data.configs,
      relay: data.relay,
      synced: data.synced,
      admin?: admin?(socket.assigns.current_scope)
    )
    # The gap lines load after the cards, so they do not hold the page.
    |> assign_async([:mode_gap, :config_gap], fn ->
      {:ok,
       %{
         mode_gap: if(mode_gap?, do: Geared.Analytics.Health.gap(filters, :permission_mode)),
         config_gap: if(config_gap?, do: Geared.Analytics.Health.gap(filters, :config))
       }}
    end)
  end

  @impl true
  def handle_event("metric", %{"metric" => name}, socket) do
    metric = Enum.find(SessionDrivers.metrics(), socket.assigns.metric, &(to_string(&1) == name))
    {:noreply, assign(socket, metric: metric)}
  end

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
         |> load()}

      {:error, changeset} ->
        {:noreply,
         assign(socket, form: to_form(Map.put(changeset, :action, :insert), as: :group))}
    end
  end

  defp admin_event("delete_group", %{"id" => id}, socket) do
    Configs.delete_group(id)
    {:noreply, load(socket)}
  end

  defp admin?(%{role: "admin"}), do: true
  defp admin?(_scope), do: false

  defp group_form, do: to_form(Configs.change_group(), as: :group)

  ## The answer and the findings

  @doc """
  The answer of the page in plain words, from the comparisons
  (`Geared.Analytics.SessionDrivers.table/2`). It names the clearest
  difference of `findings/1`, with the values of both sides and the
  sessions behind them. Without one, it says how many comparisons have
  enough data, or what a comparison needs. The interval is not in the
  answer: `how_sure/1` gives it.
  """
  def answer(rows) do
    case findings(rows) do
      [%{row: row, metric: metric} = f | _] ->
        base = Metrics.get(metric).count

        "#{f.text} The difference is clear, from " <>
          "#{count(Map.fetch!(row.with, base), unit(base))} with it and " <>
          "#{count(Map.fetch!(row.without, base), unit(base))} without it."

      [] ->
        case Enum.count(rows, &(&1.gate == :ok)) do
          0 ->
            "No practice, skill or configuration group has enough sessions for an answer yet."

          n ->
            "No practice, skill or configuration group makes a clear difference yet. " <>
              "#{n} of #{length(rows)} #{if n == 1, do: "has", else: "have"} enough sessions."
        end
    end
  end

  @doc """
  The words behind "How sure is this?" under the answer: the 95% interval
  of the clearest difference, and the rule for a clear difference.
  """
  def how_sure(rows) do
    rule =
      "A comparison needs #{SessionDrivers.min_sessions()} sessions and " <>
        "#{SessionDrivers.min_deliveries()} delivered changes on each side. " <>
        "A difference is clear when its 95% interval does not include 0."

    case findings(rows) do
      [%{metric: metric, effect: effect} | _] ->
        [
          "The 95% interval of this difference is " <>
            "#{Metrics.interval_text(metric, {effect.low, effect.high})}.",
          rule
        ]

      [] ->
        [rule]
    end
  end

  # The words of a higher and of a lower value of each metric.
  @words %{
    delivery_rate: {"deliver more often", "deliver less often"},
    cost_per_change: {"cost more per change", "cost less per change"},
    escape_rate: {"are reverted or failed more often", "are reverted or failed less often"},
    human_time_per_delivery:
      {"take more human time per change", "take less human time per change"}
  }

  @doc """
  The differences of the comparisons in each metric whose 95% interval
  excludes 0, the clearest first: the largest distance of the interval
  from 0 for its width. The text says the difference in plain words.
  """
  def findings(rows) do
    for metric <- SessionDrivers.metrics(),
        row <- rows,
        effect = row.effects[metric],
        effect != nil and effect.high > effect.low,
        effect.low > 0 or effect.high < 0 do
      {more, less} = @words[metric]

      %{
        id: "finding-#{row.key}-#{metric}",
        row: row,
        metric: metric,
        effect: effect,
        score: abs(effect.low + effect.high) / (effect.high - effect.low),
        change: change(row, metric),
        text:
          "#{sessions_of(row)} #{if effect.low > 0, do: more, else: less}: " <>
            "#{Metrics.format(metric, row.with.values[metric])} against " <>
            "#{Metrics.format(metric, row.without.values[metric])}."
      }
    end
    |> Enum.sort_by(&(-&1.score))
  end

  defp sessions_of(%{kind: :config_group, label: label}),
    do: "Sessions with the configuration group “#{label}”"

  defp sessions_of(%{kind: :skill, label: label}), do: "Sessions that ran the skill “#{label}”"
  defp sessions_of(%{key: :plan}), do: "Sessions in plan mode"
  defp sessions_of(%{key: :parallel}), do: "Sessions in parallel with other sessions"
  defp sessions_of(%{key: :mcp}), do: "Sessions that called an MCP server"
  defp sessions_of(%{label: label}), do: "Sessions with #{String.downcase(label)}"

  defp change(row, metric) do
    effect = row.effects[metric]

    effect &&
      Metrics.change(metric, row.with.values[metric], row.without.values[metric],
        interval: {effect.low, effect.high}
      )
  end

  defp unit(:sessions), do: "session"
  defp unit(:deliveries), do: "change"

  defp count(1, unit), do: "1 #{unit}"
  defp count(n, unit), do: "#{n} #{unit}s"

  ## Export

  @doc "The columns of the comparison table and of its CSV export."
  def columns do
    side = fn label, side, key ->
      %{key: nil, label: label, numeric: true, csv: &Map.fetch!(Map.fetch!(&1, side), key)}
    end

    [
      %{key: nil, label: "Comparison", numeric: false, csv: & &1.label},
      %{key: nil, label: "Kind", numeric: false, csv: &kind/1},
      side.("Sessions with", :with, :sessions),
      side.("Deliveries with", :with, :deliveries),
      side.("Sessions without", :without, :sessions),
      side.("Deliveries without", :without, :deliveries),
      %{key: nil, label: "Enough data", numeric: false, csv: &(&1.gate == :ok)}
    ] ++
      Enum.flat_map(SessionDrivers.metrics(), fn m ->
        name = Metrics.name(m)
        effect = fn key -> &(&1.effects[m] && Map.fetch!(&1.effects[m], key)) end

        [
          %{key: nil, label: "#{name} with", numeric: true, csv: & &1.with.values[m]},
          %{key: nil, label: "#{name} without", numeric: true, csv: & &1.without.values[m]},
          %{key: nil, label: "#{name} difference", numeric: true, csv: effect.(:difference)},
          %{key: nil, label: "#{name} 95% low", numeric: true, csv: effect.(:low)},
          %{key: nil, label: "#{name} 95% high", numeric: true, csv: effect.(:high)}
        ]
      end)
  end

  @doc """
  The columns of the CSV export of the configuration list. A list that the
  client did not send is empty, and a list that it sent empty is "none".
  """
  def config_columns do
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

  defp names(nil), do: nil
  defp names([]), do: "none"
  defp names(list), do: Enum.join(list, ", ")

  # The change from the previous configuration of the first person.
  defp change_text(%{change: nil}), do: "No earlier configuration"
  defp change_text(%{change: %{items: []}}), do: "No list to compare"
  defp change_text(%{change: %{person: p, items: items}}), do: "#{p}: #{Enum.join(items, ", ")}"

  @doc """
  All rows of the comparison table, or of the configuration list with
  `table=configs`, for the CSV export. Only admins and leads get them.
  """
  def export(range, %{visible: :all} = access, params) do
    filters = DateRange.filters(range, access)

    case params["table"] do
      "configs" ->
        {:ok, "configs", config_columns(), Configs.configs(filters)}

      _ ->
        {:ok, "practices", columns(), SessionDrivers.table(filters, Configs.list_groups())}
    end
  end

  def export(_range, _access, _params), do: :error

  defp kind(%{kind: :config_group}), do: "configuration group"
  defp kind(%{kind: :skill}), do: "skill"
  defp kind(_row), do: "practice"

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

  ## Render

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    assigns =
      assign(assigns,
        answer: answer(assigns.comparison),
        findings: findings(assigns.comparison),
        groups: Enum.filter(assigns.comparison, &(&1.kind == :config_group))
      )

    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Practices
        <:line>Which ways of working go with more delivered changes or a lower cost?</:line>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <section id="answers" class="space-y-3">
        <p
          id="answer-text"
          class="max-w-4xl text-lg font-medium leading-snug text-balance"
        >
          <GearedWeb.PageAnswer.no_data_since range={@range} />
          {@answer}
        </p>
        <.how id="how-sure" summary="How sure is this?" class="">
          <p :for={line <- how_sure(@comparison)}>{line}</p>
        </.how>
        <div
          id="freshness"
          class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground"
        >
          <span>{DateRange.label(@range)}</span>
          <GearedWeb.Freshness.events_line
            :if={@range.data_until}
            id="practices-data-until"
            data={@range.data_until}
          />
          <GearedWeb.Freshness.pull_requests_line id="pull-requests-synced" data={@synced} />
        </div>
      </section>

      <.card id="session-drivers" title="Difference from the sessions without it">
        <div class="mb-4 flex flex-wrap items-center justify-between gap-3">
          <.pill_group>
            <button
              :for={m <- SessionDrivers.metrics()}
              id={"metric-#{m}"}
              type="button"
              phx-click="metric"
              phx-value-metric={m}
              aria-pressed={to_string(@metric == m)}
              class={[
                "rounded-lg px-3 py-1.5 text-xs font-semibold uppercase tracking-[0.08em] transition",
                if(@metric == m,
                  do: "bg-primary text-primary-foreground shadow-primary",
                  else: "text-muted-foreground hover:bg-muted hover:text-foreground"
                )
              ]}
            >
              {Metrics.name(m)}
            </button>
          </.pill_group>
          <span
            id="sessions-not-proof"
            class="rounded-md bg-warning/15 px-2 py-0.5 text-xs font-semibold text-warning"
          >
            Correlation, not a cause
          </span>
        </div>
        <.differences id="differences" rows={@comparison} metric={@metric} />
        <GearedWeb.HealthLive.gap
          :if={Enum.find(@comparison, &(&1.key == :plan)).known == 0}
          id="sessions-mode-gap"
          signal={:permission_mode}
          gap={@mode_gap.result}
        />
        <p class="mt-3 text-xs text-muted-foreground">
          Each row compares the sessions with a practice, a skill or a configuration group against the other sessions.
        </p>
        <.how id="work-type-rule">
          <p>
            The rows use the interactive sessions inside the filters. The sessions without it count with the work type mix of the sessions with it, so the task mix does not decide the answer. A difference needs {SessionDrivers.min_sessions()} sessions and {SessionDrivers.min_deliveries()} delivered changes on each side, and it has a color only when its 95% interval excludes 0. People choose a practice for some tasks and not for others, so a difference is a correlation, not a cause.
          </p>
        </.how>
      </.card>

      <.card :if={@findings != []} id="findings" title="Findings">
        <ul class="divide-y divide-border">
          <li :for={f <- @findings} id={f.id} class="flex flex-wrap items-center gap-2 py-2.5 text-sm">
            <span class="min-w-0 flex-1">{f.text}</span>
            <.change change={f.change} title="Difference from the sessions without it" />
            <.link
              :if={sessions_dims(f.row)}
              navigate={Filters.path(@range, @access, "/sessions", sessions_dims(f.row))}
              class="text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground hover:text-accent-ink"
            >
              See sessions
            </.link>
          </li>
        </ul>
      </.card>

      <.card
        id="relay-slip"
        title={"#{Metrics.name(:escape_rate)} and #{String.downcase(TurnClasses.group_label("relay"))} prompts"}
      >
        <.empty :if={@relay == []}>No delivered sessions with turns in this period.</.empty>
        <table :if={@relay != []} class="w-full text-sm">
          <thead>
            <tr>
              <.th>{TurnClasses.group_label("relay")} prompts in the session</.th>
              <.th numeric>Delivered changes</.th>
              <.th numeric>{Metrics.name(:escape_rate)}</.th>
            </tr>
          </thead>
          <tbody>
            <tr :for={b <- @relay} id={"band-#{b.band}"} class="border-t border-border">
              <td class="py-2 pr-4">
                {b.label}
                <.low_confidence
                  :if={b.turns < TurnClasses.min_turns()}
                  id={"band-#{b.band}-low-confidence"}
                  n={b.turns}
                  unit="turns"
                />
              </td>
              <td class="py-2 pr-4 text-right tabular-nums">{b.deliveries}</td>
              <td class="py-2 text-right tabular-nums">{Metrics.format(:escape_rate, b.escape)}</td>
            </tr>
          </tbody>
        </table>
        <p class="mt-3 text-xs text-muted-foreground">
          {TurnClasses.group_label("relay")}: a prompt that only says continue, asks for a retry or pastes an error. This is a correlation, not a cause.
        </p>
        <.how id="relay-slip-how">
          <p>
            The delivered sessions with prompts in this period, by the share of {String.downcase(
              TurnClasses.group_label("relay")
            )} prompts among the prompts that give direction or say continue. {Metrics.label(
              :escape_rate
            )}. A session with many of these prompts can also be a harder task. A band with fewer than {TurnClasses.min_turns()} turns is low confidence.
          </p>
        </.how>
      </.card>

      <.card
        id="drivers"
        title={
          if(@teams?,
            do: "Team weeks: practices and outcomes",
            else: "Weeks: practices and outcomes"
          )
        }
      >
        <div class="mb-3 flex flex-wrap items-center gap-2">
          <span
            id="not-proof"
            class="rounded-md bg-warning/15 px-2 py-0.5 text-xs font-semibold text-warning"
          >
            Correlation, not proof
          </span>
          <span id="weeks-count" class="text-xs text-muted-foreground">
            {count(@team_weeks, if(@teams?, do: "team week", else: "week"))} in this range.
          </span>
        </div>
        <.correlations
          id="correlations"
          cells={@cells}
          unit={if(@teams?, do: "team weeks", else: "weeks")}
        />
        <GearedWeb.HealthLive.gap
          id="drivers-mode-gap"
          signal={:permission_mode}
          gap={@mode_gap.result}
        />
        <p class="mt-3 text-xs text-muted-foreground">
          Near +1, the weeks with more of the practice had more of the outcome. Near 0, the two do not move together.
        </p>
        <.how id="drivers-how">
          <p>
            {if @teams?,
              do: "The data has one row for each team and week.",
              else: "The data has one row for each week of the whole org."} The value is a rank correlation from −1 to +1. The range is its 95% interval. Weeks of one team are not independent, so the interval is too narrow.
          </p>
        </.how>
      </.card>

      <.card id="practice-rows" title="All comparisons">
        <div class="mb-3">
          <Table.tools
            for="session-comparison"
            export="practices"
            range={@range}
            total={length(@comparison)}
          />
        </div>
        <.comparison rows={@comparison} range={@range} access={@access} admin?={@admin?} />
      </.card>

      <.card id="configurations" title="Configuration groups">
        <p class="text-sm text-muted-foreground">
          {if @admin?,
            do:
              "Select configurations and name them as a group. The group then shows in the comparisons above.",
            else:
              "An admin can name a set of configurations as a group. The group then shows in the comparisons above."}
        </p>
        <.how id="configurations-how">
          <p>
            The hook sends hashes of CLAUDE.md and AGENTS.md and the names of the installed skills when a session starts. From Claude Code, it also sends the names of the MCP servers and plugins and the number of allow and deny rules. It never sends the content of a file. Sessions with the same files, skills, MCP servers and plugins have the same configuration.
          </p>
          <p class="mt-2">
            The rule counts come from the newest session, because people add allow rules often. The change compares a configuration with the configuration that its first person used before it, in the last 13 weeks.
          </p>
        </.how>
        <p :if={@groups != []} id="group-names" class="mt-2 text-sm">
          Named groups: {Enum.map_join(@groups, ", ", & &1.label)}.
        </p>
        <button
          :if={@configs != []}
          id="show-configs"
          type="button"
          phx-click={JS.toggle(to: "#configs-body")}
          class="mt-3 text-sm font-medium text-accent-ink hover:underline"
        >
          Show or hide the {count(length(@configs), "configuration")}
        </button>
        <div id="configs-body" class="mt-4 hidden">
          <.form
            :if={@admin?}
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
          <div class="mb-3">
            <Table.tools for="configs-table" export="configs" range={@range} total={length(@configs)} />
          </div>
          <div class="relative max-h-[28rem] overflow-auto">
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
          </div>
        </div>
        <.empty :if={@configs == []}>
          No configuration yet. The SessionStart hook from the setup page sends it.
        </.empty>
        <GearedWeb.HealthLive.gap
          id="configs-gap"
          signal={:config}
          gap={@config_gap.result}
        />
      </.card>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :metric, :atom, required: true

  # The difference of each comparison in `metric`, sorted from the best to
  # the worst, with its interval as a range around 0. The comparisons
  # without a difference follow, with what they need.
  defp differences(assigns) do
    %{rows: rows, metric: metric} = assigns
    sign = if Metrics.get(metric).direction == :down, do: -1, else: 1
    {shown, waiting} = Enum.split_with(rows, &(&1.effects[metric] != nil))
    {waiting_skills, waiting} = Enum.split_with(waiting, &(&1.kind == :skill))
    shown = Enum.sort_by(shown, &(-sign * &1.effects[metric].difference))

    reach =
      shown
      |> Enum.flat_map(&[abs(&1.effects[metric].low), abs(&1.effects[metric].high)])
      |> Enum.max(fn -> 0.0 end)
      |> max(0.01)

    assigns =
      assign(assigns,
        shown: shown,
        waiting: waiting,
        waiting_skills: waiting_skills,
        reach: reach,
        rate: Metrics.get(metric).rate
      )

    ~H"""
    <div id={@id} class="space-y-1">
      <div
        :if={@shown != []}
        class="grid grid-cols-[minmax(8rem,14rem)_1fr_minmax(7rem,12rem)] gap-x-4 text-[11px] text-muted-foreground"
      >
        <span />
        <div class="flex justify-between tabular-nums">
          <span>{axis(-@reach, @rate)}</span><span>0</span><span>{axis(@reach, @rate)}</span>
        </div>
        <span />
      </div>
      <div
        :for={row <- @shown}
        id={"difference-#{row.key}"}
        class="grid grid-cols-[minmax(8rem,14rem)_1fr_minmax(7rem,12rem)] items-center gap-x-4 border-t border-border py-2 text-sm"
      >
        <span class="truncate" title={row.label}>{row.label}</span>
        <.range_bar
          point={row.effects[@metric].difference}
          low={row.effects[@metric].low}
          high={row.effects[@metric].high}
          reach={@reach}
          verdict={change(row, @metric).verdict}
        />
        <span class="text-xs tabular-nums">
          <.change
            id={"effect-#{row.key}-#{@metric}"}
            change={change(row, @metric)}
            title="Difference from the sessions without it"
          />
          <span class="mt-0.5 block text-[11px] text-muted-foreground">
            95%: {Metrics.interval_text(
              @metric,
              {row.effects[@metric].low, row.effects[@metric].high}
            )}
          </span>
        </span>
      </div>
      <div
        :for={row <- @waiting}
        id={"difference-#{row.key}"}
        class="grid grid-cols-[minmax(8rem,14rem)_1fr] items-center gap-x-4 border-t border-border py-2 text-sm"
      >
        <span class="truncate text-muted-foreground" title={row.label}>{row.label}</span>
        <span class="text-xs text-muted-foreground">{waiting_text(row)}</span>
      </div>
      <div :if={@waiting_skills != []} id="waiting-skills" class="border-t border-border py-2">
        <.how
          summary={"#{count(length(@waiting_skills), "skill")} without enough data"}
          class=""
        >
          <p :for={row <- @waiting_skills} id={"difference-#{row.key}"}>
            {row.label}: {waiting_text(row)}
          </p>
        </.how>
      </div>
    </div>
    """
  end

  defp waiting_text(%{known: 0}), do: "Not collected: no session in this range sends this signal."
  defp waiting_text(%{gate: :ok}), do: "No difference: a side has no value."
  defp waiting_text(%{gate: gate}), do: gate_text(gate)

  defp axis(v, true), do: "#{if v < 0, do: "−", else: "+"}#{round(abs(v) * 100)} pts"
  defp axis(v, false), do: "#{if v < 0, do: "−", else: "+"}#{round(abs(v) * 100)}%"

  attr :point, :float, required: true
  attr :low, :float, required: true
  attr :high, :float, required: true
  attr :reach, :float, required: true
  attr :verdict, :atom, required: true

  # A value and its interval on an axis from -reach to +reach, with 0 in
  # the middle.
  defp range_bar(assigns) do
    x = fn v -> (50 + v / assigns.reach * 50) |> max(0) |> min(100) end

    assigns =
      assign(assigns,
        left: x.(assigns.low),
        width: max(x.(assigns.high) - x.(assigns.low), 0.5),
        at: x.(assigns.point)
      )

    ~H"""
    <div class="relative h-5 w-full">
      <div class="absolute inset-y-0 left-1/2 w-px bg-border" />
      <div
        class={["absolute top-1/2 h-1.5 -translate-y-1/2 rounded-full", range_class(@verdict)]}
        style={"left: #{@left}%; width: #{@width}%"}
      />
      <div
        class={[
          "absolute top-1/2 size-3 -translate-x-1/2 -translate-y-1/2 rounded-full ring-2 ring-card",
          dot_class(@verdict)
        ]}
        style={"left: #{@at}%"}
      />
    </div>
    """
  end

  defp range_class(:better), do: "bg-success/35"
  defp range_class(:worse), do: "bg-destructive/35"
  defp range_class(_verdict), do: "bg-muted-foreground/25"

  defp dot_class(:better), do: "bg-success"
  defp dot_class(:worse), do: "bg-destructive"
  defp dot_class(_verdict), do: "bg-muted-foreground"

  attr :id, :string, required: true
  attr :cells, :map, required: true
  attr :unit, :string, required: true

  # The cells with enough weeks, sorted by the strength of the correlation,
  # each with its interval as a range on -1 to +1. The cells with too few
  # weeks are one line.
  defp correlations(assigns) do
    min = Drivers.min_team_weeks()

    {small, enough} =
      assigns.cells
      |> Enum.map(fn {{practice, outcome}, cell} -> Map.merge(cell, pair(practice, outcome)) end)
      |> Enum.split_with(&(&1.status == :small))

    enough =
      Enum.sort_by(enough, fn c -> {c.status != :ok, -abs(c.rho || 0.0), c.practice_label} end)

    assigns = assign(assigns, enough: enough, small: length(small), min: min)

    ~H"""
    <div id={@id}>
      <p
        :if={@enough == []}
        id="not-enough"
        class="mb-3 flex items-start gap-2 rounded-lg bg-muted px-3 py-2 text-sm text-muted-foreground"
      >
        <.icon name="hero-information-circle-micro" class="mt-0.5 size-4 shrink-0" />
        <span>
          Not enough data: a pair of a practice and an outcome needs {@min} {@unit} with both values. Choose a longer range, or wait for more data.
        </span>
      </p>
      <div :if={@enough != []} class="overflow-x-auto">
        <table class="w-full min-w-[640px] text-sm">
          <thead>
            <tr>
              <.th>Practice</.th>
              <.th>Outcome</.th>
              <.th numeric>{String.capitalize(@unit)}</.th>
              <.th>−1 to +1</.th>
              <.th numeric>Value</.th>
            </tr>
          </thead>
          <tbody class="text-xs">
            <tr
              :for={c <- @enough}
              id={"cell-#{c.practice}-#{c.outcome}"}
              class="border-t border-border"
            >
              <td class="py-2 pr-4">{c.practice_label}</td>
              <td class="py-2 pr-4 text-muted-foreground">{Metrics.name(c.metric)}</td>
              <td class="py-2 pr-4 text-right tabular-nums">{c.n}</td>
              <td class="w-1/4 min-w-32 py-2 pr-4">
                <.range_bar
                  :if={c.rho}
                  point={c.rho}
                  low={c.low}
                  high={c.high}
                  reach={1.0}
                  verdict={correlation_verdict(c)}
                />
              </td>
              <td class="py-2 text-right tabular-nums">
                <span :if={c.rho}>
                  {signed(c.rho)}
                  <span class="block text-[11px] text-muted-foreground">
                    95%: {signed(c.low)} to {signed(c.high)}
                  </span>
                </span>
                <span :if={!c.rho} class="text-muted-foreground">No variation</span>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <p :if={@small > 0 and @enough != []} class="mt-2 text-xs text-muted-foreground">
        {@small} more pairs have fewer than {@min} {@unit} with both values.
      </p>
    </div>
    """
  end

  defp pair(practice, outcome) do
    %{
      practice: practice,
      outcome: outcome,
      practice_label: Enum.find_value(Drivers.practices(), fn {k, l} -> k == practice && l end),
      metric: Keyword.fetch!(Drivers.outcomes(), outcome)
    }
  end

  # A correlation is better when the outcome moves in its good direction
  # with the practice, and only when its interval excludes 0.
  defp correlation_verdict(%{status: :ok, rho: rho, metric: metric}) do
    if rho > 0 == (Metrics.get(metric).direction == :up), do: :better, else: :worse
  end

  defp correlation_verdict(_cell), do: :noise

  defp signed(v) when v >= 0, do: "+" <> :erlang.float_to_binary(v * 1.0, decimals: 2)
  defp signed(v), do: "−" <> :erlang.float_to_binary(abs(v) * 1.0, decimals: 2)

  attr :rows, :list, required: true
  attr :range, :map, required: true
  attr :access, :map, required: true
  attr :admin?, :boolean, required: true

  defp comparison(assigns) do
    assigns = assign(assigns, metrics: SessionDrivers.metrics())

    ~H"""
    <div class="overflow-x-auto">
      <table id="session-comparison" class="w-full min-w-[880px] text-xs">
        <thead>
          <tr>
            <.th>Practice or group</.th>
            <.th :for={metric <- @metrics}>
              {Metrics.name(metric)}
              <span class="block font-normal normal-case tracking-normal">
                {Metrics.short(metric)}
              </span>
            </.th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} id={"practice-#{row.key}"} class="border-t border-border align-top">
            <td class="w-56 py-3 pr-4">
              <div class="flex items-start justify-between gap-2">
                <div class="font-medium">{row.label}</div>
                <button
                  :if={@admin? and row.kind == :config_group}
                  id={"delete-group-#{row.group.id}"}
                  type="button"
                  phx-click="delete_group"
                  phx-value-id={row.group.id}
                  data-confirm={"Delete the group #{row.label}? The configurations stay."}
                  class="rounded p-0.5 text-muted-foreground transition hover:bg-muted hover:text-foreground"
                  aria-label={"Delete the group #{row.label}"}
                >
                  <.icon name="hero-trash-micro" class="size-4" />
                </button>
              </div>
              <div class="text-muted-foreground">{detail(row)}</div>
              <.link
                :if={row.kind == :skill}
                id={"sessions-#{row.key}"}
                navigate={Filters.path(@range, @access, "/sessions", sessions_dims(row))}
                class="text-accent-ink hover:underline"
              >
                See sessions
              </.link>
              <div :if={row.known > 0} class="mt-1 space-y-0.5 text-muted-foreground tabular-nums">
                <div>
                  With:
                  <.link
                    :if={row.kind == :config_group}
                    navigate={Filters.path(@range, @access, "/sessions", config_group: row.label)}
                    class="underline decoration-border underline-offset-2 hover:text-accent-ink"
                  >
                    {count(row.with.sessions, "session")}
                  </.link>
                  <span :if={row.kind != :config_group}>{count(row.with.sessions, "session")}</span>, {count(
                    row.with.deliveries,
                    "change"
                  )}
                </div>
                <div>
                  Without: {count(row.without.sessions, "session")}, {count(
                    row.without.deliveries,
                    "change"
                  )}
                </div>
                <div :if={row.dropped > 0} id={"dropped-#{row.key}"}>
                  {count(row.dropped, "session")} left out: no session of their work type on the other side.
                </div>
              </div>
              <span
                :if={row.known > 0 and row.gate != :ok}
                id={"gate-#{row.key}"}
                class="mt-1.5 inline-block rounded-md bg-muted px-1.5 py-0.5 text-[11px] text-muted-foreground"
              >
                {gate_text(row.gate)}
              </span>
            </td>
            <td
              :if={row.known == 0}
              id={"not-collected-#{row.key}"}
              colspan={length(@metrics)}
              class="py-3 text-muted-foreground"
            >
              Not collected: no session in this range sends this signal.
            </td>
            <td
              :for={metric <- @metrics}
              :if={row.known > 0}
              id={"cell-#{row.key}-#{metric}"}
              class="py-3 pr-4"
            >
              <.side label="With" metric={metric} side={row.with} />
              <.side label="Without" metric={metric} side={row.without} />
              <div :if={change(row, metric)} class="mt-1">
                <.change change={change(row, metric)} title="Difference from the sessions without it" />
              </div>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :metric, :atom, required: true
  attr :side, :map, required: true

  defp side(assigns) do
    value = assigns.side.values[assigns.metric]
    base = Metrics.get(assigns.metric).count
    n = Map.fetch!(assigns.side, base)

    assigns =
      assign(assigns,
        value: value,
        low: value != nil and Metrics.low_confidence?(n),
        n: n,
        unit: if(base == :deliveries, do: "changes", else: Atom.to_string(base))
      )

    ~H"""
    <div class="flex flex-wrap items-baseline gap-x-1.5 tabular-nums">
      <span class="w-14 text-muted-foreground">{@label}</span>
      <span class="font-medium">{Metrics.format(@metric, @value)}</span>
      <.low_confidence :if={@low} n={@n} unit={@unit} />
    </div>
    """
  end

  # The sessions list of a comparison: a configuration group or a skill.
  defp sessions_dims(%{kind: :config_group, label: label}), do: [config_group: label]
  defp sessions_dims(%{kind: :skill, label: label}), do: [skill: label]
  defp sessions_dims(_row), do: nil

  defp detail(%{kind: :skill}), do: "Sessions that ran this skill"

  defp detail(%{kind: :config_group, group: g}),
    do: "Configuration group of #{count(length(g.fingerprints), "configuration")}"

  defp detail(%{key: :short_prompts}), do: "Median prompt under 100 characters"
  defp detail(%{key: :medium_prompts}), do: "Median prompt of 100 to 499 characters"
  defp detail(%{key: :long_prompts}), do: "Median prompt of 500 characters or more"
  defp detail(_row), do: nil

  defp gate_text({kind, n, side}) do
    unit =
      case {kind, n} do
        {:sessions, 1} -> "session"
        {:sessions, _} -> "sessions"
        {:deliveries, 1} -> "delivered change"
        {:deliveries, _} -> "delivered changes"
      end

    "Needs #{n} more #{unit} #{side} it"
  end
end

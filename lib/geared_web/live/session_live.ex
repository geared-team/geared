defmodule GearedWeb.SessionLive do
  @moduledoc """
  One session: its anatomy on one time axis (`GearedWeb.Anatomy`), and the
  table of its prompts, model requests, tool calls, decisions and errors.
  `?only=failed` keeps only the failed calls and the approvals in the
  table, so a drill from a failure count opens them
  (`GearedWeb.SessionsLive`).

  The page shows the whole session. The sessions list and the totals of a
  range count only the part of a session in the range
  (`Geared.Analytics.SessionList`), so when the range of the URL cuts the
  session, a line gives that part, as the row of the list.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics
  alias Geared.Analytics.SessionList

  @limit 500

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, limit: @limit)}

  @impl true
  def handle_params(%{"id" => id} = params, _uri, socket) do
    only = if params["only"] == "failed", do: :failed
    socket = assign(socket, only: only)
    # Who may see a session decides, not the team filter of the URL: the
    # team only goes on to the menu (`GearedWeb.Layouts.app/1`).
    authorize(
      socket,
      Map.delete(params, "team"),
      :person,
      &load(&1, id, page_number(params["page"]))
    )
  end

  # The same message for a session that does not exist and for a session
  # that the viewer may not see.
  defp load(socket, id, requested) do
    %{access: access, only: only} = socket.assigns

    case Analytics.session(id, access, @limit, (requested - 1) * @limit, only) do
      nil ->
        socket |> put_flash(:error, "No data for this session.") |> push_navigate(to: ~p"/")

      session ->
        pages = max(ceil(session.shown / @limit), 1)
        page = min(requested, pages)
        offset = (page - 1) * @limit

        session =
          if page == requested,
            do: session,
            else: Analytics.session(id, access, @limit, offset, only)

        assign(socket,
          id: id,
          session: session,
          # The anatomy does not change with the page of the table.
          anatomy:
            if(socket.assigns[:id] == id,
              do: socket.assigns.anatomy,
              else: Geared.Analytics.SessionAnatomy.build(id)
            ),
          synced: GearedWeb.Freshness.pull_requests(),
          in_range: in_range(socket.assigns.range, access, id),
          page: page,
          pages: pages,
          rows: session.list
        )
    end
  end

  # The row of the session in the sessions list of the range, nil when the
  # session has no event in the range.
  defp in_range(range, access, id) do
    range
    |> DateRange.filters(access)
    |> SessionList.list(sessions: [id])
    |> Map.fetch!(:rows)
    |> List.first()
  end

  # A page number from the URL. Anything else gives page 1. The cap keeps the
  # offset within what the database accepts.
  defp page_number(param) do
    case Integer.parse(param || "1") do
      {n, ""} -> n |> max(1) |> min(1_000_000)
      _ -> 1
    end
  end

  defp person_path(person, range), do: ~p"/people/#{person}?#{Filters.page_query(range)}"

  defp short_name(person), do: person |> String.split("@") |> hd()

  # The path of the session page with the filter and the page.
  defp page_path(id, range, only, page) do
    query =
      range
      |> Filters.page_query()
      |> Map.merge(%{"only" => only && "failed", "page" => if(page > 1, do: page)})
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)

    ~p"/sessions/#{id}?#{query}"
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      current_path={~p"/sessions/#{@id}"}
      query={@range.query}
    >
      <.page_header>
        {@session.project || String.slice(@id, 0, 8)}
        <:line>A {agent_label(@session.agent)} session</:line>
        <:subtitle>
          <.link
            :if={@session.person}
            id="session-person"
            navigate={person_path(@session.person, @range)}
            class="font-medium text-foreground hover:text-accent-ink"
          >
            {@session.person}
          </.link>
          <span :if={@teams? and @session.team} id="session-team" class={@session.person && "ml-2"}>
            {@session.team}
          </span>
          <span class="block font-mono text-xs">{@id}</span>
          <span :if={@session.devices != []} id="session-devices" class="mt-1 block text-sm">
            <span :for={[name, id] <- @session.devices} class="block break-all">
              {name || "Unnamed device"} <code :if={id} class="text-xs">{id}</code>
            </span>
          </span>
        </:subtitle>
        <:actions>
          <.button
            :if={@session.person}
            id="session-back"
            navigate={person_path(@session.person, @range)}
            variant="ghost"
          >
            <.icon name="hero-arrow-left-micro" class="size-4" /> {short_name(@session.person)}
          </.button>
          <.button
            :if={!@session.person}
            id="session-back"
            navigate={Filters.nav_path("/", @range.query)}
            variant="ghost"
          >
            <.icon name="hero-arrow-left-micro" class="size-4" /> Home
          </.button>
        </:actions>
      </.page_header>

      <section id="answer" class="space-y-2">
        <p id="answer-text" class="text-base font-medium leading-snug">
          {answer(@session)}
        </p>
        <div id="freshness" class="text-xs text-muted-foreground">
          Last event of the session: {last_event(@session)} ({Analytics.timezone()})
        </div>
        <p :if={cut?(@session, @in_range)} id="session-in-range" class="max-w-4xl text-sm">
          {in_range_text(@in_range, @range)}
        </p>
      </section>

      <section id="session-summary" class="grid grid-cols-2 gap-3 text-sm md:grid-cols-4">
        <.fact
          label="Started"
          value={Calendar.strftime(@session.started_local, "%Y-%m-%d %H:%M")}
          hint={Analytics.timezone()}
        />
        <.fact label="Duration" value={duration(DateTime.diff(@session.ended, @session.started))} />
        <.fact
          label="Token cost"
          value={
            if @session.cost,
              do: "$" <> :erlang.float_to_binary(@session.cost * 1.0, decimals: 2),
              else: "not priced"
          }
          hint={if @session.estimated > 0, do: "estimated from tokens and list prices"}
        />
        <.fact
          label="Requests"
          value={"#{@session.requests}"}
          hint={"#{compact(@session.tokens)} tokens"}
        />
        <.fact :if={@session.subagents > 0} label="Subagent runs" value={"#{@session.subagents}"} />
        <.fact :if={@session.branch} label="Branch" value={@session.branch} />
        <.fact label="Commits" value={int(@session.commits)} />
        <.fact
          label="Lines"
          value={"+#{int(@session.measures["lines_added"])} / -#{int(@session.measures["lines_removed"])}"}
        />
      </section>

      <.card :if={@anatomy} id="anatomy" title="Timeline" synced={@synced}>
        <GearedWeb.Anatomy.anatomy id="anatomy-chart" anatomy={@anatomy} />
      </.card>

      <.card id="timeline" title="Events">
        <div class="mb-3 flex flex-wrap items-center gap-3 text-xs">
          <.pill_group>
            <.pill id="only-all" active={!@only} patch={page_path(@id, @range, nil, 1)}>
              All events
            </.pill>
            <.pill
              id="only-failed"
              active={@only == :failed}
              patch={page_path(@id, @range, :failed, 1)}
            >
              Failed calls and approvals only
            </.pill>
          </.pill_group>
          <span :if={@only} id="only-count" class="text-muted-foreground">
            {@session.shown} of {@session.events} events
          </span>
        </div>
        <div :if={@pages > 1} id="pages" class="mb-3 flex items-center gap-3 text-xs">
          <span class="text-muted-foreground">
            Page {@page} of {@pages} ({@session.shown} events)
          </span>
          <.link
            :if={@page > 1}
            patch={page_path(@id, @range, @only, @page - 1)}
            class="text-accent-ink hover:underline"
          >
            Previous
          </.link>
          <.link
            :if={@page < @pages}
            id="next-page"
            patch={page_path(@id, @range, @only, @page + 1)}
            class="text-accent-ink hover:underline"
          >
            Next
          </.link>
        </div>
        <p class="mb-3 text-xs text-muted-foreground">
          Geared does not store prompt text or tool output. It shows sizes, tools and outcomes.
        </p>
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Time</.th>
                <.th>Event</.th>
                <.th>Details</.th>
                <.th numeric>Running cost, USD</.th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={row <- @rows}
                class={[
                  "border-t border-border transition-colors hover:bg-muted",
                  failed?(row) && "text-destructive"
                ]}
              >
                <td class="whitespace-nowrap py-2 pr-4 text-xs tabular-nums text-muted-foreground">
                  +{offset(row.time, @session.started)}
                </td>
                <td class="whitespace-nowrap py-2 pr-4">
                  <span class={[
                    "rounded-md px-1.5 py-0.5 text-xs font-semibold",
                    if(failed?(row), do: "bg-destructive/15", else: "bg-muted")
                  ]}>
                    {label(row)}
                  </span>
                </td>
                <td class="py-2 pr-4">
                  <div :if={row.kind == "request"} class="flex flex-wrap items-center gap-1.5">
                    <span :if={row.data["model"]} class="break-all font-medium">{row.data["model"]}</span>
                    <GearedWeb.CostViz.speed value={row.data["speed"]} />
                  </div>
                  {details(row)}
                </td>
                <td class="py-2 text-right text-xs tabular-nums text-muted-foreground">
                  {if row.total > 0, do: :erlang.float_to_binary(row.total, decimals: 3)}
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <.empty :if={@rows == []}>No failed call or approval in this session.</.empty>
      </.card>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :hint, :string, default: nil

  defp fact(assigns) do
    ~H"""
    <div class="min-w-0 rounded-2xl border border-border bg-card p-4">
      <div class="text-sm font-medium text-muted-foreground">
        {@label}
      </div>
      <div class="mt-1.5 truncate text-2xl font-bold">{@value}</div>
      <div :if={@hint} class="text-xs text-muted-foreground">{@hint}</div>
    </div>
    """
  end

  defp failed?(%{kind: "tool_result", data: %{"success" => false}}), do: true
  defp failed?(%{kind: "api_error"}), do: true
  defp failed?(%{kind: "tool_decision", data: %{"decision" => "reject"}}), do: true
  defp failed?(%{kind: "turn_end", data: %{"status" => "failed"}}), do: true
  defp failed?(_), do: false

  defp label(%{kind: "request"}), do: "Model request"
  defp label(%{kind: "tool_result"}), do: "Tool call"
  defp label(%{kind: "tool_decision"}), do: "Permission"
  defp label(%{kind: "prompt"}), do: "Prompt"
  defp label(%{kind: "api_error"}), do: "API error"
  defp label(%{kind: "session_start"}), do: "Session start"
  defp label(%{kind: "subagent_start"}), do: "Subagent start"
  defp label(%{kind: "subagent_stop"}), do: "Subagent stop"
  defp label(%{kind: "skill"}), do: "Skill run"
  defp label(%{kind: "tool_size"}), do: "Tool result"
  defp label(%{kind: "session_config"}), do: "Configuration"
  defp label(%{kind: "mcp_connection"}), do: "MCP connection"

  defp label(%{kind: kind}),
    do: kind |> to_string() |> String.replace("_", " ") |> String.capitalize()

  @doc "The answer line of a session: how long it ran, what it did and what it cost."
  def answer(session) do
    cost =
      if session.cost,
        do: "cost $" <> :erlang.float_to_binary(session.cost * 1.0, decimals: 2),
        else: "has no price"

    commits = if session.commits == 1, do: "1 commit", else: "#{int(session.commits)} commits"
    requests = if session.requests == 1, do: "1 request", else: "#{session.requests} requests"

    "This session ran for #{duration(DateTime.diff(session.ended, session.started))}, " <>
      "made #{requests} and #{commits}, and #{cost}."
  end

  # The range cuts the session when the list row has another start or cost.
  defp cut?(_session, nil), do: true

  defp cut?(session, row),
    do:
      usd(row.cost) != usd(session.cost) or
        DateTime.truncate(row.started, :second) != DateTime.truncate(session.started, :second)

  defp in_range_text(nil, range),
    do:
      "None of this session is in the range of this page (#{DateRange.label(range)}), so the totals of the range do not count it."

  defp in_range_text(row, range),
    do:
      "In the range of this page (#{DateRange.label(range)}), the session started on " <>
        "#{Calendar.strftime(row.started_local, "%b %-d, %H:%M")}, ran for #{duration(row.duration)} " <>
        "and cost #{usd(row.cost)}. The sessions list and the totals of the range count only this part."

  defp last_event(session) do
    session.started_local
    |> NaiveDateTime.add(
      DateTime.diff(session.ended, session.started, :microsecond),
      :microsecond
    )
    |> Calendar.strftime("%Y-%m-%d %H:%M")
  end

  defp details(%{kind: kind, data: d}) when kind in ~w(compaction_start compaction_end),
    do: d["trigger"]

  defp details(%{kind: "interrupt", data: d}),
    do: Enum.join(Enum.reject([d["source"], d["reason"]], &is_nil/1), ", ")

  defp details(%{kind: "turn_end", data: %{"status" => "failed"} = d}),
    do: "Failed (#{d["error"] || "unknown"})"

  defp details(%{kind: "request", data: d}) do
    tokens =
      "#{compact(d["input_tokens"])} in, #{compact(d["output_tokens"])} out, #{compact(d["cache_read_tokens"])} cache read"

    Enum.join(Enum.reject([tokens, ms(d["duration_ms"])], &is_nil/1), ", ")
  end

  defp details(%{kind: "tool_result", data: d}) do
    outcome =
      if d["success"], do: "ok", else: "failed#{if d["error_type"], do: " (#{d["error_type"]})"}"

    Enum.join(
      Enum.reject(
        [d["tool"], d["command"] && "`#{d["command"]}`", outcome, ms(d["duration_ms"])],
        &is_nil/1
      ),
      ", "
    )
  end

  defp details(%{kind: "tool_decision", data: d} = event),
    do:
      [
        d["tool"],
        event[:command] && "`#{event.command}`",
        "#{d["decision"]} by #{d["decided_by"]}"
      ]
      |> Enum.filter(& &1)
      |> Enum.join(", ")

  defp details(%{kind: "prompt", data: d}), do: "#{d["prompt_length"]} characters"
  defp details(%{kind: "api_error", data: d}), do: "#{d["status_code"]}"
  defp details(%{kind: "skill", data: d}), do: d["skill"] || "a skill without a name"

  defp details(%{kind: "tool_size", data: d}),
    do:
      Enum.join(
        Enum.reject(
          [d["tool"], d["result_bytes"] && "#{compact(d["result_bytes"])} bytes"],
          &is_nil/1
        ),
        ", "
      )

  defp details(%{kind: "session_config", data: d}),
    do: d |> Map.get("parts", %{}) |> Map.keys() |> Enum.sort() |> Enum.join(", ")

  defp details(%{kind: "mcp_connection", data: d}),
    do:
      "#{d["server"] || "a server without a name"}: #{d["status"]}" <>
        if(d["error_code"], do: " (#{d["error_code"]})", else: "")

  defp details(%{data: d}),
    do:
      d
      |> Map.take(~w(model sandbox_policy approval_policy reasoning_effort agent_type))
      |> Enum.map_join(", ", fn {k, v} -> "#{k}: #{v}" end)

  defp ms(nil), do: nil
  defp ms(v) when v >= 1000, do: "#{Float.round(v / 1000, 1)} s"
  defp ms(v), do: "#{v} ms"

  defp offset(time, started) do
    s = DateTime.diff(time, started)
    h = div(s, 3600)
    m = div(rem(s, 3600), 60)
    sec = rem(s, 60)
    if h > 0, do: "#{h}:#{pad(m)}:#{pad(sec)}", else: "#{m}:#{pad(sec)}"
  end

  defp pad(n), do: String.pad_leading("#{n}", 2, "0")
end

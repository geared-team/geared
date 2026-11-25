defmodule GearedWeb.SessionLive do
  @moduledoc "The timeline of one session: prompts, model requests, tool calls, decisions and errors."

  use GearedWeb, :live_view

  alias Geared.Dashboard

  @limit 500

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, limit: @limit)}

  @impl true
  def handle_params(%{"id" => id} = params, _uri, socket) do
    requested = page_number(params["page"])

    case Dashboard.session(id, @limit, (requested - 1) * @limit) do
      nil ->
        {:noreply,
         socket |> put_flash(:error, "No data for this session.") |> push_navigate(to: ~p"/")}

      session ->
        pages = max(ceil(session.events / @limit), 1)
        page = min(requested, pages)
        offset = (page - 1) * @limit
        session = if page == requested, do: session, else: Dashboard.session(id, @limit, offset)

        # The running cost of a later page starts from the cost of the earlier pages.
        before = if offset > 0, do: Dashboard.session_cost_before(id, offset), else: 0.0

        {:noreply,
         assign(socket,
           id: id,
           session: session,
           page: page,
           pages: pages,
           rows: with_running_cost(session.list, before)
         )}
    end
  end

  # A page number from the URL. Anything else gives page 1. The cap keeps the
  # offset within what the database accepts.
  defp page_number(param) do
    case Integer.parse(param || "1") do
      {n, ""} -> n |> max(1) |> min(1_000_000)
      _ -> 1
    end
  end

  defp with_running_cost(events, start) do
    {rows, _} =
      Enum.map_reduce(events, start, fn e, total ->
        total = total + (e.data["cost_usd"] || 0)
        {Map.put(e, :total, total), total}
      end)

    rows
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="flex items-center justify-between gap-4">
        <div class="min-w-0">
          <div class="text-xs uppercase tracking-wide opacity-60">Session</div>
          <h1 class="text-xl font-semibold truncate">
            {@session.project || String.slice(@id, 0, 8)}
            <span class="font-normal opacity-60">· {agent_label(@session.agent)}</span>
          </h1>
          <p class="text-xs opacity-60 font-mono mt-1">{@id}</p>
        </div>
        <.link navigate={~p"/"} class="btn btn-sm btn-ghost">Dashboard</.link>
      </div>

      <section id="session-summary" class="grid grid-cols-2 md:grid-cols-4 gap-3 text-sm">
        <.fact
          label="Started"
          value={"#{Calendar.strftime(@session.started_local, "%Y-%m-%d %H:%M")} #{Geared.Dashboard.timezone()}"}
        />
        <.fact label="Duration" value={duration(DateTime.diff(@session.ended, @session.started))} />
        <.fact
          label="Cost"
          value={
            if @session.cost,
              do: "$" <> :erlang.float_to_binary(@session.cost * 1.0, decimals: 2),
              else: "not priced"
          }
          hint={if @session.estimated > 0, do: "estimated from the transcript"}
        />
        <.fact
          label="Requests"
          value={"#{@session.requests}"}
          hint={"#{compact(@session.tokens)} tokens"}
        />
        <.fact :if={@session.branch} label="Branch" value={@session.branch} />
        <.fact :if={@session.team} label="Team" value={@session.team} />
        <.fact label="Commits" value={int(@session.measures["commits"])} />
        <.fact
          label="Lines"
          value={"+#{int(@session.measures["lines_added"])} / -#{int(@session.measures["lines_removed"])}"}
        />
      </section>

      <section id="timeline" class="rounded-xl border border-base-300 p-4">
        <h2 class="text-sm font-medium mb-1">Timeline</h2>
        <div :if={@pages > 1} id="pages" class="flex items-center gap-3 text-xs mb-2">
          <span class="opacity-60">Page {@page} of {@pages} ({@session.events} events)</span>
          <.link :if={@page > 1} patch={~p"/sessions/#{@id}?#{%{page: @page - 1}}"} class="link">Previous</.link>
          <.link
            :if={@page < @pages}
            id="next-page"
            patch={~p"/sessions/#{@id}?#{%{page: @page + 1}}"}
            class="link"
          >Next</.link>
        </div>
        <p class="text-xs opacity-60 mb-3">
          Geared does not store prompt text or tool output. It shows sizes, tools and outcomes.
        </p>
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead class="text-left opacity-60">
              <tr>
                <th class="py-1.5 pr-3 font-normal">Time</th>
                <th class="py-1.5 pr-3 font-normal">Event</th>
                <th class="py-1.5 pr-3 font-normal">Details</th>
                <th class="py-1.5 font-normal text-right">Running cost</th>
              </tr>
            </thead>
            <tbody>
              <tr
                :for={row <- @rows}
                class={["border-t border-base-300", failed?(row) && "text-error"]}
              >
                <td class="py-1.5 pr-3 tabular-nums whitespace-nowrap opacity-70">
                  +{offset(row.time, @session.started)}
                </td>
                <td class="py-1.5 pr-3 whitespace-nowrap">{label(row)}</td>
                <td class="py-1.5 pr-3">{details(row)}</td>
                <td class="py-1.5 text-right tabular-nums opacity-70">
                  {if row.total > 0, do: "$" <> :erlang.float_to_binary(row.total, decimals: 3)}
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </section>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :hint, :string, default: nil

  defp fact(assigns) do
    ~H"""
    <div class="rounded-xl border border-base-300 p-3 min-w-0">
      <div class="text-xs uppercase tracking-wide opacity-60">{@label}</div>
      <div class="mt-0.5 font-medium truncate">{@value}</div>
      <div :if={@hint} class="text-xs opacity-60">{@hint}</div>
    </div>
    """
  end

  defp failed?(%{kind: "tool_result", data: %{"success" => false}}), do: true
  defp failed?(%{kind: "api_error"}), do: true
  defp failed?(%{kind: "tool_decision", data: %{"decision" => "reject"}}), do: true
  defp failed?(_), do: false

  defp label(%{kind: "request"}), do: "Model request"
  defp label(%{kind: "tool_result"}), do: "Tool call"
  defp label(%{kind: "tool_decision"}), do: "Permission"
  defp label(%{kind: "prompt"}), do: "Prompt"
  defp label(%{kind: "api_error"}), do: "API error"
  defp label(%{kind: "session_start"}), do: "Session start"
  defp label(%{kind: kind}), do: kind

  defp details(%{kind: "request", data: d}) do
    tokens =
      "#{compact(d["input_tokens"])} in, #{compact(d["output_tokens"])} out, #{compact(d["cache_read_tokens"])} cache read"

    Enum.join(Enum.reject([d["model"], tokens, ms(d["duration_ms"])], &is_nil/1), " · ")
  end

  defp details(%{kind: "tool_result", data: d}) do
    outcome =
      if d["success"], do: "ok", else: "failed#{if d["error_type"], do: " (#{d["error_type"]})"}"

    Enum.join(
      Enum.reject(
        [d["tool"], d["command"] && "`#{d["command"]}`", outcome, ms(d["duration_ms"])],
        &is_nil/1
      ),
      " · "
    )
  end

  defp details(%{kind: "tool_decision", data: d}),
    do: "#{d["tool"]} · #{d["decision"]} by #{d["decided_by"]}"

  defp details(%{kind: "prompt", data: d}), do: "#{d["prompt_length"]} characters"
  defp details(%{kind: "api_error", data: d}), do: "#{d["status_code"]} #{d["error"]}"

  defp details(%{data: d}),
    do:
      d
      |> Map.take(~w(model sandbox_policy approval_policy reasoning_effort))
      |> Enum.map_join(" · ", fn {k, v} -> "#{k}: #{v}" end)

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

defmodule GearedWeb.SessionLive do
  @moduledoc "The timeline of one session: prompts, model requests, tool calls, decisions and errors."

  use GearedWeb, :live_view

  alias Geared.Dashboard
  alias GearedWeb.DashboardLive

  @limit 500

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Dashboard.session(id, @limit) do
      nil ->
        {:ok,
         socket |> put_flash(:error, "No data for this session.") |> push_navigate(to: ~p"/")}

      session ->
        {:ok,
         assign(socket,
           id: id,
           session: session,
           rows: with_running_cost(session.list),
           limit: @limit
         )}
    end
  end

  defp with_running_cost(events) do
    {rows, _} =
      Enum.map_reduce(events, 0.0, fn e, total ->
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
            <span class="font-normal opacity-60">· {DashboardLive.agent_label(@session.agent)}</span>
          </h1>
          <p class="text-xs opacity-60 font-mono mt-1">{@id}</p>
        </div>
        <.link navigate={~p"/"} class="btn btn-sm btn-ghost">Dashboard</.link>
      </div>

      <section id="session-summary" class="grid grid-cols-2 md:grid-cols-4 gap-3 text-sm">
        <.fact label="Started" value={Calendar.strftime(@session.started, "%Y-%m-%d %H:%M UTC")} />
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
        <p :if={@session.events > @limit} class="text-xs opacity-60 mb-2">
          Shows the first {@limit} of {@session.events} events.
        </p>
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

  defp duration(s) when s < 60, do: "#{s} s"
  defp duration(s) when s < 3600, do: "#{div(s, 60)} min"
  defp duration(s), do: "#{Float.round(s / 3600, 1)} h"

  defp int(nil), do: "0"
  defp int(n), do: n |> round() |> Integer.to_string()

  defp compact(nil), do: "0"
  defp compact(n) when n >= 1_000_000, do: "#{Float.round(n / 1_000_000, 1)}M"
  defp compact(n) when n >= 1_000, do: "#{Float.round(n / 1_000, 1)}k"
  defp compact(n), do: "#{n}"
end

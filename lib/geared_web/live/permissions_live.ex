defmodule GearedWeb.PermissionsLive do
  @moduledoc """
  Shows which tools people approve by hand, and suggests allow rules that
  would remove those prompts.
  """

  use GearedWeb, :live_view

  alias Geared.Dashboard
  alias GearedWeb.DashboardLive

  @ranges [{"7d", "7 days", 7}, {"30d", "30 days", 30}, {"all", "All time", nil}]

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, ranges: @ranges)}

  @impl true
  def handle_params(params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "30d"
    {_, _, days} = List.keyfind(@ranges, range, 0)
    now = DateTime.utc_now()
    since = if days, do: DateTime.add(now, -days * 86_400), else: ~U[1970-01-01 00:00:00Z]

    rows =
      Dashboard.permissions(%{
        since: since,
        until: now,
        team: params["team"],
        agent: params["agent"]
      })

    {:noreply,
     assign(socket,
       range: range,
       rows: Enum.map(rows, &Map.put(&1, :suggestion, suggestion(&1))),
       totals: totals(rows),
       claude_without_command?:
         Enum.any?(
           rows,
           &(&1.agent == "claude_code" and &1.tool == "Bash" and is_nil(&1.command))
         )
     )}
  end

  defp totals(rows) do
    sum = fn key -> Enum.sum_by(rows, &Map.fetch!(&1, key)) end
    %{by_user: sum.(:by_user), rejected: sum.(:rejected), automatic: sum.(:automatic)}
  end

  @doc """
  An allow rule for Claude Code `permissions.allow`, or nil. Geared never
  suggests a rule for all Bash commands: a Bash rule needs a command prefix.
  """
  def suggestion(%{agent: "claude_code", by_user: n}) when n == 0, do: nil
  def suggestion(%{agent: "claude_code", tool: "Bash", command: nil}), do: nil

  def suggestion(%{agent: "claude_code", tool: "Bash", command: command}),
    do: "Bash(#{command}:*)"

  def suggestion(%{agent: "claude_code", tool: tool}) when is_binary(tool), do: tool
  def suggestion(_row), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="flex items-center justify-between gap-4">
        <div>
          <h1 class="text-xl font-semibold">Permission prompts</h1>
          <p class="text-sm opacity-70 mt-1">
            Each prompt that a person approves by hand stops the agent until someone answers it.
          </p>
        </div>
        <.link navigate={~p"/"} class="btn btn-sm btn-ghost">Dashboard</.link>
      </div>

      <div class="flex gap-2 text-sm">
        <.link
          :for={{key, label, _} <- @ranges}
          id={"range-#{key}"}
          patch={~p"/permissions?#{%{range: key}}"}
          class={[
            "rounded-full px-3 py-1 border",
            if(key == @range,
              do: "bg-base-content text-base-100 border-base-content",
              else: "border-base-300 hover:border-base-content"
            )
          ]}
        >
          {label}
        </.link>
      </div>

      <section id="permission-totals" class="grid grid-cols-3 gap-3">
        <div class="rounded-xl border border-base-300 p-4">
          <div class="text-xs uppercase tracking-wide opacity-60">Approved by hand</div>
          <div class="mt-1 text-2xl font-semibold tabular-nums">{@totals.by_user}</div>
        </div>
        <div class="rounded-xl border border-base-300 p-4">
          <div class="text-xs uppercase tracking-wide opacity-60">Rejected</div>
          <div class="mt-1 text-2xl font-semibold tabular-nums">{@totals.rejected}</div>
        </div>
        <div class="rounded-xl border border-base-300 p-4">
          <div class="text-xs uppercase tracking-wide opacity-60">Allowed by configuration</div>
          <div class="mt-1 text-2xl font-semibold tabular-nums">{@totals.automatic}</div>
        </div>
      </section>

      <section id="permission-table" class="rounded-xl border border-base-300 p-4">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead class="text-left opacity-60">
              <tr>
                <th class="py-2 pr-4 font-normal">Agent</th>
                <th class="py-2 pr-4 font-normal">Tool</th>
                <th class="py-2 pr-4 font-normal">Command</th>
                <th class="py-2 pr-4 font-normal text-right">By hand</th>
                <th class="py-2 pr-4 font-normal text-right">Rejected</th>
                <th class="py-2 pr-4 font-normal text-right">Automatic</th>
                <th class="py-2 font-normal">Suggested allow rule</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @rows} class="border-t border-base-300">
                <td class="py-2 pr-4">{DashboardLive.agent_label(row.agent)}</td>
                <td class="py-2 pr-4">{row.tool}</td>
                <td class="py-2 pr-4 font-mono text-xs">{row.command || "–"}</td>
                <td class="py-2 pr-4 text-right tabular-nums">{row.by_user}</td>
                <td class="py-2 pr-4 text-right tabular-nums">{row.rejected}</td>
                <td class="py-2 pr-4 text-right tabular-nums">{row.automatic}</td>
                <td class="py-2 font-mono text-xs">{row.suggestion || "–"}</td>
              </tr>
            </tbody>
          </table>
          <p :if={@rows == []} class="text-sm opacity-60 py-2">
            No permission decisions in this range.
          </p>
        </div>
      </section>

      <section id="permission-notes" class="text-sm opacity-70 space-y-2">
        <p>
          Add a suggested rule to <code>permissions.allow</code>
          in <code>.claude/settings.json</code>
          only when the command is safe to run without a question. Geared never suggests a rule for all Bash commands.
        </p>
        <p :if={@claude_without_command?}>
          Claude Code sends the command only when <code>OTEL_LOG_TOOL_DETAILS=1</code>
          is set. Without it, Geared cannot suggest a rule for Bash.
        </p>
        <p>
          For Codex, Geared shows the command prefix. Use the Codex approval settings to allow it.
          Imported transcripts do not record permission decisions, so this report uses OpenTelemetry data only.
        </p>
      </section>
    </Layouts.app>
    """
  end
end

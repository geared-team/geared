defmodule GearedWeb.PermissionsLive do
  @moduledoc """
  Shows which tools people approve by hand, and suggests allow rules that
  would remove those prompts.
  """

  use GearedWeb, :live_view

  alias Geared.Analytics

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
      Analytics.permissions(%{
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
    do: "Bash(#{command} *)"

  def suggestion(%{agent: "claude_code", tool: tool}) when is_binary(tool), do: tool
  def suggestion(_row), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <.page_header eyebrow="Report">
        Permission prompts
        <:subtitle>
          Each prompt that a person approves by hand stops the agent until someone answers it.
        </:subtitle>
      </.page_header>

      <div>
        <.pill_group>
          <.pill
            :for={{key, label, _} <- @ranges}
            id={"range-#{key}"}
            active={key == @range}
            patch={~p"/permissions?#{%{range: key}}"}
          >
            {label}
          </.pill>
        </.pill_group>
      </div>

      <section id="permission-totals" class="grid gap-3 sm:grid-cols-3">
        <.stat id="total-by-hand" label="Approved by hand" value={"#{@totals.by_user}"} />
        <.stat id="total-rejected" label="Rejected" value={"#{@totals.rejected}"} />
        <.stat id="total-automatic" label="Allowed by configuration" value={"#{@totals.automatic}"} />
      </section>

      <.card id="permission-table" title="Decisions by command">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Agent</.th>
                <.th>Tool</.th>
                <.th>Command</.th>
                <.th numeric>By hand</.th>
                <.th numeric>Rejected</.th>
                <.th numeric>Automatic</.th>
                <.th>Suggested allow rule</.th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @rows} class="border-t border-border transition-colors hover:bg-muted">
                <td class="py-2.5 pr-4">{agent_label(row.agent)}</td>
                <td class="py-2.5 pr-4">{row.tool || "unknown tool"}</td>
                <td class="py-2.5 pr-4 font-mono text-xs">{row.command || "–"}</td>
                <td class="py-2.5 pr-4 text-right font-mono text-xs tabular-nums">{row.by_user}</td>
                <td class="py-2.5 pr-4 text-right font-mono text-xs tabular-nums">{row.rejected}</td>
                <td class="py-2.5 pr-4 text-right font-mono text-xs tabular-nums">{row.automatic}</td>
                <td class="py-2.5 font-mono text-xs">
                  <code :if={row.suggestion} class="rounded-md bg-muted px-1.5 py-0.5 text-accent-ink">
                    {row.suggestion}
                  </code>
                  <span :if={!row.suggestion} class="text-muted-foreground">–</span>
                </td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@rows == []}>No permission decisions in this range.</.empty>
        </div>
      </.card>

      <section id="permission-notes" class="max-w-3xl space-y-2 text-sm text-muted-foreground">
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

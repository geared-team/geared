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
    authorize(socket, params, :team, &load(&1, range))
  end

  defp load(socket, range) do
    {_, _, days} = List.keyfind(@ranges, range, 0)
    now = DateTime.utc_now()
    since = if days, do: DateTime.add(now, -days * 86_400), else: ~U[1970-01-01 00:00:00Z]
    filters = Map.merge(socket.assigns.access, %{since: since, until: now})
    rows = Analytics.permissions(filters)

    assign(socket,
      withheld: Geared.Analytics.Privacy.withheld?(filters),
      range: range,
      rows: Enum.map(rows, &Map.put(&1, :suggestion, Analytics.Permissions.suggestion(&1))),
      totals: totals(rows),
      claude_without_command?:
        Enum.any?(
          rows,
          &(&1.agent == "claude_code" and &1.tool == "Bash" and is_nil(&1.command))
        )
    )
  end

  defp totals(rows) do
    sum = fn key -> Enum.sum_by(rows, &Map.fetch!(&1, key)) end
    Map.new(~w(by_user automatic rejected_by_user rejected_by_rule)a, &{&1, sum.(&1)})
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)
  def render(%{withheld: true} = assigns), do: Layouts.withheld(assigns, "/permissions")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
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

      <section id="permission-totals" class="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        <.stat id="total-by-hand" label="Approved by hand" value={"#{@totals.by_user}"} />
        <.stat
          id="total-rejected-by-hand"
          label="Rejected by hand"
          value={"#{@totals.rejected_by_user}"}
        />
        <.stat
          id="total-rejected-by-rule"
          label="Rejected by a rule"
          value={"#{@totals.rejected_by_rule}"}
        />
        <.stat id="total-automatic" label="Allowed by a rule" value={"#{@totals.automatic}"} />
      </section>

      <.card id="permission-table" title="Decisions by command">
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Agent</.th>
                <.th>Tool</.th>
                <.th>Command</.th>
                <.th numeric>Approved by hand</.th>
                <.th numeric>Rejected by hand</.th>
                <.th numeric>Rejected by a rule</.th>
                <.th numeric>Allowed by a rule</.th>
                <.th>Suggested allow rule</.th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @rows} class="border-t border-border transition-colors hover:bg-muted">
                <td class="py-2.5 pr-4">{agent_label(row.agent)}</td>
                <td class="py-2.5 pr-4">{row.tool || "unknown tool"}</td>
                <td class="py-2.5 pr-4 font-mono text-xs">{row.command || "–"}</td>
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">{row.by_user}</td>
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                  {row.rejected_by_user}
                </td>
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                  {row.rejected_by_rule}
                </td>
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">{row.automatic}</td>
                <td class="py-2.5 text-xs">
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
          By hand: a person answered the prompt, also when they stopped the tool call. By a rule: the configuration or a hook decided without a person.
        </p>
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

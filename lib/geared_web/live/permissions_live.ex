defmodule GearedWeb.PermissionsLive do
  @moduledoc """
  Which tool calls wait for an approval by hand? The page follows the page anatomy of
  `docs/vision.md`: the approvals by hand with their change, the decisions
  by hand and by rule, the time that agents waited for the decisions
  (`Geared.Analytics.Permissions.waits/1`), the edit decisions, the
  findings of the area (allow rules for frequent prompts, by the minutes
  they save), and the decisions by command with their wait and a
  suggested allow rule for each.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics
  alias Geared.Analytics.Permissions
  alias GearedWeb.{Answers, Leverage, Metrics, PageAnswer, Table}

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @doc "The columns of the decisions table and of its CSV export."
  def columns do
    [
      %{key: nil, label: "Agent", numeric: false, csv: &agent_label(&1.agent)},
      %{key: nil, label: "Tool", numeric: false, csv: & &1.tool},
      %{key: nil, label: "Command", numeric: false, csv: & &1.command},
      %{key: nil, label: "Approved by hand", numeric: true, csv: & &1.by_user},
      %{
        key: nil,
        label: "Waiting (minutes)",
        numeric: true,
        csv: &Float.round(&1.wait_seconds / 60, 1)
      },
      %{key: nil, label: "Sessions with these approvals", numeric: true, csv: & &1.sessions},
      %{key: nil, label: "Rejected by hand", numeric: true, csv: & &1.rejected_by_user},
      %{key: nil, label: "Rejected by a rule", numeric: true, csv: & &1.rejected_by_rule},
      %{key: nil, label: "Allowed by a rule", numeric: true, csv: & &1.automatic},
      %{key: nil, label: "Suggested allow rule", numeric: false, csv: & &1.suggestion}
    ]
  end

  @doc "All rows of the decisions table for the CSV export."
  def export(range, access, _params),
    do: {:ok, "permissions", columns(), decision_rows(filters(range, access))}

  # All time also reads the decisions older than the raw rows.
  defp filters(range, access),
    do: DateRange.filters(range, access, all_since: ~U[1970-01-01 00:00:00Z])

  defp decision_rows(filters) do
    for row <- Analytics.permissions(filters),
        do: Map.put(row, :suggestion, Permissions.suggestion(row))
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load(&1, params))
  end

  defp load(socket, params) do
    %{range: range, access: access} = socket.assigns
    filters = filters(range, access)
    rows = decision_rows(filters)
    approvals = Permissions.approvals_by_hand(filters)
    suggested = Enum.filter(rows, & &1.suggestion)
    previous = PageAnswer.previous(filters, &Permissions.approvals_by_hand/1)
    measures = Analytics.measures(filters)
    {page, table} = Table.slice(rows, Table.params(params, columns(), {nil, "desc"}))

    socket
    |> assign(
      rows: page,
      table: table,
      totals: totals(rows),
      compared: previous != nil,
      answer:
        Answers.permissions(
          approvals,
          previous,
          Enum.sum_by(suggested, & &1.by_user),
          Enum.sum_by(suggested, & &1.approval_wait_seconds),
          range,
          filters
        ),
      waits: Permissions.waits(filters),
      accepted: measures["edits_accepted"] || 0,
      rejected: measures["edits_rejected"] || 0,
      claude_without_command?:
        Enum.any?(
          rows,
          &(&1.agent == "claude_code" and &1.tool == "Bash" and is_nil(&1.command))
        )
    )
    |> assign_async(:findings, fn ->
      {:ok,
       %{findings: Leverage.area_findings(filters, ["/permissions"], DateRange.query(range))}}
    end)
  end

  defp totals(rows) do
    sum = fn key -> Enum.sum_by(rows, &Map.fetch!(&1, key)) end
    Map.new(~w(by_user automatic rejected_by_user rejected_by_rule)a, &{&1, sum.(&1)})
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Permissions
        <:line>Which tool calls wait for an approval by hand?</:line>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <PageAnswer.answer range={@range} compared={@compared}>{@answer}</PageAnswer.answer>

      <div class="grid gap-3 lg:grid-cols-3">
        <.card id="permission-totals" title="Tool permission decisions">
          <.rows rows={[
            {Metrics.name(:approvals_by_hand), "#{@totals.by_user}", nil, nil},
            {"Rejected by hand", "#{@totals.rejected_by_user}", nil, nil},
            {"Rejected by a rule", "#{@totals.rejected_by_rule}", nil, nil},
            {"Allowed by a rule", "#{@totals.automatic}", nil, nil}
          ]} />
          <p class="mt-3 text-xs text-muted-foreground">
            By hand: a person answered the prompt, also when they stopped the tool call. By a rule: the configuration or a hook decided without a person.
          </p>
        </.card>

        <.card id="permission-waits" title="Waiting for a decision">
          <.rows rows={[
            {"Waiting", if(@waits.waited > 0, do: duration(@waits.wait_seconds), else: "–"), nil,
             nil},
            {"Median wait", if(@waits.median_seconds, do: duration(@waits.median_seconds), else: "–"),
             nil, nil},
            {"Prompts with a wait time", "#{@waits.waited}",
             share_label(@waits.waited, @waits.prompts), nil},
            {"Prompts with no wait time", "#{@waits.prompts - @waits.waited}", nil, nil}
          ]} />
          <p class="mt-3 text-xs text-muted-foreground">
            From the time a prompt opens to the time a person decides. The agent stops until then.
          </p>
          <.how id="permission-waits-how">
            <p>
              The open time comes from the PermissionRequest hook and the decision from the OpenTelemetry tool_decision event. A prompt needs both to have a wait time. {@waits.no_open} decisions by hand have no open, for example from Codex or from a machine without the hook. {@waits.no_decision} prompts opened with no decision, for example from a machine without OpenTelemetry. Geared does not guess these waits.
            </p>
            <p :if={@waits.long > 0}>
              {@waits.long} waits are longer than 15 minutes, so the person was likely away. They stay in the total.
            </p>
          </.how>
        </.card>

        <.card id="decisions" title="Edit decisions">
          <.rows rows={[
            {"Accepted", int(@accepted), nil, nil},
            {"Rejected", int(@rejected), nil, nil},
            {"Accept rate", share_label(@accepted, @accepted + @rejected), nil, nil}
          ]} />
          <p class="mt-3 text-xs text-muted-foreground">
            The edits that a person accepted or rejected in Claude Code. A signal of tool quality, not of productivity. Claude Code telemetry only, not imported transcripts.
          </p>
        </.card>
      </div>

      <.async_result :let={findings} assign={@findings}>
        <:loading>
          <.card id="trim" title="What to change">
            <p class="py-6 text-center text-sm text-muted-foreground">Loading the findings...</p>
          </.card>
        </:loading>
        <Leverage.trim findings={findings} title="What to change" />
      </.async_result>

      <.card id="permission-table" title="Decisions by command">
        <div :if={@table.total > 0} class="mb-3">
          <Table.tools
            for="permission-rows"
            export="permissions"
            range={@range}
            total={@table.total}
          />
        </div>
        <div class="overflow-x-auto">
          <table id="permission-rows" class="w-full text-sm">
            <thead>
              <tr>
                <.th>Agent</.th>
                <.th>Tool</.th>
                <.th>Command</.th>
                <.th numeric>Approved by hand</.th>
                <.th numeric>Waiting</.th>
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
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                  {row.by_user}
                  <.link
                    :if={row.sessions > 0 and row.tool}
                    navigate={
                      Filters.path(@range, @access, "/sessions",
                        agent: row.agent,
                        approval: Enum.join([row.tool | List.wrap(row.command)], " ")
                      )
                    }
                    title="Open the sessions with these approvals"
                    class="block text-muted-foreground underline decoration-border underline-offset-2 hover:text-accent-ink"
                  >
                    {sessions_text(row.sessions)}
                  </.link>
                </td>
                <td class="py-2.5 pr-4 text-right text-xs tabular-nums">
                  {if row.wait_seconds > 0, do: duration(row.wait_seconds), else: "–"}
                </td>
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
        <Table.pager :if={@table.total > 0} id="permission-pager" table={@table} range={@range} />
        <div id="permission-notes" class="mt-3 space-y-2 text-xs text-muted-foreground">
          <p>
            Under each count of approvals by hand, the number of sessions with these approvals opens the list of those sessions. Waiting is the measured wait of the decisions by hand of the row. A row with no wait time shows a dash.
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
        </div>
      </.card>
    </Layouts.app>
    """
  end
end

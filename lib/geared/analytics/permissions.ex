defmodule Geared.Analytics.Permissions do
  @moduledoc "Permission decisions, for the permission prompt report."

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event

  @doc """
  Permission decisions grouped by agent, tool and command prefix. The
  command comes from the tool call with the same call ID, when the agent
  sent one.
  """
  def permissions(filters) do
    # Codex can send two tool results for one call, and an exporter can send a
    # batch twice. One command for each call keeps every decision counted once.
    # Only the sessions with a decision in the filters can match. A list, not
    # a subquery, so Postgres reads their rows through an index.
    decided =
      from(d in Event, where: d.kind == "tool_decision", distinct: true, select: d.session_id)
      |> scope(filters)
      |> Repo.all()

    commands =
      from(r in Event,
        where:
          r.kind == "tool_result" and not is_nil(fragment("?->>'call_id'", r.data)) and
            r.session_id in ^decided,
        group_by: [r.session_id, fragment("?->>'call_id'", r.data)],
        select: %{
          session_id: r.session_id,
          call_id: fragment("?->>'call_id'", r.data),
          command: max(fragment("?->>'command'", r.data))
        }
      )

    from(d in Event,
      left_join: r in subquery(commands),
      on: r.session_id == d.session_id and r.call_id == fragment("?->>'call_id'", d.data),
      where: d.kind == "tool_decision",
      group_by: [d.agent, selected_as(:tool), selected_as(:command_prefix)],
      select: %{
        agent: d.agent,
        tool: selected_as(fragment("?->>'tool'", d.data), :tool),
        command:
          selected_as(fragment("coalesce(?->>'command', ?)", d.data, r.command), :command_prefix),
        by_user:
          selected_as(
            filter(
              count(d.id),
              fragment("?->>'decided_by' = 'user' AND ?->>'decision' = 'accept'", d.data, d.data)
            ),
            :by_user
          ),
        rejected: filter(count(d.id), fragment("?->>'decision' = 'reject'", d.data)),
        automatic: filter(count(d.id), fragment("?->>'decided_by' = 'config'", d.data))
      },
      order_by: [desc: selected_as(:by_user), desc: count(d.id)]
    )
    |> scope(filters)
    |> Repo.all()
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
end

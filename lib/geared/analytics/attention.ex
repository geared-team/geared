defmodule Geared.Analytics.Attention do
  @moduledoc """
  Where human attention goes, and what kind of work the sessions do. All
  of it comes from OpenTelemetry, for Claude Code and Codex.

  - Prompts and short prompts: human prompts (`Geared.Analytics.Timing`),
    and those under 20 characters, such as "continue". They show how often
    a person had to push an agent.
  - Approvals: permission prompts that a person answered by hand.
  - Waiting: the human response time of `Geared.Analytics.Timing`, from the
    end of a turn to the next human prompt. A wait of more than 15 minutes
    is time away, so it is not in the waits.
  - Work type: each session gets one type from its tool calls and commits.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event
  alias Geared.Analytics.Timing

  def attention(filters) do
    timing = Timing.load(filters)
    prompts = Enum.sum_by(timing, & &1.prompts)
    short = Enum.sum_by(timing, & &1.short_prompts)

    approvals =
      from(e in Event,
        where:
          e.kind == "tool_decision" and fragment("?->>'decided_by' = 'user'", e.data) and
            fragment("?->>'decision' = 'accept'", e.data),
        select: count(e.id)
      )
      |> scope(filters)
      |> Repo.one()

    sessions =
      from(e in Event, where: not is_nil(e.kind), select: count(e.session_id, :distinct))
      |> scope(filters)
      |> Repo.one()

    waits = Enum.flat_map(timing, & &1.waits)

    %{
      prompts: prompts,
      short_prompts: short,
      short_share: if(prompts > 0, do: short / prompts),
      approvals: approvals,
      sessions: sessions,
      approvals_per_session: if(sessions > 0, do: approvals / sessions),
      wait_hours: Enum.sum(waits) / 3600,
      waits: length(waits),
      median_wait_seconds: median(waits)
    }
  end

  @doc """
  Sessions and spend by work type. A session is "code" when it committed or
  edited files, "research" when a third of its tool calls read the web,
  "operations" when it ran shell commands, "reading" when it only read
  files, and "chat" without tool calls.
  """
  def work_types(filters) do
    tools =
      from(e in Event,
        where: e.kind == "tool_result" and not is_nil(e.session_id),
        group_by: [e.session_id, fragment("?->>'tool'", e.data)],
        select: {e.session_id, fragment("?->>'tool'", e.data), count(e.id)}
      )
      |> scope(filters)
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), fn {_, tool, n} -> {category(tool), n} end)

    committed =
      from(e in Event, where: e.kind == "commit", distinct: true, select: e.session_id)
      |> Repo.all()
      |> MapSet.new()

    costs =
      from(e in requests(filters),
        where: not is_nil(e.session_id),
        group_by: e.session_id,
        select: {e.session_id, sum(cost_sql(e.data))}
      )
      |> Repo.all()
      |> Map.new()

    ids =
      from(e in Event,
        where: not is_nil(e.kind) and not is_nil(e.session_id),
        distinct: true,
        select: e.session_id
      )
      |> scope(filters)
      |> Repo.all()

    ids
    |> Enum.group_by(&type(Map.get(tools, &1, []), MapSet.member?(committed, &1)))
    |> Enum.map(fn {type, sessions} ->
      priced = for s <- sessions, c = costs[s], do: c
      %{type: type, sessions: length(sessions), spend: if(priced != [], do: Enum.sum(priced))}
    end)
    |> Enum.sort_by(&(-&1.sessions))
  end

  defp type(_counts, true), do: "code"

  defp type(counts, false) do
    by = Enum.reduce(counts, %{}, fn {cat, n}, acc -> Map.update(acc, cat, n, &(&1 + n)) end)
    total = by |> Map.values() |> Enum.sum()

    cond do
      total == 0 -> "chat"
      Map.get(by, :edit, 0) > 0 -> "code"
      Map.get(by, :web, 0) / total >= 1 / 3 -> "research"
      Map.get(by, :shell, 0) > 0 -> "operations"
      true -> "reading"
    end
  end

  @doc "The category of a tool name, for Claude Code and Codex."
  def category(tool) when tool in ~w(Edit Write MultiEdit NotebookEdit apply_patch), do: :edit
  def category(tool) when tool in ~w(Bash exec_command shell local_shell), do: :shell
  def category(tool) when tool in ~w(WebFetch WebSearch web_search), do: :web
  def category("mcp__claude-in-chrome__" <> _), do: :web
  def category(tool) when tool in ~w(Read Grep Glob LS read_file list_dir), do: :read
  def category(_tool), do: :other

  defp median([]), do: nil

  defp median(values) do
    sorted = Enum.sort(values)
    Enum.at(sorted, div(length(sorted), 2))
  end
end

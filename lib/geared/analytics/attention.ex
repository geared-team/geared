defmodule Geared.Analytics.Attention do
  @moduledoc """
  Where human attention goes, and what kind of work the sessions do. All
  of it comes from OpenTelemetry, for Claude Code and Codex.

  - Short prompts: prompts under #{20} characters, such as "continue". They
    show how often a person had to push an agent. Geared has not checked
    whether an agent also counts machine messages as prompts.
  - Approvals: permission prompts that a person answered by hand.
  - Waiting: the time from the end of a turn (a Stop hook) to the next
    prompt, capped at 15 minutes, because after that the person is away,
    not waiting.
  - Work type: each session gets one type from its tool calls and commits.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event

  @short 20
  @wait_cap 15 * 60

  def short_threshold, do: @short

  def attention(filters) do
    prompts =
      from(e in Event,
        where: e.kind == "prompt",
        select: %{
          total: count(e.id),
          short: filter(count(e.id), fragment("(?->>'prompt_length')::int < ?", e.data, ^@short)),
          sessions: count(e.session_id, :distinct)
        }
      )
      |> scope(filters)
      |> Repo.one()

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

    waits = filters |> waits() |> Enum.map(&elem(&1, 1))

    %{
      prompts: prompts.total,
      short_prompts: prompts.short,
      short_share: if(prompts.total > 0, do: prompts.short / prompts.total),
      approvals: approvals,
      sessions: sessions,
      approvals_per_session: if(sessions > 0, do: approvals / sessions),
      wait_hours: Enum.sum(waits) / 3600,
      waits: length(waits),
      median_wait_seconds: median(waits)
    }
  end

  @doc """
  The estimated human time of each session: for each turn end, the time to
  the next prompt, capped at 15 minutes. For agents that report no human
  time, as a map of session to seconds.
  """
  def estimated_human_seconds(filters) do
    filters
    |> waits()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, waits} -> {id, Enum.sum(waits)} end)
  end

  # For each turn end (a hook `turn_end` row), the time to the next prompt
  # of the same session, capped. A prompt comes from OpenTelemetry or from a
  # hook `turn_start` row. Returns `{session_id, seconds}` pairs.
  defp waits(filters) do
    ends =
      from(e in Event, where: e.kind == "turn_end", select: {e.session_id, e.time})
      |> scope(Map.delete(filters, :person))
      |> person_sessions(filters)
      |> Repo.all()

    ids = ends |> Enum.map(&elem(&1, 0)) |> Enum.uniq()

    prompts =
      from(e in Event,
        where: e.kind in ["prompt", "turn_start"] and e.session_id in ^ids,
        select: {e.session_id, e.time}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {id, times} -> {id, Enum.sort(times, DateTime)} end)

    for {id, ended} <- ends,
        next = Enum.find(Map.get(prompts, id, []), &(DateTime.compare(&1, ended) == :gt)) do
      {id, min(DateTime.diff(next, ended), @wait_cap)}
    end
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

defmodule Geared.Analytics.Modes do
  @moduledoc """
  The mode of a session: `:interactive` when a person works in it, or
  `:autonomous` when an agent runs on its own, for example `claude -p`,
  `codex exec`, an Agent SDK app or a CI job.

  The rule (`classify/1`), in this order:

  1. A person acted in the session → interactive. The agent measured human
     active time (Claude Code `active_time` of type `user`), or a person
     answered a permission prompt by hand.
  2. The agent says that it runs without its terminal UI → autonomous.
     - Claude Code sends `query_source` `sdk` on each model request from
       `claude -p` and from the Agent SDK. The terminal UI sends
       `repl_main_thread`.
     - Codex sends `originator` and `service.name` `codex_exec` from
       `codex exec`. The terminal UI sends `codex-tui` and `codex_cli_rs`.
  3. No signal → interactive. Geared calls a session autonomous only on
     evidence.

  Geared reads the mode from the stored attributes, so it also works for
  rows that arrived before this rule existed.

  Limits, from real captures of Claude Code 2.1.332 and Codex 0.171.0:

  - `terminal.type` does not show the mode. `claude -p` sends the type of
    the terminal that started it.
  - Hook rows have no mode signal. A Cursor, OpenCode or Gemini CLI session
    is interactive unless a person signal or an OpenTelemetry marker says
    otherwise.
  - A person who types into an app that uses the Agent SDK, without human
    active time and without approvals by hand, shows as autonomous.
  - A prompt count is not a signal: a Codex terminal session can start an
    internal thread with its own prompt, and a script can send many prompts.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.{Event, MetricPoint}

  @doc """
  The mode from the signals of one session: `headless` (a marker from rule
  2), `human_seconds` (measured) and `hand_decisions` (permission prompts
  that a person answered).
  """
  def classify(%{human_seconds: human, hand_decisions: hand, headless: headless}) do
    cond do
      human > 0 or hand > 0 -> :interactive
      headless -> :autonomous
      true -> :interactive
    end
  end

  @doc "The mode of each session in `ids`, as a map. Every ID is in the map."
  def of(ids) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    events =
      from(e in Event,
        where: e.source == "otel" and e.session_id in ^ids,
        group_by: e.session_id,
        select:
          {e.session_id,
           %{
             headless:
               fragment(
                 "bool_or(?->>'query_source' = 'sdk' OR ?->>'originator' = 'codex_exec' OR ?->>'service.name' = 'codex_exec')",
                 e.attributes,
                 e.attributes,
                 e.attributes
               ),
             hand_decisions:
               filter(
                 count(e.id),
                 e.kind == "tool_decision" and fragment("?->>'decided_by' = 'user'", e.data)
               )
           }}
      )
      |> Repo.all()
      |> Map.new()

    human =
      from(p in MetricPoint,
        where: p.session_id in ^ids and p.measure == "human_seconds",
        group_by: p.session_id,
        select: {p.session_id, sum(p.value)}
      )
      |> Repo.all()
      |> Map.new()

    Map.new(ids, fn id ->
      signals = Map.get(events, id, %{headless: false, hand_decisions: 0})

      {id,
       classify(%{
         headless: signals.headless || false,
         hand_decisions: signals.hand_decisions,
         human_seconds: Map.get(human, id, 0)
       })}
    end)
  end

  @doc """
  The sessions, the spend and the merged changes of each mode in the
  filters. `total` is the `total` of `Geared.Analytics.Overview.overview/1`,
  which counts the deliveries of each mode.
  """
  def split(filters, total) do
    ids =
      from(e in Event,
        where: not is_nil(e.kind) and not is_nil(e.session_id),
        distinct: true,
        select: e.session_id
      )
      |> scope(filters)
      |> Repo.all()

    modes = of(ids)

    spend =
      from(e in requests(filters),
        where: not is_nil(e.session_id),
        group_by: e.session_id,
        select: {e.session_id, sum(cost_sql(e.data))}
      )
      |> Repo.all()

    for mode <- [:interactive, :autonomous], into: %{} do
      {mode,
       %{
         sessions: Enum.count(modes, &(elem(&1, 1) == mode)),
         spend: for({id, c} <- spend, modes[id] == mode, c, do: c) |> Enum.sum(),
         deliveries:
           if(mode == :autonomous,
             do: total.autonomous_deliveries,
             else: total.deliveries - total.autonomous_deliveries
           )
       }}
    end
  end
end

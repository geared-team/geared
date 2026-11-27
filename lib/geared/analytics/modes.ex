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
     - Cursor sends `is_background_agent` `true` in its session hooks for a
       background agent.
  3. No signal → interactive. Geared calls a session autonomous only on
     evidence.

  Geared reads the mode from the stored attributes, so it also works for
  rows that arrived before this rule existed.

  Limits, from real captures of Claude Code 2.1.332 and Codex 0.171.0:

  - `terminal.type` does not show the mode. `claude -p` sends the type of
    the terminal that started it.
  - Hook rows have no mode signal, except the Cursor background agent. A
    Cursor, OpenCode or Gemini CLI session is interactive unless a person
    signal, an OpenTelemetry marker or the Cursor flag says otherwise.
  - A person who types into an app that uses the Agent SDK, without human
    active time and without approvals by hand, shows as autonomous.
  - A prompt count is not a signal: a Codex terminal session can start an
    internal thread with its own prompt, and a script can send many prompts.
  """

  import Ecto.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.SessionFacts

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

  @doc """
  The mode of each session in `ids`, as a map. Every ID is in the map. The
  signals are facts of the session (`Geared.Activity.SessionFacts`).
  """
  def of(ids) do
    ids = ids |> Enum.reject(&is_nil/1) |> Enum.uniq()

    facts =
      from(f in SessionFacts,
        where: f.session_id in ^ids,
        group_by: f.session_id,
        select:
          {f.session_id,
           %{acted: fragment("bool_or(?)", f.acted), headless: fragment("bool_or(?)", f.headless)}}
      )
      |> Repo.all()
      |> Map.new()

    Map.new(ids, fn id ->
      f = Map.get(facts, id, %{})
      acted = f[:acted] || false

      {id,
       classify(%{
         headless: f[:headless] || false,
         hand_decisions: if(acted, do: 1, else: 0),
         human_seconds: 0
       })}
    end)
  end

  @doc """
  The sessions, the spend and the merged changes of each mode in the
  filters. `total` is the `total` of `Geared.Analytics.Overview.overview/1`,
  which counts the deliveries of each mode. A subagent thread is part of
  its main session.
  """
  def split(filters, total) do
    rows =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT interactive, count(*) AS sessions, coalesce(sum(cost), 0) AS spend FROM (
          SELECT root, bool_or(interactive) AS interactive, sum(cost) AS cost
          FROM rows GROUP BY root HAVING sum(events) > 0
        ) s GROUP BY interactive
        """
      )
      |> Map.new(&{if(&1.interactive, do: :interactive, else: :autonomous), &1})

    for mode <- [:interactive, :autonomous], into: %{} do
      r = rows[mode] || %{sessions: 0, spend: 0}

      {mode,
       %{
         sessions: r.sessions,
         spend: r.spend,
         deliveries:
           if(mode == :autonomous,
             do: total.autonomous_deliveries,
             else: total.deliveries - total.autonomous_deliveries
           )
       }}
    end
  end
end

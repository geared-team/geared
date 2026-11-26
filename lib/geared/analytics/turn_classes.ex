defmodule Geared.Analytics.TurnClasses do
  @moduledoc """
  One class for each human turn, from the features of the turn in
  `session_turns` (`Geared.Rollups`). The classes describe how people work
  with agents. They are not a score, and no study validates them yet.

  Geared classifies at read time, so a change of the rules classifies all
  history again without a new client or a rebuild. `version/0` names the
  rules. The first rule that matches gives the class:

  1. Agent-started (excluded): an agent started the prompt (`prompt_origin`
     `agent`, `cross_session` or `task`), or the turn before ended with a
     session cron, so the cron can have started this prompt.
  2. Housekeeping (neutral): a built-in slash command in `@housekeeping`,
     such as `compact` or `clear`.
  3. Plan (steering): the prompt is in plan mode, or the turn before left
     plan mode through `exit_plan_mode` or a plan approval by hand.
  4. Correction (steering): the turn before was interrupted or had a
     rejection by hand (also of a plan), and the prompt has own text that
     is no acknowledgement and not mostly a paste.
  5. Answer (steering): the turn before ended with a question, and the
     prompt has 1 to 99 characters of own text and is not mostly a paste.
  6. Failure report (relay-leaning): a stack trace that is mostly a paste,
     with less than 100 characters of own text. A paste without markers
     counts all its characters as own text, so its own length does not
     count.
  7. Continue (relay): a `continue` or `approve` acknowledgement with no
     paste, after a completed turn that did not end with a question. The
     permission mode must be known, because a short "yes" in plan mode is
     plan review.
  8. Retry (relay): a `retry` acknowledgement with no paste.
  9. Instruct (steering): 20 or more characters of own text, unless the
     whole prompt is a paste without markers.
  10. Unclassified (neutral): no rule matched.

  A feature that the rows do not have is nil, and nil matches no rule. So a
  turn from an older client, or with a missing flag, is Unclassified, never
  a wrong class. Echo (a paste of agent output) needs a similarity to the
  agent output, which the client does not compute yet, so version 1 has no
  Echo class: an echo of a stack trace is a Failure report.
  """

  alias Geared.Rollups
  alias Geared.Analytics.Privacy

  @version 1

  @order ~w(agent_started housekeeping plan correction answer failure_report continue retry instruct)

  @classes [
    {"plan", "Plan", "steering"},
    {"correction", "Correction", "steering"},
    {"answer", "Answer", "steering"},
    {"instruct", "Instruct", "steering"},
    {"continue", "Continue", "relay"},
    {"retry", "Retry", "relay"},
    {"failure_report", "Failure report", "relay"},
    {"housekeeping", "Housekeeping", "neutral"},
    {"unclassified", "Unclassified", "neutral"},
    {"agent_started", "Agent-started", "excluded"}
  ]

  @housekeeping ~w(compact clear context cost memory model config status resume rewind help exit)

  @features ~w(origin command_name command_source permission_mode own_length paste_ratio paste_estimated structure ack previous_status after_question after_rejection after_plan after_crons)

  @text ~w(1-19 20-99 100-499 500-1999 2000+)
  @long ~w(20-99 100-499 500-1999 2000+)
  @short ~w(1-19 20-99)
  @little ~w(0 1-19 20-99)
  @some ~w(none low)

  @doc "The version of the rules."
  def version, do: @version

  @doc "The classes as `{class, label, group}`, by group."
  def classes, do: @classes

  @doc "The class of one turn: a map with the feature columns of `session_turns`."
  def classify(turn) do
    Enum.find(@order, "unclassified", &rule?(&1, turn))
  end

  defp rule?("agent_started", t),
    do: t.origin in ~w(agent cross_session task) or t.after_crons == true

  defp rule?("housekeeping", t),
    do: t.command_source == "builtin" and t.command_name in @housekeeping

  defp rule?("plan", t), do: t.permission_mode == "plan" or t.after_plan == true

  defp rule?("correction", t) do
    (t.previous_status == "interrupted" or t.after_rejection == true) and t.ack == "none" and
      t.paste_ratio in @some and t.own_length in @text
  end

  defp rule?("answer", t),
    do: t.after_question == true and t.own_length in @short and t.paste_ratio in @some

  defp rule?("failure_report", t) do
    "stack_trace" in (t.structure || []) and t.paste_ratio == "high" and
      (t.paste_estimated == true or t.own_length in @little)
  end

  defp rule?("continue", t) do
    t.ack in ~w(continue approve) and t.paste_ratio == "none" and
      t.previous_status == "completed" and t.after_question == false and
      not is_nil(t.permission_mode)
  end

  defp rule?("retry", t), do: t.ack == "retry" and t.paste_ratio == "none"

  defp rule?("instruct", t) do
    t.own_length in @long and
      not (t.paste_estimated == true and t.paste_ratio == "high")
  end

  @doc """
  The class of each human turn of the interactive sessions in the filters,
  by session and start. Only the owner of a session may see its classes.
  """
  def turns(filters) do
    Rollups.all(
      "session_turns",
      filters,
      """
      SELECT session_id, started_at, #{Enum.join(@features, ", ")} FROM rows
      WHERE interactive AND started_at >= $1 AND started_at < $2
      ORDER BY session_id, started_at
      """
    )
    |> Enum.map(&%{session_id: &1.session_id, started_at: &1.started_at, class: classify(&1)})
  end

  @doc """
  The class mix of each team: the human turns of its interactive sessions
  in the filters, and the prompts that an agent started inside them.

  `withheld` is nil when the team has enough people and turns
  (`Geared.Analytics.Privacy.withheld/2`). Else it is `:people` or
  `:turns`, and the team has no counts. The list is in team order, never
  in the order of a class.
  """
  def mix(filters) do
    features = Enum.join(@features, ", ")

    rows =
      Rollups.all(
        "session_turns",
        filters,
        """
        , x AS MATERIALIZED (
          SELECT * FROM rows WHERE interactive AND started_at >= $1 AND started_at < $2
        )
        SELECT team, #{features}, GROUPING(origin) = 1 AS whole, count(*) AS turns,
          sum(agent_prompts) AS agent_prompts, count(DISTINCT lower(person)) AS people
        FROM x GROUP BY GROUPING SETS ((team, #{features}), (team))
        """
      )

    {teams, tuples} = Enum.split_with(rows, & &1.whole)
    tuples = Enum.group_by(tuples, & &1.team)

    teams
    |> Enum.sort_by(&{is_nil(&1.team), &1.team})
    |> Enum.map(fn t ->
      withheld = Privacy.withheld(t.people, t.turns)

      %{
        team: t.team,
        withheld: withheld,
        turns: if(is_nil(withheld), do: t.turns),
        agent_prompts: if(is_nil(withheld), do: t.agent_prompts),
        classes:
          if is_nil(withheld) do
            counts =
              tuples
              |> Map.get(t.team, [])
              |> Enum.group_by(&classify/1, & &1.turns)
              |> Map.new(fn {class, ns} -> {class, Enum.sum(ns)} end)

            Map.new(@classes, fn {class, _, _} -> {class, Map.get(counts, class, 0)} end)
          end
      }
    end)
  end
end

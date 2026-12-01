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
     session cron, so the cron can have started this prompt. The rollup
     computes this fact once as the column `agent_started`, and the human
     time reads the same column (`Geared.Analytics.Timing`): the wait
     before such a prompt is not human time.
  2. Housekeeping (neutral): a built-in slash command in `@housekeeping`,
     such as `compact` or `clear`.
  3. Plan (steering): the prompt is in plan mode, or the turn before left
     plan mode through `exit_plan_mode` or a plan approval by hand.
  4. Correction (steering): the turn before was interrupted or had a
     rejection by hand (also of a plan), and the prompt has own text that
     is no acknowledgement and not mostly a paste.
  5. Answer (steering): the turn before ended with a question, and the
     prompt has 1 to 99 characters of own text and is not mostly a paste.
  6. Error paste (relay-leaning, id `failure_report`): a stack trace in a
     marked paste that is most of the prompt, with less than 100
     characters of own text.
  7. Continue (relay): a `continue` or `approve` acknowledgement with no
     paste, after a completed turn that did not end with a question. The
     permission mode must be known, because a short "yes" in plan mode is
     plan review.
  8. Retry (relay): a `retry` acknowledgement with no paste.
  9. Instruct (steering): 20 or more characters of own text.
  10. Unclassified (neutral): no rule matched.

  A feature that the rows do not have is nil, and nil matches no rule. So a
  turn from an older client, or with a missing flag, is Unclassified, never
  a wrong class. An estimated paste (`paste_estimated`: a prompt of 10
  lines or more without paste markers) is also unknown: the own length is
  then the whole prompt, and the paste ratio is a guess. So such a prompt
  is never an Error paste or an Instruct. Echo (a paste of agent output) needs a similarity to the
  agent output, which the client does not compute yet, so version 1 has no
  Echo class: an echo of a stack trace is an Error paste.

  Version 2 adds the opt-in labels of `Geared.Analytics.TurnLabels`: a
  person can label their own turns, and each label keeps the version of
  the rules. The report planned Echo for version 2, but the client still
  sends no similarity to the agent output, so version 2 has the same rule
  table as version 1. `classify/2` keeps the rules of each version, so a
  later version can change a rule and version 1 gives the same classes as
  before.
  """

  alias Geared.Rollups

  @version 2

  @order ~w(agent_started housekeeping plan correction answer failure_report continue retry instruct)

  # The rules of each version, in order. A later version that changes a
  # rule gives it a new name here and a new clause of `rule?/2`.
  @rules %{1 => @order, 2 => @order}

  @classes [
    {"plan", "Plan", "steering"},
    {"correction", "Correction", "steering"},
    {"answer", "Answer", "steering"},
    {"instruct", "Instruction", "steering"},
    {"continue", "Continue", "relay"},
    {"retry", "Retry", "relay"},
    {"failure_report", "Error paste", "relay"},
    {"housekeeping", "Session command", "neutral"},
    {"unclassified", "Unclassified", "neutral"},
    {"agent_started", "Started by an agent", "excluded"}
  ]

  # The plain name of each group, for every page that shows one: the
  # prompts that give the agent direction, the prompts that only say
  # continue, retry or paste an error, the other prompts, and the prompts
  # that an agent started.
  @groups %{
    "steering" => "Giving direction",
    "relay" => "Continue or retry",
    "neutral" => "Other",
    "excluded" => "Started by an agent"
  }

  @housekeeping ~w(compact clear context cost memory model config status resume rewind help exit)

  @features ~w(agent_started origin command_name command_source permission_mode own_length paste_ratio paste_estimated structure ack previous_status after_question after_rejection after_plan after_crons)

  @text ~w(1-19 20-99 100-499 500-1999 2000+)
  @long ~w(20-99 100-499 500-1999 2000+)
  @short ~w(1-19 20-99)
  @little ~w(0 1-19 20-99)
  @some ~w(none low)

  @doc "The current version of the rules."
  def version, do: @version

  @doc "All versions that `classify/2` knows."
  def versions, do: @rules |> Map.keys() |> Enum.sort()

  @doc "The classes as `{class, label, group}`, by group."
  def classes, do: @classes

  @doc "The plain name of a group (`steering`, `relay`, `neutral` or `excluded`)."
  def group_label(group), do: Map.fetch!(@groups, group)

  @doc "The group of a class: steering, relay, neutral or excluded."
  def group(class), do: Enum.find_value(@classes, fn {c, _, g} -> c == class && g end)

  @doc "The feature columns of `session_turns` that the rules read."
  def features, do: Enum.map(@features, &String.to_atom/1)

  @doc """
  The class of one turn by the rules of `version` (the current version by
  default): a map with the feature columns of `session_turns`.
  """
  def classify(turn, version \\ @version) do
    @rules |> Map.fetch!(version) |> Enum.find("unclassified", &rule?(&1, turn))
  end

  defp rule?("agent_started", t), do: t.agent_started == true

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
      t.paste_estimated == false and t.own_length in @little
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
  The minimum number of human turns for a share of interaction classes.
  Below it, a share is low confidence.
  """
  def min_turns, do: Application.get_env(:geared, :min_turns, 50)

  @doc """
  The class mix of each team: the human turns of its interactive sessions
  in the filters, and the prompts that an agent started inside them.

  Each team has its counts for any number of turns. The page marks a team
  with fewer than `min_turns/0` turns as low confidence. The list is in
  team order, never in the order of a class.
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
          sum(agent_prompts) AS agent_prompts
        FROM x GROUP BY GROUPING SETS ((team, #{features}), (team))
        """
      )

    {teams, tuples} = Enum.split_with(rows, & &1.whole)
    tuples = Enum.group_by(tuples, & &1.team)

    teams
    |> Enum.sort_by(&{is_nil(&1.team), &1.team})
    |> Enum.map(fn t ->
      counts =
        tuples
        |> Map.get(t.team, [])
        |> Enum.group_by(&classify/1, & &1.turns)
        |> Map.new(fn {class, ns} -> {class, Enum.sum(ns)} end)

      %{
        team: t.team,
        turns: t.turns,
        agent_prompts: t.agent_prompts,
        classes: Map.new(@classes, fn {class, _, _} -> {class, Map.get(counts, class, 0)} end)
      }
    end)
  end
end

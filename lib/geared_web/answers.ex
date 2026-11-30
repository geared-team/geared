defmodule GearedWeb.Answers do
  @moduledoc """
  Turns the overview numbers into one sentence each. A number that Geared
  cannot know gets a sentence that says why and what to do, never a zero.

  Each answer is a map: `metric` (its entry in `GearedWeb.Metrics`),
  `value` (the big number), `sentence`, `change` (of
  `GearedWeb.Metrics.change/4`, or nil), `low_confidence` (`{count, unit}`
  of `GearedWeb.Metrics.low_confidence/2`, or nil) and `caveat` (or nil).
  A Leverage answer with a ratio also has `size`: the median size of a
  delivery, its change and a `warning` when Leverage rose only because the
  changes became smaller.

  A change is within noise when either period has a low confidence base,
  or when its bootstrap interval (`intervals` of the context) includes 0.
  """

  import GearedWeb.Format
  alias GearedWeb.Metrics

  @doc """
  `context` has `github` (`:no_token`, `:no_links` or `:ok`), `coverage`
  (`%{otel_sessions: n, with_hook: n}`) and, when known, `baseline`: the
  agent and human numbers of `Geared.Analytics.Outcomes.baseline/1`, and
  `intervals`: the intervals of `Geared.Analytics.intervals/2`. `previous`
  is nil when the data does not cover the whole previous period.
  """
  def answers(now, previous, context) do
    caveat = coverage_caveat(context.coverage)
    change = &change(&1, now, previous, Map.get(context, :intervals, %{}))

    %{
      ratio:
        ratio(now, previous, context)
        |> finish(:leverage, now, change)
        |> Map.put_new(:caveat, caveat),
      friction:
        now |> friction() |> finish(:cost_per_change, now, change) |> Map.put_new(:caveat, caveat),
      slip:
        now
        |> slip()
        |> finish(:escape_rate, now, change)
        |> with_baseline(Map.get(context, :baseline))
    }
  end

  @names [ratio: "Leverage", friction: "Cost", slip: "Slip"]

  @doc """
  The overall answer of the home page in one sentence, from the values and
  the change verdicts of the three answers. `before` names the previous
  period, for example "the 30 days before". The tone is:

  - `:better`: at least one number is better and none is worse.
  - `:worse`: at least one number is worse and none is better.
  - `:mixed`: one number is better and another is worse.
  - `:noise`: every change is within noise.
  - `:none`: no number has a change.
  """
  def overall(answers, before) do
    parts = for {key, name} <- @names, do: {name, answers[key]}
    verdicts = for {_, %{change: %{verdict: v}}} <- parts, do: v

    tone =
      cond do
        verdicts == [] -> :none
        :better in verdicts and :worse in verdicts -> :mixed
        :better in verdicts -> :better
        :worse in verdicts -> :worse
        true -> :noise
      end

    %{tone: tone, text: "#{lead(tone, before)}: #{join(Enum.map(parts, &part/1))}."}
  end

  defp lead(:better, before), do: "Yes, more than in #{before}"
  defp lead(:worse, before), do: "Less than in #{before}"
  defp lead(:mixed, before), do: "Mixed against #{before}"
  defp lead(:noise, before), do: "About as much as in #{before}"
  defp lead(:none, _before), do: "No change to compare yet"

  defp part({name, %{value: "–"}}), do: "#{name} has no value"
  defp part({name, %{change: nil, value: value}}), do: "#{name} is #{value}"

  defp part({name, %{change: change, value: value}}),
    do: "#{name} is #{Metrics.verdict_word(change.verdict)} at #{value}"

  defp join([a, b, c]), do: "#{a}, #{b} and #{c}"

  @fields %{leverage: :ratio, cost_per_change: :spend_per_delivery, escape_rate: :escape}

  # The metric, its change and its low confidence label. An answer without
  # a value ("–") has neither.
  defp finish(%{value: "–"} = answer, metric, _now, _change),
    do: Map.merge(answer, %{metric: metric, change: nil, low_confidence: nil})

  # A count in place of the ratio, such as "8 delivered", has no label.
  defp finish(answer, metric, now, change) do
    Map.merge(answer, %{
      metric: metric,
      change: change.(metric),
      low_confidence: Map.get(now, @fields[metric]) && Metrics.low_confidence(metric, now)
    })
  end

  defp change(_metric, _now, nil, _intervals), do: nil

  defp change(metric, now, previous, intervals) do
    field = @fields[metric]

    Metrics.change(metric, Map.get(now, field), Map.get(previous, field),
      interval: intervals[metric],
      noise: Metrics.few?(metric, now) or Metrics.few?(metric, previous)
    )
  end

  # Compares the revert shares of agent and human pull requests, when both
  # are known. It says what happened and never why.
  defp with_baseline(answer, %{agent: %{reverted: agent}, human: %{reverted: human}})
       when is_number(agent) and is_number(human) do
    comparison =
      "Agent changes were reverted #{percent(agent)} of the time, human changes #{percent(human)}."

    %{answer | sentence: answer.sentence <> " " <> comparison}
  end

  defp with_baseline(answer, _baseline), do: answer

  defp ratio(_now, _previous, %{github: :no_token}) do
    answer("–", "Set GEARED_GITHUB_TOKEN, so Geared can see which agent pull requests merged.")
  end

  defp ratio(%{deliveries: 0}, _previous, %{github: :no_links}) do
    answer(
      "–",
      "No agent pull request is linked yet. Install the hook from the setup page on each machine."
    )
  end

  defp ratio(%{deliveries: 0}, _previous, _context) do
    answer(
      "–",
      "No agent change was merged or pushed to a default branch in this period."
    )
  end

  defp ratio(%{deliveries: n, autonomous_deliveries: n} = now, _previous, _context) do
    answer(
      "#{n} delivered",
      "#{changes(n)} delivered, all from autonomous sessions, so there is no Leverage. An autonomous session has no person in it.#{direct(now)}#{production(now)}"
    )
  end

  defp ratio(%{ratio: nil} = now, _previous, _context) do
    interactive = now.deliveries - now.autonomous_deliveries

    answer(
      "#{interactive} delivered",
      "#{changes(interactive)} delivered, but no interactive session had a human prompt, so there is no human time and no Leverage.#{autonomous(now)}#{direct(now)}#{production(now)}"
    )
  end

  defp ratio(now, previous, _context) do
    %{
      value: Metrics.format(:leverage, now.ratio),
      sentence:
        "#{changes(now.deliveries - now.autonomous_deliveries)} delivered for #{hours(now.human_hours)} of human attention: #{deliveries_per_hour(now.ratio)} per hour.#{autonomous(now)}#{direct(now)}#{production(now)}",
      size: size(now, previous)
    }
  end

  # The median size of a delivery next to Leverage, or nil without merged
  # pull requests with line counts. The change is neutral, because a
  # smaller change is not good or bad. `warning` is a sentence when
  # Leverage rose and the median size fell by 25% or more from the previous
  # period, because people can raise Leverage when they split their changes.
  # Both medians need the sample of `Geared.Analytics.People.min_sample/0`.
  defp size(%{median_size: nil}, _previous), do: nil

  defp size(now, previous) do
    before = previous && previous.median_size
    {min, _hours} = Geared.Analytics.People.min_sample()

    %{
      value: Metrics.format(:median_size, now.median_size),
      sample:
        if(now.sized == 1, do: "1 merged pull request", else: "#{now.sized} merged pull requests"),
      change: Metrics.change(:median_size, now.median_size, before),
      low_confidence: Metrics.low_confidence(:median_size, now),
      warning:
        if previous && previous.ratio && now.ratio > previous.ratio && before &&
             before > 0 && now.median_size <= before * 0.75 && now.sized >= min &&
             previous.sized >= min do
          "The median size fell by #{round((1 - now.median_size / before) * 100)}%, so part of the rise in Leverage can come from smaller changes."
        end
    }
  end

  defp autonomous(%{autonomous_deliveries: 0}), do: ""

  defp autonomous(%{autonomous_deliveries: n}),
    do: " Autonomous sessions delivered #{changes(n)} more. Leverage does not count them."

  defp direct(%{direct: 1}),
    do: " 1 delivery reached the default branch without a pull request."

  defp direct(%{direct: n}) when n > 0,
    do: " #{n} deliveries reached the default branch without a pull request."

  defp direct(_now), do: ""

  # Only repositories that report deployments to GitHub can show what
  # reached production, so the sentence names them.
  defp production(%{production: %{repos: [], deliveries: 0}}),
    do:
      " No repository of these changes reports production deployments to GitHub, so Geared cannot see which changes reached production."

  defp production(%{production: p}) do
    others =
      case length(p.repos_without) do
        0 -> ""
        1 -> " 1 other repository has no deployment data."
        n -> " #{n} other repositories have no deployment data."
      end

    " #{p.reached} of #{p.deliveries} changes in #{repos(p.repos)} reached production.#{others}"
  end

  defp production(_now), do: ""

  defp repos([repo]), do: repo
  defp repos(list) when length(list) <= 3, do: Enum.join(list, ", ")
  defp repos(list), do: "#{length(list)} repositories with deployment data"

  defp friction(%{spend: spend}) when spend == 0 do
    answer(
      "–",
      "No priced model requests in this period. A model without a list price has no cost."
    )
  end

  # A cost per change with no delivery is undefined, so the value is "–" and
  # the sentence keeps the total spend.
  defp friction(%{deliveries: 0} = now) do
    answer(
      "–",
      "Agents spent #{usd(now.spend)} and delivered no agent change, so there is no cost per change."
    )
  end

  defp friction(now) do
    idle =
      if now.idle_share,
        do:
          " #{percent(now.idle_share)} of the spend was in sessions without a commit, research and operations included.",
        else: ""

    %{
      value: Metrics.format(:cost_per_change, now.spend_per_delivery),
      sentence:
        "Agents spent #{usd(now.spend)} for #{changes(now.deliveries)}: #{usd(now.spend_per_delivery)} per change.#{idle}#{production(now)}"
    }
  end

  defp slip(%{survival: nil, rework: nil, rejected: nil} = now)
       when not is_map_key(now, :escape) or now.escape == nil do
    %{
      value: "–",
      sentence: "No agent pull request merged or closed in this period.",
      caveat: nil
    }
  end

  defp slip(now) do
    escape = Map.get(now, :escape)

    parts =
      [
        escape &&
          "#{percent(escape)} of the deliveries escaped: #{escape_rule(now[:escape_rules])}",
        now.survival &&
          "#{percent(now.survival)} of the merged agent code is still in the default branch",
        now.rework &&
          "#{percent(now.rework)} of the pull requests needed more commits after they opened",
        now.rejected && "#{percent(now.rejected)} were closed without a merge"
      ]
      |> Enum.reject(&(&1 in [nil, false]))

    %{
      value: Metrics.format(:escape_rate, escape),
      sentence: Enum.join(parts, ". ") <> ".",
      caveat:
        cond do
          escape == nil ->
            "No change was delivered in this period, so there is no escape rate."

          now.survival == nil ->
            "Code survival appears after the next GitHub sync of a merged pull request."

          true ->
            nil
        end
    }
  end

  defp escape_rule(%{production: p, merge: 0}) when p > 0,
    do: "reverted after they reached production, or in a failed or rolled back deployment"

  defp escape_rule(%{production: p, merge: m}) when p > 0,
    do:
      "for the #{p} in repositories with production deployments, reverted after production or in a failed or rolled back deployment. For the other #{m}, reverted or failed the checks on the merge commit"

  defp escape_rule(_rules), do: "reverted, or failed the checks on the merge commit"

  defp answer(value, sentence), do: %{value: value, sentence: sentence}

  # A hook that is missing on some machines hides deliveries, so Leverage reads
  # low and Cost reads high.
  defp coverage_caveat(%{otel_sessions: n, with_hook: h}) when n > 0 and h < n,
    do:
      "Only #{h} of #{n} Claude Code sessions with a commit sent it through the hook, so deliveries are undercounted."

  defp coverage_caveat(_coverage), do: nil

  defp changes(1), do: "1 change"
  defp changes(n), do: "#{n} changes"

  defp percent(share), do: "#{round(share * 100)}%"

  defp hours(h) when h < 1, do: "#{round(h * 60)} min"
  defp hours(h), do: "#{:erlang.float_to_binary(h * 1.0, decimals: 1)} h"
end

defmodule GearedWeb.Answers do
  @moduledoc """
  Turns the overview numbers into one sentence each. A number that Geared
  cannot know gets a sentence that says why and what to do, never a zero.

  Each answer is a map: `value` (the big number), `sentence`, `delta`
  (`{text, tone}` or nil) and `caveat` (or nil). The Cost answer also has
  `seats`: `:no_price` when no agent has a seat price, or `{:full, text}`,
  the cost per change with the seat cost (`Geared.Analytics.SeatCost`).
  The value and the delta stay usage only. A Leverage answer with a
  ratio also has `size`: the median size of a delivery, its change and a
  `warning` when Leverage rose only because the changes became smaller.
  """

  import GearedWeb.Format

  @doc """
  `context` has `github` (`:no_token`, `:no_links` or `:ok`), `coverage`
  (`%{otel_sessions: n, with_hook: n}`) and, when known, `baseline`: the
  agent and human numbers of `Geared.Analytics.Outcomes.baseline/1`, and
  `seat_cost`: the seat cost of the period, or nil without a seat price.
  `previous` is nil when the data does not cover the whole previous period.
  """
  def answers(now, previous, context) do
    caveat = coverage_caveat(context.coverage)

    %{
      ratio: ratio(now, previous, context) |> Map.put_new(:caveat, caveat),
      friction:
        friction(now, previous)
        |> with_seats(now, Map.get(context, :seat_cost))
        |> Map.put_new(:caveat, caveat),
      slip: now |> slip(previous) |> with_baseline(Map.get(context, :baseline))
    }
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
      value: "#{number(now.ratio)} / h",
      sentence:
        "#{changes(now.deliveries - now.autonomous_deliveries)} delivered for #{hours(now.human_hours)} of human attention: #{number(now.ratio)} per hour.#{autonomous(now)}#{direct(now)}#{production(now)}",
      delta: delta(now.ratio, previous && previous.ratio, :up),
      size: size(now, previous)
    }
  end

  # The median size of a delivery next to Leverage, or nil without merged
  # pull requests with line counts. The change has a neutral tone, because
  # a smaller change is not good or bad. `warning` is a sentence when
  # Leverage rose and the median size fell by 25% or more from the previous
  # period, because people can raise Leverage when they split their changes.
  # Both medians need the sample of `Geared.Analytics.People.min_sample/0`.
  defp size(%{median_size: nil}, _previous), do: nil

  defp size(now, previous) do
    before = previous && previous.median_size
    {min, _hours} = Geared.Analytics.People.min_sample()

    %{
      value: lines(now.median_size),
      sample:
        if(now.sized == 1, do: "1 merged pull request", else: "#{now.sized} merged pull requests"),
      delta: with({text, _tone} <- delta(now.median_size, before, :up), do: {text, :neutral}),
      warning:
        if previous && previous.ratio && now.ratio > previous.ratio && before &&
             before > 0 && now.median_size <= before * 0.75 && now.sized >= min &&
             previous.sized >= min do
          "The median size fell by #{round((1 - now.median_size / before) * 100)}%, so part of the rise in Leverage can come from smaller changes."
        end
    }
  end

  defp lines(n) when round(n) == 1, do: "1 line"
  defp lines(n), do: "#{round(n)} lines"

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

  defp friction(%{spend: spend}, _previous) when spend == 0 do
    answer(
      "–",
      "No priced model requests in this period. A model without a list price has no cost."
    )
  end

  defp friction(%{deliveries: 0} = now, _previous) do
    answer(usd(now.spend), "Agents spent #{usd(now.spend)} and delivered no agent change.")
  end

  defp friction(now, previous) do
    idle =
      if now.idle_share,
        do:
          " #{percent(now.idle_share)} of the spend was in sessions without a commit, research and operations included.",
        else: ""

    %{
      value: usd(now.spend_per_delivery),
      sentence:
        "Agents spent #{usd(now.spend)} for #{changes(now.deliveries)}: #{usd(now.spend_per_delivery)} per change.#{idle}#{production(now)}",
      delta: delta(now.spend_per_delivery, previous && previous.spend_per_delivery, :down)
    }
  end

  defp with_seats(answer, _now, nil), do: Map.put(answer, :seats, :no_price)

  defp with_seats(answer, %{deliveries: 0}, seats),
    do: %{answer | sentence: answer.sentence <> " Seats cost #{usd(seats)} in this period."}

  defp with_seats(answer, now, seats) do
    full = now.spend + seats

    share =
      if full > 0, do: " Seats are #{percent(seats / full)} of the full cost.", else: ""

    Map.merge(answer, %{
      sentence:
        answer.sentence <>
          " Seats cost #{usd(seats)} in this period. With seats, the full cost is #{usd(full / now.deliveries)} per change." <>
          share,
      seats: {:full, usd(full / now.deliveries)}
    })
  end

  defp slip(%{survival: nil, rework: nil, rejected: nil} = now, _previous)
       when not is_map_key(now, :escape) or now.escape == nil do
    %{
      value: "–",
      sentence: "No agent pull request merged or closed in this period.",
      delta: nil,
      caveat: nil
    }
  end

  defp slip(now, previous) do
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
      value: percent(escape),
      sentence: Enum.join(parts, ". ") <> ".",
      delta: escape && delta(escape, previous && Map.get(previous, :escape), :down),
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

  defp answer(value, sentence), do: %{value: value, sentence: sentence, delta: nil}

  # A hook that is missing on some machines hides deliveries, so Leverage reads
  # low and Cost reads high.
  defp coverage_caveat(%{otel_sessions: n, with_hook: h}) when n > 0 and h < n,
    do:
      "Only #{h} of #{n} Claude Code sessions with a commit sent it through the hook, so deliveries are undercounted."

  defp coverage_caveat(_coverage), do: nil

  @doc """
  The change from the previous period as `{text, tone}`, or nil without a
  previous value. `better` (`:up` or `:down`) says whether a rise is good.
  """
  def delta(_now, nil, _better), do: nil
  def delta(nil, _before, _better), do: nil
  def delta(_now, before, _better) when before == 0, do: nil

  def delta(now, before, better) do
    change = (now - before) / before
    arrow = if change >= 0, do: "↑ ", else: "↓ "

    tone =
      cond do
        abs(change) < 0.005 -> :neutral
        change > 0 == (better == :up) -> :good
        true -> :bad
      end

    {arrow <> "#{abs(round(change * 100))}%", tone}
  end

  defp changes(1), do: "1 change"
  defp changes(n), do: "#{n} changes"

  defp percent(nil), do: "–"
  defp percent(share), do: "#{round(share * 100)}%"

  defp number(n) when n >= 10, do: "#{round(n)}"
  defp number(n), do: :erlang.float_to_binary(n * 1.0, decimals: 1)

  defp hours(h) when h < 1, do: "#{round(h * 60)} min"
  defp hours(h), do: "#{:erlang.float_to_binary(h * 1.0, decimals: 1)} h"
end

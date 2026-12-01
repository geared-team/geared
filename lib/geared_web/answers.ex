defmodule GearedWeb.Answers do
  @moduledoc """
  Turns the overview numbers into one sentence each. A number that Geared
  cannot know gets a sentence that says why and what to do, never a zero.

  Each answer is a map: `metric` (its entry in `GearedWeb.Metrics`),
  `value` (the big number), `change` (of `GearedWeb.Metrics.change/4`, or
  nil) and `low_confidence` (`{count, unit}` of
  `GearedWeb.Metrics.low_confidence/2`, or nil). The answer of the changes
  per human hour also has a `sentence` that says the value or why there is
  none and what to do, and a `caveat` (or nil). With a ratio, it also has
  `size`: the median size of a delivery, its change and a `warning` when
  the ratio rose only because the changes became smaller.

  A change is within noise when either period has a low confidence base,
  or when its bootstrap interval (`intervals` of the context) includes 0.
  """

  import GearedWeb.Format
  alias GearedWeb.{DateRange, Metrics, PageAnswer}

  @doc """
  `context` has `github` (`:no_token`, `:no_links` or `:ok`), `coverage`
  (`%{otel_sessions: n, with_hook: n}`) and, when known, `intervals`: the
  intervals of `Geared.Analytics.intervals/2`. `previous`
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
      friction: now |> friction() |> finish(:cost_per_change, now, change),
      slip:
        %{value: Metrics.format(:escape_rate, Map.get(now, :escape))}
        |> finish(:escape_rate, now, change)
    }
  end

  # The plain name of each ratio and the words of a better and a worse
  # change, for the overall answer.
  @moves [
    ratio:
      {"changes per human hour", "more changes per human hour", "fewer changes per human hour"},
    friction: {"cost per change", "a lower cost per change", "a higher cost per change"},
    slip:
      {"reverted or failed share", "a smaller share of reverted or failed changes",
       "a larger share of reverted or failed changes"}
  ]

  @doc """
  The overall answer of the home page, from `total`, the overview total of
  the window, and the three answers of `answers/3`. It leads with the
  three totals, Delivered, Spend and Human time, then gives the cost of
  each change. Without a delivery, it names the next step: the sentence of
  the answer of the changes per human hour, such as "Set
  GEARED_GITHUB_TOKEN". Then it says
  which ratios changed against the period before. The tone, from the
  change verdicts of the three answers, is:

  - `:better`: at least one ratio is better and none is worse.
  - `:worse`: at least one ratio is worse and none is better.
  - `:mixed`: one ratio is better and another is worse.
  - `:noise`: every change is within noise.
  - `:none`: no ratio has a change.
  """
  def overall(total, answers) do
    verdicts = for {key, _} <- @moves, %{change: %{verdict: v}} <- [answers[key]], do: {key, v}
    tones = Enum.map(verdicts, &elem(&1, 1))

    tone =
      cond do
        tones == [] -> :none
        :better in tones and :worse in tones -> :mixed
        :better in tones -> :better
        :worse in tones -> :worse
        true -> :noise
      end

    text =
      [totals(total, answers), moves(verdicts)]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")

    %{tone: tone, text: text}
  end

  defp totals(%{deliveries: 0} = total, answers),
    do:
      "Agents used #{Metrics.format(:spend, total.spend)} and #{Metrics.format(:human_hours, total.human_hours)} of your people. #{answers.ratio.sentence}"

  defp totals(total, _answers) do
    cost =
      total.spend_per_delivery &&
        " That is #{Metrics.format(:cost_per_change, total.spend_per_delivery)} for each change."

    "Agents delivered #{changes(total.deliveries)} for #{Metrics.format(:spend, total.spend)} and #{Metrics.format(:human_hours, total.human_hours)} of your people.#{cost}"
  end

  @doc """
  The answer of the delivery page, from the overview total of the window,
  the total of the period before (or nil) and the context of `answers/3`.
  `lead` says the delivered changes, `change` is their change of
  `GearedWeb.Metrics.change/4` (or nil), and `rest` says how many were
  reverted or failed and how much code the merged pull requests kept (or
  nil). Without a delivery, `lead` says why and what to do.
  """
  def delivery(%{deliveries: 0} = now, previous, context),
    do: %{lead: ratio(now, previous, context).sentence, change: nil, rest: nil}

  def delivery(now, previous, _context) do
    change =
      previous &&
        Metrics.change(:deliveries, now.deliveries, previous.deliveries,
          noise: Metrics.few?(:deliveries, now) or Metrics.few?(:deliveries, previous)
        )

    kept =
      now.survival &&
        "#{Metrics.format(:code_kept, now.survival)} of the lines that #{pull_requests(now.survival_checked)} added are still in the main branch."

    rest =
      [
        "#{now.escaped} of #{now.deliveries} (#{Metrics.format(:escape_rate, now.escape)}) were reverted or failed.",
        kept
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")

    %{
      lead: "Agents delivered #{changes(now.deliveries)} to the main branch.",
      change: change,
      rest: rest
    }
  end

  defp pull_requests(1), do: "1 merged agent pull request"
  defp pull_requests(n), do: "#{n} merged agent pull requests"

  # The ratios with a change: what got better or worse, then the ratios
  # whose change is within noise.
  defp moves([]), do: nil

  defp moves(verdicts) do
    moved = for {key, v} <- verdicts, v in [:better, :worse], do: move(key, v)
    small = for {key, :noise} <- verdicts, do: "the " <> elem(@moves[key], 0)

    [
      moved != [] && "Compared with the period before: #{join(moved)}.",
      small != [] && "#{lead(moved, join(small))} moved too little to be sure."
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join(" ")
  end

  defp lead([], small), do: "Compared with the period before, " <> small
  defp lead(_moved, small), do: String.capitalize(small)

  defp move(key, :better), do: elem(@moves[key], 1)
  defp move(key, :worse), do: elem(@moves[key], 2)

  defp join([one]), do: one
  defp join(list), do: Enum.join(Enum.drop(list, -1), ", ") <> " and " <> List.last(list)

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
      "#{changes(n)} delivered, all from autonomous sessions, so there are no changes per human hour. An autonomous session has no person in it.#{direct(now)}#{production(now)}"
    )
  end

  defp ratio(%{ratio: nil} = now, _previous, _context) do
    interactive = now.deliveries - now.autonomous_deliveries

    answer(
      "#{interactive} delivered",
      "#{changes(interactive)} delivered, but no interactive session had a human prompt, so there is no human time and there are no changes per human hour.#{autonomous(now)}#{direct(now)}#{production(now)}"
    )
  end

  defp ratio(now, previous, _context) do
    %{
      value: Metrics.format(:leverage, now.ratio),
      sentence:
        "#{changes(now.deliveries - now.autonomous_deliveries)} delivered for #{hours(now.human_hours)} of human time: #{deliveries_per_hour(now.ratio)} per hour.#{autonomous(now)}#{direct(now)}#{production(now)}",
      size: size(now, previous)
    }
  end

  # The median size of a delivery next to the changes per human hour, or
  # nil without merged pull requests with line counts. The change is
  # neutral, because a smaller change is not good or bad. `warning` is a
  # sentence when the ratio rose and the median size fell by 25% or more
  # from the previous period, because people can raise the ratio when they
  # split their changes.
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
          "The median size fell by #{round((1 - now.median_size / before) * 100)}%, so part of the rise in changes per human hour can come from smaller changes."
        end
    }
  end

  defp autonomous(%{autonomous_deliveries: 0}), do: ""

  defp autonomous(%{autonomous_deliveries: n}),
    do:
      " Autonomous sessions delivered #{changes(n)} more. The changes per human hour do not count them."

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

  # A cost per change without spend or without a delivery is undefined, so
  # the value is "–".
  defp friction(%{spend: spend}) when spend == 0, do: %{value: "–"}
  defp friction(%{deliveries: 0}), do: %{value: "–"}
  defp friction(now), do: %{value: Metrics.format(:cost_per_change, now.spend_per_delivery)}

  defp answer(value, sentence), do: %{value: value, sentence: sentence}

  # A hook that is missing on some machines hides deliveries, so the
  # changes per human hour read low.
  defp coverage_caveat(%{otel_sessions: n, with_hook: h}) when n > 0 and h < n,
    do:
      "Only #{h} of #{n} Claude Code sessions with a commit sent it through the hook, so deliveries are undercounted."

  defp coverage_caveat(_coverage), do: nil

  defp changes(1), do: "1 change"
  defp changes(n), do: "#{n} changes"

  defp percent(share), do: "#{round(share * 100)}%"

  # The answers of the area pages (`GearedWeb.PageAnswer`). Each takes the
  # headline value of the window, the value of the previous window (nil
  # when the data does not cover it), the `range` of the page and its
  # `filters`.

  @doc "The answer of the spend page."
  def spend(now, before, range, filters) do
    "Spend was #{Metrics.format(:spend, now)} #{Metrics.short(:spend)} #{PageAnswer.window_words(range)}#{PageAnswer.change_part(:spend, now, before, filters)}."
  end

  @doc """
  The forecast part of the spend answer, from `Geared.Analytics.Burn.burn/2`:
  the forecast for the end of the month against the budget, or the spend
  of the month against the budget without a forecast. Nil without both.
  """
  def spend_forecast(%{forecast: %{end: forecast}} = burn) do
    month = Calendar.strftime(burn.today, "%B")

    budget =
      cond do
        is_nil(burn.budget) -> ". No budget is set"
        forecast <= burn.budget -> ", inside the budget of #{usd(burn.budget)}"
        true -> ", over the budget of #{usd(burn.budget)}"
      end

    "The forecast for #{month} is #{usd(forecast)}#{budget}."
  end

  def spend_forecast(%{budget: budget} = burn) when is_number(budget),
    do:
      "#{usd(burn.spent)} of the #{usd(budget)} budget is spent in #{Calendar.strftime(burn.today, "%B")}."

  def spend_forecast(_burn), do: nil

  @doc """
  The answer of the adoption page. `now` and `before` are the people with
  an active day (`Geared.Analytics.People.people/1`), `regular` is the
  count of people in the regular or daily stage
  (`Geared.Analytics.Stages`), and `agent_only` the people with sessions
  but no active day, who do not count as users.
  """
  def adoption(now, before, regular, agent_only, range, filters) do
    {_, min} = List.keyfind(Geared.Analytics.Stages.cuts(), "regular", 0)
    days = DateRange.trailing(range, "#{Geared.Analytics.Stages.window_days()} days")

    "#{people(now)} used the agents #{PageAnswer.window_words(range)}#{PageAnswer.change_part(:active_people, now, before, filters)}. #{people(regular)} used them on #{min} or more days in the #{days}." <>
      agent_only_part(agent_only)
  end

  defp agent_only_part(0), do: ""

  defp agent_only_part(n),
    do:
      " #{others(n)} had sessions, but no human prompt and no approval by hand, so they do not count."

  defp others(1), do: "1 other person"
  defp others(n), do: "#{Metrics.format(:active_people, n)} other people"

  defp people(1), do: "1 person"
  defp people(n), do: "#{Metrics.format(:active_people, n)} people"

  @doc "The answer of the attention page, from the human hours."
  def attention(now, before, range, filters) do
    "People spent #{Metrics.format(:human_hours, now)} with agents #{PageAnswer.window_words(range)}#{PageAnswer.change_part(:human_hours, now, before, filters)}."
  end

  @doc """
  The answer of the context page, from the cost of the repeated context
  and `total`, the cost of all token types.
  """
  def context(_now, _before, total, range, _filters) when total == 0,
    do: "No model request had a cost #{PageAnswer.window_words(range)}."

  def context(now, before, total, range, filters) do
    "#{Metrics.name(:context_cost)} cost #{Metrics.format(:context_cost, now)} #{PageAnswer.window_words(range)}#{PageAnswer.change_part(:context_cost, now, before, filters)}. That is #{percent(now / total)} of the cost of all tokens."
  end

  @doc """
  The answer of the permissions page. `removable` is the count of the
  approvals by hand that a suggested allow rule would remove, and
  `saved_seconds` their measured wait.
  """
  def permissions(now, before, removable, saved_seconds, range, filters) do
    prompts =
      if now == 1,
        do: "1 tool permission prompt",
        else: "#{Metrics.format(:approvals_by_hand, now)} tool permission prompts"

    "People approved #{prompts} by hand #{PageAnswer.window_words(range)}#{PageAnswer.change_part(:approvals_by_hand, now, before, filters)}." <>
      if(removable > 0,
        do:
          " The allow rules that Geared suggests below would remove #{removable} of them#{if saved_seconds > 0, do: " and #{GearedWeb.Format.duration(saved_seconds)} of measured waiting"}.",
        else: ""
      )
  end

  defp hours(h) when h < 1, do: "#{round(h * 60)} min"
  defp hours(h), do: "#{:erlang.float_to_binary(h * 1.0, decimals: 1)} h"
end

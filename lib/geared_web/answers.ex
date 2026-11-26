defmodule GearedWeb.Answers do
  @moduledoc """
  Turns the overview numbers into one sentence each. A number that Geared
  cannot know gets a sentence that says why and what to do, never a zero.

  Each answer is a map: `value` (the big number), `sentence`, `delta`
  (`{text, tone}` or nil) and `caveat` (or nil).
  """

  import GearedWeb.Format

  @doc """
  `context` has `github` (`:no_token`, `:no_links` or `:ok`), `coverage`
  (`%{otel_sessions: n, with_hook: n}`) and, when known, `baseline`: the
  agent and human numbers of `Geared.Analytics.Outcomes.baseline/1`.
  `previous` is nil when the data does not cover the whole previous period.
  """
  def answers(now, previous, context) do
    caveat = coverage_caveat(context.coverage)

    %{
      ratio: ratio(now, previous, context) |> Map.put_new(:caveat, caveat),
      friction: friction(now, previous) |> Map.put_new(:caveat, caveat),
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

  defp ratio(_now, _previous, %{github: :no_links}) do
    answer(
      "–",
      "No agent pull request is linked yet. Install the hook from the setup page on each machine."
    )
  end

  defp ratio(%{deliveries: 0}, _previous, _context) do
    answer("–", "No agent pull request merged in this period.")
  end

  defp ratio(%{deliveries: n, autonomous_deliveries: n}, _previous, _context) do
    answer(
      "#{n} merged",
      "#{changes(n)} merged, all from autonomous sessions, so there is no ratio. An autonomous session has no person in it."
    )
  end

  defp ratio(%{ratio: nil} = now, _previous, _context) do
    interactive = now.deliveries - now.autonomous_deliveries

    answer(
      "#{interactive} merged",
      "#{changes(interactive)} merged, but no human active time arrived, so there is no ratio. Claude Code sends it from interactive sessions. Codex does not send it.#{autonomous(now)}"
    )
  end

  defp ratio(now, previous, _context) do
    %{
      value: "#{number(now.ratio)} / h",
      sentence:
        "#{changes(now.deliveries - now.autonomous_deliveries)} merged for #{hours(now.human_hours)} of human attention: #{number(now.ratio)} per hour.#{autonomous(now)}",
      delta: delta(now.ratio, previous && previous.ratio, :up)
    }
  end

  defp autonomous(%{autonomous_deliveries: 0}), do: ""

  defp autonomous(%{autonomous_deliveries: n}),
    do: " Autonomous sessions merged #{changes(n)} more. The ratio does not count them."

  defp friction(%{spend: spend}, _previous) when spend == 0 do
    answer(
      "–",
      "No priced model requests in this period. A model without a list price has no cost."
    )
  end

  defp friction(%{deliveries: 0} = now, _previous) do
    answer(usd(now.spend), "Agents spent #{usd(now.spend)} and no agent pull request merged.")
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
        "Agents spent #{usd(now.spend)} for #{changes(now.deliveries)}: #{usd(now.spend_per_delivery)} per change.#{idle}",
      delta: delta(now.spend_per_delivery, previous && previous.spend_per_delivery, :down)
    }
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
    parts =
      [
        now.survival &&
          "#{percent(now.survival)} of the merged agent code is still in the default branch",
        now.rework &&
          "#{percent(now.rework)} of the pull requests needed more commits after they opened",
        now.rejected && "#{percent(now.rejected)} were closed without a merge",
        Map.get(now, :escape) &&
          "#{percent(now.escape)} escaped: reverted, or failed the checks on the merge commit"
      ]
      |> Enum.reject(&(&1 in [nil, false]))

    %{
      value: percent(now.survival || now.rework),
      sentence: Enum.join(parts, ". ") <> ".",
      delta:
        if(now.survival,
          do: delta(now.survival, previous && previous.survival, :up),
          else: delta(now.rework, previous && previous.rework, :down)
        ),
      caveat:
        if(now.survival == nil,
          do: "Code survival appears after the next GitHub sync of a merged pull request."
        )
    }
  end

  defp answer(value, sentence), do: %{value: value, sentence: sentence, delta: nil}

  # A hook that is missing on some machines hides deliveries, so Ratio reads
  # low and Friction reads high.
  defp coverage_caveat(%{otel_sessions: n, with_hook: h}) when n > 0 and h < n,
    do:
      "Only #{h} of #{n} Claude Code sessions with a commit sent it through the hook, so deliveries are undercounted."

  defp coverage_caveat(_coverage), do: nil

  # The change from the previous period. `better` says whether a rise is good.
  defp delta(_now, nil, _better), do: nil
  defp delta(nil, _before, _better), do: nil
  defp delta(_now, before, _better) when before == 0, do: nil

  defp delta(now, before, better) do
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

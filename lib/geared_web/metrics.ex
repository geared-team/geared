defmodule GearedWeb.Metrics do
  @moduledoc """
  The registry of the metrics: each metric has one definition, and every
  label, table header, change and digest line reads it. A metric has:

  - `name` and `base`: the label says both, for example "Human time: time
    people spent with agents, counted once when two sessions run at the
    same time". The name and the base use plain words, not jargon (rule 10
    of `docs/vision.md`). `short` is the base for a table header.
  - `format`: the one formatter of the value. A value that Geared cannot
    know, such as a ratio with a base of 0, is nil and shows "–".
  - `direction`: `:up` when a rise is better, `:down` when a fall is
    better, `:neutral` when a change is not good or bad.
  - `rate`: a rate changes in percentage points, other values in percent.
  - `count`: the base count of the value, the field of a row of
    `Geared.Analytics.Overview` that the low confidence rule reads.

  Approvals by hand have one source on every page:
  `Geared.Analytics.Permissions.approvals_by_hand/1`.
  """

  alias Geared.Analytics.People
  alias GearedWeb.Format

  @low_confidence Application.compile_env!(:geared, :low_confidence)

  @metrics %{
    approvals_by_hand: %{
      name: "Approvals by hand",
      base: "tool permission prompts that a person approved",
      short: "prompts approved by a person",
      unit: "approvals",
      format: &Format.int/1,
      direction: :neutral,
      rate: false,
      count: :approvals
    },
    deliveries: %{
      name: "Delivered",
      base: "pull requests and commits of the agents that reached the main branch",
      short: "agent changes on the main branch",
      unit: "deliveries",
      format: &Format.int/1,
      direction: :up,
      rate: false,
      count: :deliveries
    },
    interactive_deliveries: %{
      name: "Interactive deliveries",
      base: "deliveries of interactive sessions, the base of the changes per human hour",
      short: "interactive sessions",
      unit: "deliveries",
      format: &Format.int/1,
      direction: :up,
      rate: false,
      count: :interactive
    },
    leverage: %{
      name: "Changes per human hour",
      base: "changes from sessions with a person, for each hour of human time",
      short: "changes per hour of human time",
      unit: "deliveries per hour",
      format: &__MODULE__.per_hour/1,
      direction: :up,
      rate: false,
      count: :interactive
    },
    cost_per_change: %{
      name: "Cost per change",
      base: "all spend divided by the delivered changes, so work that did not ship counts too",
      short: "all spend per change",
      unit: "USD",
      format: &Format.usd/1,
      direction: :down,
      rate: false,
      count: :deliveries
    },
    cost_per_merged_pr: %{
      name: "Token cost per merged pull request (variant)",
      base:
        "the token spend of each session split evenly across its pull requests, as a mean over the merged pull requests. A variant of the token cost per delivered change: it leaves out direct pushes and the spend of sessions without a merged pull request",
      short: "variant: session spend per merged pull request",
      unit: "USD",
      format: &Format.usd/1,
      direction: :down,
      rate: false,
      count: :merged
    },
    escape_rate: %{
      name: "Reverted or failed share",
      base:
        "share of the delivered changes that were reverted, failed their checks, or failed or rolled back in production",
      short: "share of the changes",
      unit: "percent",
      format: &__MODULE__.percent/1,
      direction: :down,
      rate: true,
      count: :deliveries
    },
    escaped: %{
      name: "Reverted or failed",
      base:
        "delivered changes that were reverted, failed their checks, or failed or rolled back in production",
      short: "delivered changes",
      unit: "deliveries",
      format: &Format.int/1,
      direction: :down,
      rate: false,
      count: :deliveries
    },
    code_kept: %{
      name: "Code kept",
      base:
        "share of the lines that the merged agent pull requests added that are still in the main branch",
      short: "added lines still in the main branch",
      unit: "percent",
      format: &__MODULE__.percent/1,
      direction: :up,
      rate: true,
      count: :survival_checked
    },
    spend: %{
      name: "Spend",
      base: "what all model requests cost at API list price",
      short: "at API list price",
      unit: "USD",
      format: &Format.usd/1,
      direction: :neutral,
      rate: false,
      count: :requests
    },
    context_cost: %{
      name: "Context read again",
      base:
        "cost of the cache read tokens: the context that the model reads again on each request, at API list price",
      short: "cache read tokens",
      unit: "USD",
      format: &Format.usd/1,
      direction: :neutral,
      rate: false,
      count: :requests
    },
    active_people: %{
      name: "Active people",
      base: "people with at least one session in the period",
      short: "with a session",
      unit: "people",
      format: &Format.int/1,
      direction: :up,
      rate: false,
      count: :active
    },
    spend_per_person: %{
      name: "Spend per active person",
      base: "cost of all model requests divided by the active people",
      short: "per active person",
      unit: "USD",
      format: &Format.usd/1,
      direction: :neutral,
      rate: false,
      count: :requests
    },
    pull_requests: %{
      name: "Agent pull requests",
      base: "pull requests linked to an agent session in the period",
      short: "linked in the period",
      unit: "pull requests",
      format: &Format.int/1,
      direction: :neutral,
      rate: false,
      count: :pull_requests
    },
    agent_time: %{
      name: "Agent time",
      base: "time that the agents report as active",
      short: "reported by the agents",
      unit: "duration",
      format: &Format.duration/1,
      direction: :neutral,
      rate: false,
      count: :sessions
    },
    sessions: %{
      name: "Active sessions",
      base: "sessions with an event in the period",
      short: "with an event",
      unit: "sessions",
      format: &Format.int/1,
      direction: :neutral,
      rate: false,
      count: :sessions
    },
    commits: %{
      name: "Commits",
      base: "agent commits in the period",
      short: "agent commits",
      unit: "commits",
      format: &Format.int/1,
      direction: :up,
      rate: false,
      count: :commits
    },
    human_hours: %{
      name: "Human time",
      base: "time people spent with agents, counted once when two sessions run at the same time",
      short: "time people spent with agents",
      unit: "hours",
      format: &__MODULE__.hours/1,
      direction: :neutral,
      rate: false,
      count: :human_hours
    },
    tool_calls: %{
      name: "Tool calls",
      base: "tool results that the agents report",
      short: "tool results",
      unit: "calls",
      format: &Format.int/1,
      direction: :neutral,
      rate: false,
      count: :calls
    },
    tool_failure_rate: %{
      name: "Tool failure rate",
      base: "share of the tool calls that failed",
      short: "share of the calls",
      unit: "percent",
      format: &__MODULE__.percent_tenths/1,
      direction: :down,
      rate: true,
      count: :tool_calls
    },
    result_cost: %{
      name: "Result cost (estimate, API list price)",
      base:
        "the result tokens at the cache write price of the session model. Later reads and the tool definitions are not in the data, so it is a lower bound",
      short: "result tokens, lower bound",
      unit: "USD",
      format: &Format.usd/1,
      direction: :neutral,
      rate: false,
      count: :sized
    },
    skill_cost: %{
      name: "Skill cost (estimate, API list price)",
      base:
        "the skill text when the skill runs and in each later request of the session, plus the skill description in every request. The agent can shorten the context before, so it is an upper bound",
      short: "skill text and description, upper bound",
      unit: "USD",
      format: &Format.usd/1,
      direction: :neutral,
      rate: false,
      count: :runs
    },
    delivery_rate: %{
      name: "Delivery rate",
      base: "share of the sessions with a delivery",
      short: "sessions with a delivery",
      unit: "percent",
      format: &__MODULE__.percent/1,
      direction: :up,
      rate: true,
      count: :sessions
    },
    human_time_per_delivery: %{
      name: "Human time per delivery",
      base: "human hours of the sessions per delivered change",
      short: "human hours per delivery",
      unit: "hours",
      format: &__MODULE__.hours/1,
      direction: :down,
      rate: false,
      count: :deliveries
    },
    median_size: %{
      name: "Median size of a delivery",
      base:
        "lines added plus lines deleted, from the merged pull requests of interactive sessions",
      short: "lines of merged pull requests",
      unit: "lines",
      format: &__MODULE__.lines/1,
      direction: :neutral,
      rate: false,
      count: :sized
    }
  }

  @doc "The definition of `metric`."
  def get(metric), do: Map.fetch!(@metrics, metric)

  def name(metric), do: get(metric).name
  def short(metric), do: get(metric).short

  @doc "The label with the base, for example \"Spend: what all model requests cost at API list price\"."
  def label(metric), do: "#{name(metric)}: #{get(metric).base}"

  @doc "The value in the unit of `metric`. Nil, a value that Geared cannot know, is \"–\"."
  def format(_metric, nil), do: "–"
  def format(metric, value), do: get(metric).format.(value)

  @doc """
  The value of `metric` as a big number on a card. Money of $1,000 or more
  has whole dollars ("$8,784"), so the number stays short. Other values
  are the same as `format/2`.
  """
  def big(metric, value) when is_number(value) and value >= 1000,
    do: if(get(metric).unit == "USD", do: Format.usd_whole(value), else: format(metric, value))

  def big(metric, value), do: format(metric, value)

  def per_hour(v), do: "#{Format.deliveries_per_hour(v)} / h"
  def percent(share), do: "#{round(share * 100)}%"
  def percent_tenths(share), do: "#{:erlang.float_to_binary(share * 100.0, decimals: 1)}%"
  def hours(h) when h > 0 and h < 0.05, do: "<0.1 h"
  def hours(h), do: "#{:erlang.float_to_binary(h * 1.0, decimals: 1)} h"
  def lines(n) when round(n) == 1, do: "1 line"
  def lines(n), do: "#{round(n)} lines"

  @small %{leverage: :leverage, cost_per_change: :cost, escape_rate: :slip, median_size: :size}

  @doc """
  The low confidence label of `metric` in `row`, a row of
  `Geared.Analytics.Overview`, as `{count, unit}`, or nil when the base is
  large enough (`Geared.Analytics.People.small_sample/1`). Leverage names
  its changes, or its human hours when the changes are enough.
  """
  def low_confidence(metric, row) do
    key = @small[metric]
    if key && People.small_sample(row)[key], do: low_count(metric, row)
  end

  defp low_count(:leverage, row) do
    interactive = row.deliveries - row.autonomous_deliveries

    if interactive < @low_confidence[:events],
      do: {interactive, "changes"},
      else: {floor(row.human_hours), "human hours"}
  end

  defp low_count(:median_size, row), do: {row.sized, "pull requests"}
  defp low_count(_metric, row), do: {row.deliveries, "changes"}

  @doc """
  Whether the change of `metric` has too few base events in `row`: the
  value is low confidence, or the base count (`count`, when `row` has it)
  is below the threshold. A change from such a period is within noise.
  """
  def few?(metric, row) do
    count = Map.get(row, get(metric).count)
    low_confidence(metric, row) != nil or (is_number(count) and count < @low_confidence[:events])
  end

  @doc "Whether a base of `n` events is too small: the value gets the low confidence label."
  def low_confidence?(n), do: n < low_confidence_events()

  @doc "The base count under which a value is low confidence."
  def low_confidence_events, do: @low_confidence[:events]

  @doc "The text of the low confidence label: \"Low confidence: 1 delivery\"."
  def low_confidence_text(1, unit), do: "Low confidence: 1 #{singular(unit)}"
  def low_confidence_text(n, unit), do: "Low confidence: #{n} #{unit}"

  defp singular("turns"), do: "turn"
  defp singular("deliveries"), do: "delivery"
  defp singular("changes"), do: "change"
  defp singular("sessions"), do: "session"
  defp singular("human hours"), do: "human hour"
  defp singular("pull requests"), do: "pull request"
  defp singular("calls"), do: "call"

  @doc """
  The change of `metric` from `before` to `now`, as `%{text, verdict}`, or
  nil without both values. A rate changes in percentage points, other
  values in percent of `before`.

  The verdict is `:better` or `:worse` by the direction of the metric,
  `:neutral` for a neutral metric, and `:noise` when the change is not
  evidence:

  - `noise: true`: either period has a low confidence base.
  - `interval: {low, high}` includes 0, or `interval: nil`, no interval.
    Without the `interval` option, only the count gate applies.
  """
  def change(metric, now, before, opts \\ [])
  def change(_metric, now, before, _opts) when is_nil(now) or is_nil(before), do: nil

  def change(metric, now, before, opts) do
    %{direction: direction, rate: rate} = get(metric)

    text =
      cond do
        rate ->
          points = (now - before) * 100
          arrow(points) <> :erlang.float_to_binary(abs(points) * 1.0, decimals: 1) <> " pts"

        before == 0 ->
          nil

        true ->
          relative = (now - before) / before
          arrow(relative) <> "#{abs(round(relative * 100))}%"
      end

    text && %{text: text, verdict: verdict(direction, now, before, opts)}
  end

  defp arrow(change) when change >= 0, do: "↑ "
  defp arrow(_change), do: "↓ "

  defp verdict(:neutral, _now, _before, _opts), do: :neutral

  defp verdict(direction, now, before, opts) do
    cond do
      Keyword.get(opts, :noise, false) -> :noise
      noise_interval?(opts) -> :noise
      now == before -> :noise
      now > before == (direction == :up) -> :better
      true -> :worse
    end
  end

  defp noise_interval?(opts) do
    case Keyword.fetch(opts, :interval) do
      :error -> false
      {:ok, {low, high}} -> low <= 0 and high >= 0
      {:ok, nil} -> true
    end
  end

  @doc """
  The interval `{low, high}` of a difference of `metric`, in the unit of
  `change/4`: percentage points for a rate, else percent of the comparison
  value. For example \"−4.1 to +2.0 pts\".
  """
  def interval_text(metric, {low, high}) do
    if get(metric).rate,
      do: "#{signed(low * 100, 1)} to #{signed(high * 100, 1)} pts",
      else: "#{signed(low * 100, 0)}% to #{signed(high * 100, 0)}%"
  end

  defp signed(v, d) do
    r = Float.round(v * 1.0, d)
    text = if d == 0, do: "#{abs(trunc(r))}", else: :erlang.float_to_binary(abs(r), decimals: d)
    sign(r) <> text
  end

  defp sign(v) when v < 0, do: "−"
  defp sign(_v), do: "+"

  @doc "The word of a verdict: color is never the only signal."
  def verdict_word(:better), do: "better"
  def verdict_word(:worse), do: "worse"
  def verdict_word(:noise), do: "within noise"
  def verdict_word(:neutral), do: nil

  @doc """
  The change of `metric` from `before` to `now` in words, for the answer
  sentence of a page: "12% more than the 30 days before". `previous`
  names the previous window, for example "the 30 days before". Nil
  without both values, or when `before` is 0 and the change has no
  percent (`change/4`). A count says "fewer", an amount says "less".
  """
  def change_words(metric, now, before, previous) do
    case change(metric, now, before) do
      nil ->
        nil

      %{text: text} ->
        [_arrow, amount] = String.split(text, " ", parts: 2)

        cond do
          now == before or amount in ["0%", "0.0 pts"] -> "the same as #{previous}"
          now > before -> "#{amount} more than #{previous}"
          get(metric).unit in ~w(USD hours duration percent) -> "#{amount} less than #{previous}"
          true -> "#{amount} fewer than #{previous}"
        end
    end
  end

  @doc "The change as one line of text, for example \"↑ 12%, better\"."
  def change_text(%{text: text, verdict: verdict}),
    do: Enum.join(Enum.reject([text, verdict_word(verdict)], &is_nil/1), ", ")
end

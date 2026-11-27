defmodule GearedWeb.DateRange do
  @moduledoc """
  The time window of a page, from its URL.

  - `?range=30d` is a preset of the page: the last 30 days up to now. The
    window moves with the clock. `all` starts at the first data.
  - `?from=2026-10-01&to=2026-10-31` is a custom range of whole days in
    the dashboard time zone. The window starts at the local midnight of
    `from` and ends at the local midnight after `to`, or now when `to` is
    today. A future day becomes today, a reversed range is swapped, and a
    range longer than `max_days/1` keeps its last days.

  Elixir has no time zone database here, so Postgres converts the local
  days.
  """

  alias Geared.{Analytics, Repo}

  defstruct [:key, :from, :to, :today, :first, :since, :ends_at, :days, :max_days]

  @custom_max_days 180

  @doc """
  The window of `params` for a page with `presets` (`{key, label, days}`,
  `days` nil for all time) and the `default` preset key.

  All time starts at the first data, or at `:all_since` for a page that
  also reads data older than the raw rows, such as pull requests.
  """
  def parse(params, presets, default, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    first = Analytics.first_time()
    tz = Analytics.timezone()

    %{rows: [[today, first_day]]} =
      Repo.query!(
        "SELECT ($1::timestamptz AT TIME ZONE $3)::date, ($2::timestamptz AT TIME ZONE $3)::date",
        [now, first, tz]
      )

    base = %__MODULE__{today: today, first: first_day, max_days: max_days(presets)}

    case custom_days(params, today, base.max_days) do
      {from, to} ->
        %{rows: [[since, ends_at]]} =
          Repo.query!(
            "SELECT ($1::date::timestamp AT TIME ZONE $3), (($2::date + 1)::timestamp AT TIME ZONE $3)",
            [from, to, tz]
          )

        %{base | key: "custom", from: from, to: to, since: since, ends_at: ends_at}

      nil ->
        key = if List.keymember?(presets, params["range"], 0), do: params["range"], else: default
        {_, _, days} = List.keyfind(presets, key, 0)

        since =
          if days, do: nil, else: opts[:all_since] || first || DateTime.add(now, -30 * 86_400)

        from = if days, do: Date.add(today, 1 - days), else: first_day || today
        %{base | key: key, days: days, since: since, from: from, to: today}
    end
  end

  defp custom_days(%{"from" => from, "to" => to}, today, max_days)
       when is_binary(from) and is_binary(to) do
    with {:ok, a} <- Date.from_iso8601(from), {:ok, b} <- Date.from_iso8601(to) do
      [from, to] = Enum.sort([a, b], Date) |> Enum.map(&Enum.min([&1, today], Date))
      from = if max_days, do: Enum.max([from, Date.add(to, 1 - max_days)], Date), else: from
      {from, to}
    else
      _ -> nil
    end
  end

  defp custom_days(_params, _today, _max_days), do: nil

  # A page with an all-time preset already reads all the data.
  defp max_days(presets),
    do: if(Enum.any?(presets, &is_nil(elem(&1, 2))), do: nil, else: @custom_max_days)

  @doc "The `since` and `until` of the window at `now`, merged into `filters`."
  def filters(range, filters, now \\ DateTime.utc_now()) do
    {since, until} = bounds(range, now)
    Map.merge(filters, %{since: since, until: until})
  end

  defp bounds(%{key: "custom", since: since, ends_at: ends_at}, now),
    do: {since, Enum.min([ends_at, now], DateTime)}

  defp bounds(%{days: nil, since: since}, now), do: {since, now}
  defp bounds(%{days: days}, now), do: {DateTime.add(now, -days * 86_400), now}

  @doc "True when the window ends now: a preset, or a custom range up to today."
  def live?(%{key: "custom", to: to, today: today}), do: to == today
  def live?(_range), do: true

  @doc "The length of the window in days, for the choice of a chart bucket."
  def days(range, now \\ DateTime.utc_now()) do
    {since, until} = bounds(range, now)
    DateTime.diff(until, since) / 86_400
  end

  @doc "The URL parameters of a preset key or of a window."
  def query(key) when is_binary(key), do: %{range: key}

  def query(%{key: "custom", from: from, to: to}),
    do: %{from: Date.to_iso8601(from), to: Date.to_iso8601(to)}

  def query(%{key: key}), do: %{range: key}

  @doc "The label of a custom range: \"Nov 3 – Nov 17\", with the year when it is not this year."
  def label(%{from: from, to: to, today: today}) do
    year? = from.year != today.year or to.year != today.year

    format = fn d -> Calendar.strftime(d, if(year?, do: "%b %-d, %Y", else: "%b %-d")) end

    if from == to, do: format.(from), else: "#{format.(from)} – #{format.(to)}"
  end
end

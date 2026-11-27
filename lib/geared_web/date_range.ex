defmodule GearedWeb.DateRange do
  @moduledoc """
  The time window of the pages, from the URL. All pages share the presets,
  and the range row of the header (`GearedWeb.Layouts.app/1`) shows them.

  - `?range=30d` is a preset: the last 30 days up to now. The window moves
    with the clock. `all` starts at the first data.
  - `?from=2026-10-01&to=2026-10-31` is a custom range of whole days in
    the dashboard time zone. The window starts at the local midnight of
    `from` and ends at the local midnight after `to`, or now when `to` is
    today. A future day becomes today, and a reversed range is swapped.

  A page declares `on_mount {GearedWeb.DateRange, default}` with its
  default preset. The hook assigns `:range` before each `handle_params`.
  In the browser, the range follows the tab to the next page (`app.js`).

  The range also holds `data_until`, the newest event
  (`GearedWeb.Freshness.events/1`), for the range row. The hook reads it
  again after each ingest that the page receives. A page that has not
  loaded its data does not get the ingest message.

  Elixir has no time zone database here, so Postgres converts the local
  days.
  """

  import Phoenix.LiveView, only: [attach_hook: 4]
  import Phoenix.Component, only: [assign: 3, update: 3]

  alias Geared.{Analytics, Repo}

  defstruct [
    :key,
    :from,
    :to,
    :today,
    :first,
    :since,
    :ends_at,
    :days,
    :data_until,
    path: "/",
    query: %{}
  ]

  @presets [
    {"24h", "24 hours", 1},
    {"7d", "7 days", 7},
    {"14d", "14 days", 14},
    {"30d", "30 days", 30},
    {"90d", "90 days", 90},
    {"all", "All time", nil}
  ]

  @range_keys ~w(range from to)

  def presets, do: @presets

  def on_mount(default, _params, _session, socket) do
    {:cont,
     socket
     |> attach_hook(:date_range, :handle_params, fn params, uri, socket ->
       %URI{path: path, query: query} = URI.parse(uri)
       range = parse(params, default)

       {:cont,
        assign(socket, :range, %{
          range
          | path: path,
            query: URI.decode_query(query || ""),
            data_until: GearedWeb.Freshness.events()
        })}
     end)
     |> attach_hook(:data_until, :handle_info, fn
       # A page without its data (a team without data, `GearedWeb.Access`)
       # has nothing to reload.
       {:ingested, _}, %{assigns: %{loaded: false}} = socket ->
         {:halt, socket}

       {:ingested, _}, %{assigns: %{range: %__MODULE__{}}} = socket ->
         {:cont, update(socket, :range, &%{&1 | data_until: GearedWeb.Freshness.events()})}

       _message, socket ->
         {:cont, socket}
     end)}
  end

  @doc """
  The window of `params`, with the `default` preset key when the URL has
  no valid range.
  """
  def parse(params, default, now \\ DateTime.utc_now()) do
    first = Analytics.first_time()
    tz = Analytics.timezone()

    %{rows: [[today, first_day]]} =
      Repo.query!(
        "SELECT ($1::timestamptz AT TIME ZONE $3)::date, ($2::timestamptz AT TIME ZONE $3)::date",
        [now, first, tz]
      )

    base = %__MODULE__{today: today, first: first_day}

    case custom_days(params, today) do
      {from, to} ->
        %{rows: [[since, ends_at]]} =
          Repo.query!(
            "SELECT ($1::date::timestamp AT TIME ZONE $3), (($2::date + 1)::timestamp AT TIME ZONE $3)",
            [from, to, tz]
          )

        %{base | key: "custom", from: from, to: to, since: since, ends_at: ends_at}

      nil ->
        key = if List.keymember?(@presets, params["range"], 0), do: params["range"], else: default
        {_, _, days} = List.keyfind(@presets, key, 0)
        # The first day of a rolling window is the day of its start.
        from = if days, do: Date.add(today, -days), else: first_day || today
        %{base | key: key, days: days, since: first, from: from, to: today}
    end
  end

  defp custom_days(%{"from" => from, "to" => to}, today) when is_binary(from) and is_binary(to) do
    with {:ok, a} <- Date.from_iso8601(from), {:ok, b} <- Date.from_iso8601(to) do
      [from, to] = Enum.sort([a, b], Date) |> Enum.map(&Enum.min([&1, today], Date))
      {from, to}
    else
      _ -> nil
    end
  end

  defp custom_days(_params, _today), do: nil

  @doc """
  The `since` and `until` of the window at `now`, merged into `filters`.
  All time starts at the first data, or at `:all_since` for a page that
  also reads data older than the raw rows, such as pull requests.
  """
  def filters(range, filters, opts \\ []) do
    {since, until} = bounds(range, opts)
    Map.merge(filters, %{since: since, until: until})
  end

  defp bounds(range, opts) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    case range do
      %{key: "custom", since: since, ends_at: ends_at} ->
        {since, Enum.min([ends_at, now], DateTime)}

      %{days: nil, since: first} ->
        {opts[:all_since] || first || DateTime.add(now, -30 * 86_400), now}

      %{days: days} ->
        {DateTime.add(now, -days * 86_400), now}
    end
  end

  @doc "True when the window ends now: a preset, or a custom range up to today."
  def live?(%{key: "custom", to: to, today: today}), do: to == today
  def live?(_range), do: true

  @doc "The length of the window in days, for the choice of a chart bucket."
  def days(range, opts \\ []) do
    {since, until} = bounds(range, opts)
    DateTime.diff(until, since) / 86_400
  end

  @doc "The URL parameters of the range, for a link to the same window."
  def query(%{key: "custom", from: from, to: to}),
    do: %{from: Date.to_iso8601(from), to: Date.to_iso8601(to)}

  def query(%{key: key}), do: %{range: key}

  @doc "The link of a preset key on the current page. The other parameters stay."
  def preset_path(%{path: path, query: query}, key) do
    path <> "?" <> URI.encode_query(query |> Map.drop(@range_keys) |> Map.put("range", key))
  end

  @doc "The days of the window: \"Nov 3 – Nov 17\", with the year when it is not this year."
  def label(%{from: from, to: to, today: today}) do
    year? = from.year != today.year or to.year != today.year
    format = fn d -> Calendar.strftime(d, if(year?, do: "%b %-d, %Y", else: "%b %-d")) end
    if from == to, do: format.(from), else: "#{format.(from)} – #{format.(to)}"
  end

  @doc """
  The name of a part of the window that ends with it, for a card title:
  "last 7 days" when the window ends now, else "7 days to Nov 19".
  """
  def trailing(range, length) do
    if live?(range),
      do: "last #{length}",
      else: "#{length} to #{Calendar.strftime(range.to, "%b %-d")}"
  end

  @doc "`trailing/2` at the start of a title: \"Last 8 weeks\"."
  def trailing_title(range, length) do
    {first, rest} = range |> trailing(length) |> String.split_at(1)
    String.upcase(first) <> rest
  end
end

defmodule GearedWeb.DateRange do
  @moduledoc """
  The time window of the pages, from the URL. All pages share the presets,
  and the range row of the header (`GearedWeb.Layouts.app/1`) shows them.

  - `?range=30d` is a preset: 24 hours, 7, 14, 30 or 90 days.
  - `?range=this-month` and `?range=last-month` are the calendar month of
    the data end so far, and the whole month before it.
  - `?range=all` is all time: from the first data.
  - `?from=2026-10-01&to=2026-10-31` is a custom range of whole days in
    the dashboard time zone. The window starts at the local midnight of
    `from` and ends at the local midnight after `to`, or now when `to` is
    today. A future day becomes today, and a reversed range is swapped.

  ## Where a window ends

  A day without data is not a day without work: an exporter can stop. So
  the window does not count the time after the newest event as zero.

  - A preset and all time end at the data end: the newest event of the
    org, or now when the newest event is newer or there is no event. The
    window has its full length back from that end. For example, when the
    data stops on Nov 26 and today is Nov 30, "30 days" is the 30 days to
    Nov 26.
  - "This month" starts at the local midnight of the first day of the
    month of the data end, and ends at the data end. When the data stops
    on Nov 26 and today is Dec 1, it is Nov 1 to Nov 26, not the empty
    days of December.
  - "Last month" is the whole calendar month before the month of "This
    month". Its days are fixed, as for a custom range.
  - A custom range is what the reader asked for, so it keeps its days,
    also when the data stops inside them.
  - The previous window of a change has the same length as the window and
    ends where the window starts (`Geared.Analytics.previous_window/1`).
    So the two windows never compare missing days with real days. A month
    preset is the exception: its previous window is the same window one
    calendar month earlier (`step` in the filters). "Last month" compares
    with the whole month before. "This month" to Nov 26 compares with Oct
    1 to Oct 26, the same days of the month before.
  - The data end is the newest event of the whole org, also with a team,
    person or agent filter. So a row of a table and the page that it opens
    have the same window, and a person who stopped shows as lapsed.
  - The newest event of the view (`view_until`, `put_view/3`, from the
    team, person and agent filters) gives the freshness line and
    `stopped`. When it is more than 48 hours of weekdays older than the
    end that the reader asked for (now, or the end of the custom days),
    `stopped` holds its local day (`GearedWeb.Freshness.stopped/2`). Every
    answer then starts with "No data since Nov 26.", and the words of the
    window name its last day ("30 days to Dec 3", `trailing/2`).
  - Two stop rules answer two questions. `stopped` asks if the data is
    fresh, so it compares with the end that the reader asked for. No
    change shows when the window has empty days: the view stops before
    the end of the window, the data end of the org
    (`Geared.Analytics.view_stopped?/1`). The window never ends after the
    asked end, so a view without a change always says "No data since".
    When the whole org stopped, the page says "No data since" and still
    compares, because both windows end at the data end and are whole.
  - A pull request merged after the newest event is outside a preset
    window until new data comes.

  Every page, the adoption stage window (`Geared.Analytics.Stages`) and
  the windows of a change (`GearedWeb.ChangesLive`, through `data_end/2`)
  follow from these rules, because they read the window from here.

  A page declares `on_mount {GearedWeb.DateRange, default}` with its
  default preset. The hook assigns `:range` before each `handle_params`.
  In the browser, the range follows the tab to the next page (`app.js`).

  The range holds `data_until`, the newest event of the org
  (`GearedWeb.Freshness.events/2`), and `view_until`, the newest event in
  the filters of the page, which `GearedWeb.Access.authorize/4` sets. The
  hook reads both again after each ingest that the page receives. A page that has not loaded its data does
  not get the ingest message. Without `data_until`, the window ends now.

  `ignored_teams` holds the teams of the URL that the page does not apply
  because the org does not use teams (`GearedWeb.Access`). The header then
  says so.

  Elixir has no time zone database here, so Postgres converts the local
  days.
  """

  import Phoenix.LiveView, only: [attach_hook: 4]
  import Phoenix.Component, only: [assign: 3, update: 3]

  alias Geared.{Analytics, Repo, Rollups}
  alias GearedWeb.Freshness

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
    :summaries,
    :view_until,
    :stopped,
    :ignored_teams,
    back: 0,
    path: "/",
    query: %{}
  ]

  @presets [
    {"24h", "24 hours", 1},
    {"7d", "7 days", 7},
    {"14d", "14 days", 14},
    {"30d", "30 days", 30},
    {"90d", "90 days", 90},
    {"this-month", "This month", nil},
    {"last-month", "Last month", nil},
    {"all", "All time", nil}
  ]

  # The ranges with fixed days: the window ends where the days end.
  @fixed ~w(custom last-month)

  @range_keys ~w(range from to)

  def presets, do: @presets

  # Keep the period index inside the range parameter so it follows every drill and export.
  defp preset(value, default) do
    case String.split(value, "~", parts: 2) do
      [key] ->
        if List.keymember?(@presets, key, 0), do: {key, 0}, else: {default, 0}

      [key, offset] ->
        with {_, _, days} <- List.keyfind(@presets, key, 0),
             true <- is_integer(days) or key == "last-month",
             true <- byte_size(offset) <= 3,
             {n, ""} when n in 1..999 <- Integer.parse(offset) do
          {key, n}
        else
          _ -> {default, 0}
        end
    end
  end

  defp indexed(key, 0), do: key
  defp indexed(key, n), do: "#{key}~#{n}"

  @doc "The URL of the adjacent period. A nil URL disables the arrow."
  def adjacent(%{key: "all"}, _), do: nil

  def adjacent(%{key: "custom"} = range, direction) do
    delta = direction * (Date.diff(range.to, range.from) + 1)
    from = Date.add(range.from, delta)
    to = Date.add(range.to, delta)

    if Date.compare(to, range.today) != :gt and
         (is_nil(range.first) or Date.compare(to, range.first) != :lt) do
      params =
        Map.merge(Map.drop(range.query, @range_keys), %{
          "from" => Date.to_iso8601(from),
          "to" => Date.to_iso8601(to)
        })

      range.path <> "?" <> URI.encode_query(params)
    end
  end

  def adjacent(range, direction) do
    index = range.back - direction

    cond do
      direction < 0 and at_start?(range) -> nil
      range.key == "this-month" and direction < 0 -> preset_path(range, "last-month")
      range.key == "last-month" and index < 0 -> preset_path(range, "this-month")
      index in 0..999 -> preset_path(range, indexed(range.key, index))
      true -> nil
    end
  end

  defp at_start?(%{first: nil}), do: false

  defp at_start?(%{days: days} = range) when is_integer(days),
    do: DateTime.compare(DateTime.add(range.ends_at, -days, :day), range.since) != :gt

  defp at_start?(range), do: Date.compare(range.from, range.first) != :gt

  def on_mount(default, _params, _session, socket) do
    {:cont,
     socket
     |> attach_hook(:date_range, :handle_params, fn params, uri, socket ->
       %URI{path: path, query: query} = URI.parse(uri)
       range = parse(params, default)

       {:cont,
        assign(socket, :range, %{range | path: path, query: URI.decode_query(query || "")})}
     end)
     |> attach_hook(:data_until, :handle_info, fn
       # A page without its data (a team without data, `GearedWeb.Access`)
       # has nothing to reload.
       {:ingested, _}, %{assigns: %{loaded: false}} = socket ->
         {:halt, socket}

       {:ingested, _}, %{assigns: %{range: %__MODULE__{}, access: access}} = socket ->
         now = DateTime.utc_now()

         {:cont,
          update(socket, :range, fn range ->
            range
            |> put_data(Freshness.events(now), now)
            |> put_view(access, now)
          end)}

       _message, socket ->
         {:cont, socket}
     end)}
  end

  @doc """
  The window of `params` at `now`, with the `default` preset key when the
  URL has no valid range, and with the newest event (`put_data/3`).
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
        local_days(%{base | key: "custom"}, from, to)

      nil ->
        {key, back} =
          preset(if(is_binary(params["range"]), do: params["range"], else: default), default)

        {_, _, days} = List.keyfind(@presets, key, 0)
        %{base | key: key, days: days, since: first, back: back}
    end
    |> put_data(Freshness.events(now), now)
  end

  @doc """
  The range with the newest event `events` (`GearedWeb.Freshness.events/2`)
  at `now`: `data_until`, `stopped`, and the days of a preset or of all
  time, which end on the local day of the data end.
  """
  def put_data(range, events, now) do
    last =
      if events.at && DateTime.compare(events.at, now) == :lt,
        do: Enum.min([NaiveDateTime.to_date(events.local), range.today], Date),
        else: range.today

    range =
      if range.days do
        {since, until} = rolling_bounds(range, events, now)
        [start, finish] = Analytics.local_times([since, DateTime.add(until, -1, :microsecond)])

        %{
          range
          | from: NaiveDateTime.to_date(start),
            to: NaiveDateTime.to_date(finish),
            ends_at: until
        }
      else
        put_days(range, last)
      end

    %{
      range
      | data_until: events,
        summaries: Rollups.status(),
        stopped: Freshness.stopped(events, asked_until(range, now))
    }
  end

  @doc """
  The range with the newest event of its view at `now`
  (`GearedWeb.Freshness.events/2` with `access`, the access of the page):
  `view_until` and `stopped`. Without a view (`GearedWeb.Freshness.view?/1`)
  the events of the org stay. The window stays on the data end of the org.
  """
  def put_view(range, access, now) do
    if Freshness.view?(access) do
      events = Freshness.events(now, access)
      %{range | view_until: events, stopped: Freshness.stopped(events, asked_until(range, now))}
    else
      %{range | view_until: nil}
    end
  end

  @doc """
  `filters` with `view_until`, the time of the newest event `events` of
  the view (`Geared.Analytics.view_stopped?/1`). Without events, the
  filters stay.
  """
  def put_view_until(filters, %{at: %DateTime{} = at}), do: Map.put(filters, :view_until, at)
  def put_view_until(filters, _events), do: filters

  @doc "The newest event that the freshness line of the range shows: of its view when known."
  def events(%{view_until: %{at: %DateTime{}} = view}), do: view
  def events(range), do: range.data_until

  defp put_days(%{key: "custom"} = range, _last), do: range

  defp put_days(%{key: "this-month"} = range, last),
    do: local_days(range, Date.beginning_of_month(last), last)

  defp put_days(%{key: "last-month"} = range, last) do
    first = last |> Date.beginning_of_month() |> Date.shift(month: -1 - range.back)
    local_days(range, first, Date.end_of_month(first))
  end

  defp put_days(%{days: nil} = range, last), do: %{range | from: range.first || last, to: last}

  # The window of the whole local days `from` to `to`: from the local
  # midnight of `from` to the local midnight after `to`.
  defp local_days(range, from, to) do
    %{rows: [[since, ends_at]]} =
      Repo.query!(
        "SELECT ($1::date::timestamp AT TIME ZONE $3), (($2::date + 1)::timestamp AT TIME ZONE $3)",
        [from, to, Analytics.timezone()]
      )

    %{range | from: from, to: to, since: since, ends_at: ends_at}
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
  also reads data older than the raw rows, such as pull requests. A month
  preset adds `step`, so its previous window is one calendar month
  earlier (`Geared.Analytics.previous_window/1`): `:month` for the whole
  month of "Last month", `:month_to_date` for "This month".
  """
  def filters(range, filters, opts \\ []) do
    {since, until} = bounds(range, opts)

    filters
    |> Map.merge(%{since: since, until: until})
    |> Map.merge(step(range))
    |> put_view_until(range.view_until)
  end

  defp step(%{key: "this-month"}), do: %{step: :month_to_date}
  defp step(%{key: "last-month"}), do: %{step: :month}
  defp step(_range), do: %{}

  defp rolling_bounds(range, events, now) do
    until = DateTime.add(data_end(events, now), -range.back * range.days, :day)
    {DateTime.add(until, -range.days, :day), until}
  end

  defp bounds(range, opts) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    case range do
      %{key: key, since: since} when key in @fixed ->
        {since, asked_until(range, now)}

      %{key: "this-month", since: since} ->
        {since, data_end(range.data_until, now)}

      %{days: nil, since: first} ->
        until = data_end(range.data_until, now)
        {opts[:all_since] || first || DateTime.add(until, -30 * 86_400), until}

      %{days: _} ->
        rolling_bounds(range, range.data_until, now)
    end
  end

  @doc """
  The end of the window that the reader asked for at `now`: now for a
  preset and all time, the end of the days of a custom range and of "Last
  month".
  """
  def asked_until(%{back: n, ends_at: ends_at}, now) when n > 0,
    do: Enum.min([ends_at, now], DateTime)

  def asked_until(%{key: key, ends_at: ends_at}, now) when key in @fixed,
    do: Enum.min([ends_at, now], DateTime)

  def asked_until(_range, now), do: now

  @doc """
  The data end at `now`: the whole second after the newest event of
  `events` (`GearedWeb.Freshness.events/2`), so that the window counts it
  and the window lengths stay whole seconds, or now when there is no
  event or the newest event is not older.
  """
  def data_end(%{at: %DateTime{} = at}, now),
    do: Enum.min([at |> DateTime.truncate(:second) |> DateTime.add(1), now], DateTime)

  def data_end(_events, now), do: now

  @doc """
  True when the window ends now with data up to now: a preset or a custom
  range up to today, and no `stopped` day.
  """
  def live?(%{back: n}) when n > 0, do: false
  def live?(%{stopped: %Date{}}), do: false
  def live?(%{key: key, to: to, today: today}) when key in @fixed, do: to == today
  def live?(_range), do: true

  @doc "The length of the window in days, for the choice of a chart bucket."
  def days(range, opts \\ []) do
    {since, until} = bounds(range, opts)
    DateTime.diff(until, since) / 86_400
  end

  @doc "The URL parameters of the range, for a link to the same window."
  def query(%{key: "custom", from: from, to: to}),
    do: %{from: Date.to_iso8601(from), to: Date.to_iso8601(to)}

  def query(%{key: key, back: n}) when n > 0, do: %{range: indexed(key, n)}
  def query(%{key: key}), do: %{range: key}

  @doc "The link of a preset key on the current page. The other parameters stay."
  def preset_path(%{path: path, query: query}, key) do
    path <> "?" <> URI.encode_query(query |> Map.drop(@range_keys) |> Map.put("range", key))
  end

  @doc """
  The next step of a card without data in the window: `{label, path}`, or
  nil.

  1. The newest event of the view is before the window: the window of the
     same length that ends on its day ("Show the 30 days to Nov 28").
  2. Else the shortest longer preset ("Show the last 30 days").
  3. All time has no longer window: nil.
  """
  def next_step(range) do
    # A rolling window of 7 days touches 8 calendar days, so the length
    # comes from the preset.
    days = range.days || Date.diff(range.to, range.from) + 1

    newest =
      case events(range) do
        %{at: %DateTime{}, local: local} -> NaiveDateTime.to_date(local)
        _events -> nil
      end

    longer =
      range.key != "all" &&
        Enum.find_value(@presets, fn
          {key, label, n} when is_integer(n) and n > days ->
            {key, "Show the last #{String.downcase(label)}"}

          {"all", _, _} when range.key != "all" ->
            {"all", "Show all time"}

          _preset ->
            nil
        end)

    cond do
      newest && Date.before?(newest, range.from) ->
        from = Date.add(newest, 1 - days)

        query =
          range.query
          |> Map.drop(@range_keys)
          |> Map.merge(%{"from" => Date.to_iso8601(from), "to" => Date.to_iso8601(newest)})

        words = if days == 1, do: "the day", else: "the #{days} days to"

        {"Show #{words} #{Calendar.strftime(newest, "%b %-d")}",
         range.path <> "?" <> URI.encode_query(query)}

      longer ->
        {key, label} = longer
        {label, preset_path(range, key)}

      true ->
        nil
    end
  end

  @doc "The days of the window: \"Nov 3 – Nov 17\", with the year when it is not this year."
  def label(%{from: from, to: to, today: today}) do
    year? = from.year != today.year or to.year != today.year
    format = fn d -> Calendar.strftime(d, if(year?, do: "%b %-d, %Y", else: "%b %-d")) end
    if from == to, do: format.(from), else: "#{format.(from)} – #{format.(to)}"
  end

  @doc """
  The name of a part of the window that ends with it, for a card title:
  "last 7 days" when the window ends now (`live?/1`), else "7 days to Nov
  19".
  """
  def trailing(range, length) do
    if live?(range),
      do: "last #{length}",
      else: "#{length} to #{Calendar.strftime(range.to, "%b %-d")}"
  end
end

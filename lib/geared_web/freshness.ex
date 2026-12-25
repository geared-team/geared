defmodule GearedWeb.Freshness do
  @moduledoc """
  How fresh the data of a page is. The time comes from the newest source
  record, not from the time of the page:

  - Events: "Data until 14:05", from the newest event in the team, person
    and agent filters of the page (`events/2`), so a team that stopped
    sending has its own end. The range row of every page shows it
    (`GearedWeb.DateRange` keeps it up to date). When
    the data stops more than two days before the end of the window
    (`stopped/2`), the answer of the page starts with "No data since Nov
    26." (`GearedWeb.PageAnswer.no_data_since/1`).
  - Pull requests: "Pull requests synced 12 min ago", from the newest
    `synced_at`. The cards that use pull request data show it.

  A source is late when its data is older than twice its expected
  interval. The page then shows a warning:

  - Pull requests: the scheduler syncs every hour
    (`Geared.Outcomes.Scheduler`), so a sync older than 2 hours is late.
  - Events: agents send events while people work, and nobody works all
    day. So a quiet hour is late only when people worked at that time the
    day before: no event in the last hour, but an event in the 2 hours
    around the same time yesterday. A quiet night or weekend after a quiet
    day before gives no warning.

  The rules (`late_events?/3`, `late_pull_requests?/2`) take `now`, so a
  test can check them at any time.
  """

  use GearedWeb, :html

  alias Geared.{Repo, Rollups}

  @hour 3600
  @sync_interval @hour

  @doc """
  The newest event at `now` in the team, person and agent filters of
  `filters` (the access of `GearedWeb.Access`, all data without them): its
  time `at`, its local time and day (`local`, `today`), and whether it is
  `late`. `at` is nil without events. A view with a filter reads the
  session rollups (`Geared.Rollups.all/5`), which equal the raw rows, and
  is never late.
  """
  def events(now \\ DateTime.utc_now(), filters \\ %{}) do
    %{at: at, local: local, today: today} = row = newest(now, filters)
    active = row[:active] || false

    # The column has no time zone and holds UTC.
    at = at && DateTime.from_naive!(at, "Etc/UTC")
    %{at: at, local: local, today: today, late: late_events?(at, active, now)}
  end

  # The whole install reads the time index of the raw rows, which is fast,
  # and its end is the end of every window (`GearedWeb.DateRange`). A view
  # reads the session rollups, which carry its team, person and agent. Only
  # the whole install is late: lateness checks the setup of the exporters,
  # and one person or a small team often pauses.
  defp newest(now, filters) do
    if view?(filters), do: newest_in_view(now, filters), else: newest_raw(now)
  end

  @doc "True when `filters` narrow the data to teams, a person or an agent."
  def view?(filters),
    do: filters[:teams] not in [nil, :all] or !!filters[:person] or !!filters[:agent]

  @doc """
  The newest event in `filters` (`events/2`). Without a view (`view?/1`),
  it is `org`, the events of the whole install that the caller has read.
  """
  def view_events(now, filters, org),
    do: if(view?(filters), do: events(now, filters), else: org)

  defp newest_raw(now) do
    %{rows: [[at, local, today, active]]} =
      Repo.query!(
        """
        WITH n AS (
          SELECT time FROM events WHERE kind IS NOT NULL ORDER BY time DESC LIMIT 1
        )
        SELECT (SELECT time FROM n), (((SELECT time FROM n) AT TIME ZONE 'UTC') AT TIME ZONE $1),
          ($2::timestamptz AT TIME ZONE $1)::date,
          EXISTS (SELECT 1 FROM events WHERE time >= $3 AND time < $4 AND kind IS NOT NULL)
        """,
        [
          Geared.Analytics.timezone(),
          now,
          DateTime.add(now, -25 * @hour),
          DateTime.add(now, -23 * @hour)
        ]
      )

    %{at: at, local: local, today: today, active: active}
  end

  defp newest_in_view(now, filters) do
    scope =
      %{teams: :all, person: nil, agent: nil}
      |> Map.merge(Map.take(filters, [:teams, :person, :agent, :team_names]))
      |> Map.merge(%{since: ~U[1970-01-01 00:00:00Z], until: now})

    [row] =
      Rollups.all(
        "session_hours",
        scope,
        """
        SELECT max(last) AS at, ((max(last) AT TIME ZONE 'UTC') AT TIME ZONE $9) AS local,
          ($10::timestamptz AT TIME ZONE $9)::date AS today
        FROM rows
        """,
        [Geared.Analytics.timezone(), now]
      )

    row
  end

  @doc """
  The rule for events: late when the newest event is more than an hour
  old and people worked at the same time the day before (`active`).
  """
  def late_events?(nil, _active, _now), do: false
  def late_events?(at, active, now), do: active and DateTime.diff(now, at) > @hour

  @doc """
  The local day of the newest event when the data stops before `until`,
  the end of the window that the reader asked for
  (`Geared.Analytics.stopped?/2`: more than 48 hours of weekdays). Nil
  when the data reaches that end, or without events. `events` is the
  result of `events/2`.
  """
  def stopped(%{at: %DateTime{} = at, local: local}, until) do
    if Geared.Analytics.stopped?(at, until), do: NaiveDateTime.to_date(local)
  end

  def stopped(_events, _until), do: nil

  @doc "The newest pull request sync at `now`, and whether it is `late`."
  def pull_requests(now \\ DateTime.utc_now()) do
    at = Geared.Outcomes.last_synced_at()
    %{at: at, late: late_pull_requests?(at, now)}
  end

  @doc "The rule for pull requests: late when the newest sync is older than two sync intervals."
  def late_pull_requests?(nil, _now), do: false
  def late_pull_requests?(at, now), do: DateTime.diff(now, at) > 2 * @sync_interval

  @doc "\"Data until 14:05\", with the day when it is not today, and a warning when late."
  attr :id, :string, default: "data-until"
  attr :data, :map, required: true, doc: "the result of `events/2`"

  def events_line(assigns) do
    ~H"""
    <span
      :if={@data.at}
      id={@id}
      class={["inline-flex items-center gap-1", @data.late && "font-medium text-warning"]}
      title={
        @data.late &&
          "No event in the last hour, but people worked at this time yesterday. Check the agent setup."
      }
    >
      <.icon
        :if={@data.late}
        name="hero-exclamation-triangle-micro"
        class="size-3.5 align-text-bottom"
      /> Data until {local_time(@data)}{if @data.late, do: ", late"}
    </span>
    """
  end

  defp local_time(%{local: local, today: today}) do
    if NaiveDateTime.to_date(local) == today,
      do: Calendar.strftime(local, "%H:%M"),
      else: Calendar.strftime(local, "%b %-d, %H:%M")
  end

  @doc "\"Pull requests synced 12 min ago\", and a warning when late."
  attr :id, :string, required: true
  attr :data, :map, required: true, doc: "the result of `pull_requests/1`"
  attr :class, :any, default: nil

  def pull_requests_line(assigns) do
    ~H"""
    <p
      :if={@data.at}
      id={@id}
      class={[
        "text-xs",
        if(@data.late, do: "font-medium text-warning", else: "text-muted-foreground"),
        @class
      ]}
    >
      <.icon
        :if={@data.late}
        name="hero-exclamation-triangle-micro"
        class="size-3.5 align-text-bottom"
      /> Pull requests synced {ago(@data.at)}. <span :if={@data.late}>The hourly sync is late.</span>
    </p>
    """
  end
end

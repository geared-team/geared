defmodule Geared.Analytics.People do
  @moduledoc """
  Adoption: who uses the agents, how often and with which agent. A person
  is `user.email` from OpenTelemetry, or the account ID when the email is
  missing. Sessions without either count as `nil` (unknown).

  This module shows adoption (sessions, active days, habit bands and
  agents) and seat use. `Geared.Analytics.Supervision` has the supervision
  load.

  An active day is a local date with at least one human prompt in an
  interactive session (`Geared.Analytics.Timing`) or one permission prompt
  that the person answered by hand. Agent work alone, for example a
  background task or an autonomous session, does not make a day active.
  """

  import Ecto.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.{Event, SessionFacts}
  alias Geared.Analytics.{Overview, Privacy, Timing}

  @doc """
  The people in the filters, their rows by team, and the count of active
  people in total and for each week. The counts are a total over the teams
  of the view, so they follow the minimum group: when
  `Geared.Analytics.Privacy.withheld?/1` is true, `active` is nil and
  `weekly` is empty.
  """
  def people(filters) do
    tz = Geared.Analytics.timezone()

    days =
      filters
      |> active_days(tz)
      |> Enum.uniq_by(fn {_team, person, date} -> {person, date} end)
      |> Enum.frequencies_by(fn {_team, person, _date} -> person end)

    rows =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT person, max(team) AS team, array_agg(DISTINCT agent) AS agents,
          count(DISTINCT root) AS sessions, max(last) AS last_active
        FROM rows WHERE events > 0 GROUP BY person
        """
      )
      |> Enum.map(fn row ->
        Map.merge(row, %{
          agents: Enum.reject(row.agents, &is_nil/1),
          last_active: utc(row.last_active),
          active_days: Map.get(days, row.person, 0)
        })
      end)
      |> Enum.sort_by(&{is_nil(&1.person), &1.person})

    known = Enum.reject(rows, &is_nil(&1.person))
    withheld = Privacy.withheld?(filters)

    %{
      people: rows,
      withheld: withheld,
      active: if(not withheld, do: length(known)),
      weekly: if(withheld, do: [], else: weekly(filters, tz)),
      teams:
        known
        |> Enum.group_by(& &1.team)
        |> Enum.map(fn {team, ps} -> team_row(team, ps) end)
        |> Enum.sort_by(&(&1.team || "~"))
        |> team_min_group(known, filters)
    }
  end

  defp team_row(team, ps),
    do: %{team: team, people: length(ps), sessions: Enum.sum_by(ps, & &1.sessions)}

  # A small team shows no numbers (`Geared.Analytics.Privacy`). A member
  # sees only their own row, so the person filter shows it.
  defp team_min_group(rows, _known, %{person: person}) when is_binary(person), do: rows

  defp team_min_group(rows, known, filters) do
    people = known |> Enum.group_by(& &1.team, & &1.person)
    other = fn small -> team_row(nil, Enum.filter(known, &(&1.team in small))) end
    {rows, _total_shown?} = Privacy.breakdown(rows, people, other, Privacy.visible(filters))
    rows
  end

  defp utc(%NaiveDateTime{} = t), do: DateTime.from_naive!(t, "Etc/UTC")
  defp utc(t), do: t

  @doc """
  The active days in the filters, as a list of `{team, person, date}`, one
  for each team, person and local date. A person who worked for two teams
  on one day has the day in both teams.
  """
  def active_days(filters, tz) do
    local = &"((#{&1} AT TIME ZONE 'UTC') AT TIME ZONE $9)::date"

    prompts =
      Rollups.all(
        "session_turns",
        filters,
        """
        SELECT DISTINCT team, person, #{local.("started_at")} AS date FROM rows
        WHERE interactive AND person IS NOT NULL AND started_at >= $1 AND started_at < $2
        """,
        [tz]
      )

    decisions =
      Rollups.all(
        "session_hour_decisions",
        filters,
        """
        SELECT DISTINCT team, person, #{local.("hour")} AS date FROM rows
        WHERE person IS NOT NULL AND by_user + rejected_by_user > 0
        """,
        [tz]
      )

    (prompts ++ decisions) |> Enum.map(&{&1.team, &1.person, &1.date}) |> Enum.uniq()
  end

  @bands [{"daily", 16}, {"regular", 8}, {"occasional", 2}, {"tried", 1}]

  @doc """
  The habit band of a person with `days` active days in the last 28 days:
  `tried` (1), `occasional` (2 to 7), `regular` (8 to 15) or `daily` (16
  or more). 28 days have 20 weekdays, so `daily` is 80% of them.
  """
  def band(days) do
    Enum.find_value(@bands, "none", fn {name, min} -> if days >= min, do: name end)
  end

  @doc "The names of the habit bands with active days, from the fewest days."
  def bands, do: @bands |> Enum.map(&elem(&1, 0)) |> Enum.reverse()

  @doc """
  Adoption by team in the 28 local days that end with today, at `now`:

  - `people` and `bands`: the people with an active day for the team, and
    how many of them are in each band (`band/1`). The band of a person
    counts all their active days. `bands` is nil when the team has too few
    people (`Geared.Analytics.Privacy`).
  - `coverage`: the people of the team roster (`team_members`) in the
    `regular` or `daily` band, divided by the roster. `:no_roster` when the
    team has no roster, and `:too_few` when the roster that the viewer may
    read has too few people.
  """
  def adoption(filters, now) do
    tz = Geared.Analytics.timezone()
    days = active_days(Map.merge(filters, %{since: l28_start(now, tz), until: now}), tz)

    bands =
      days
      |> Enum.uniq_by(fn {_team, person, date} -> {person, date} end)
      |> Enum.frequencies_by(fn {_team, person, _date} -> String.downcase(person) end)
      |> Map.new(fn {person, n} -> {person, band(n)} end)

    people =
      Enum.group_by(days, &elem(&1, 0), &String.downcase(elem(&1, 1)))
      |> Map.new(fn {team, ps} -> {team, Enum.uniq(ps)} end)

    rosters = rosters(filters)
    visible = filters |> Privacy.visible() |> downcase()

    (Map.keys(people) ++ Map.keys(rosters))
    |> Enum.uniq()
    |> Enum.sort_by(&{is_nil(&1), &1})
    |> Enum.map(fn team ->
      ps = Map.get(people, team, [])

      %{
        team: team,
        people: length(ps),
        bands:
          if(Privacy.large_enough?(ps, visible),
            do: Map.new(bands(), fn b -> {b, Enum.count(ps, &(bands[&1] == b))} end)
          ),
        coverage: coverage(Map.get(rosters, team), bands, visible)
      }
    end)
  end

  # The emails of the people here are in lower case.
  defp downcase(:all), do: :all
  defp downcase(people), do: Enum.map(people, &String.downcase/1)

  defp coverage(nil, _bands, _visible), do: :no_roster

  defp coverage(roster, bands, visible) do
    if Privacy.large_enough?(roster, visible),
      do: {Enum.count(roster, &(bands[&1] in ["regular", "daily"])), length(roster)},
      else: :too_few
  end

  # The local midnight 27 days before the local date of `now`, so the
  # window has 28 local dates.
  defp l28_start(now, tz) do
    %{rows: [[since]]} =
      Repo.query!(
        "SELECT (date_trunc('day', $1::timestamptz AT TIME ZONE $2) - interval '27 days') AT TIME ZONE $2",
        [now, tz]
      )

    since
  end

  # The emails on the roster of each team in the filters, in lower case. A
  # viewer with a person filter may read only their own data, so their
  # roster has only them.
  defp rosters(filters) do
    teams = if filters.teams == :all, do: nil, else: filters.teams

    Repo.query!(
      """
      SELECT t.name, lower(u.email) FROM teams t
      JOIN team_members m ON m.team_id = t.id JOIN users u ON u.id = m.user_id
      WHERE $1::text[] IS NULL OR t.name = ANY($1)
      """,
      [teams]
    ).rows
    |> Enum.filter(fn [_team, email] ->
      is_nil(filters[:person]) or email == String.downcase(filters.person)
    end)
    |> Enum.group_by(&hd/1, &List.last/1)
  end

  # Distinct people for each week of the window, in the dashboard time zone.
  defp weekly(filters, tz) do
    counts =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT date_trunc('week', (hour AT TIME ZONE 'UTC') AT TIME ZONE $9) AS week,
          count(DISTINCT person) AS people
        FROM rows WHERE events > 0 AND person IS NOT NULL GROUP BY 1
        """,
        [tz],
        hours: true
      )
      |> Map.new(&{NaiveDateTime.truncate(&1.week, :second), &1.people})

    Repo.query!(
      "SELECT generate_series(date_trunc('week', $1::timestamptz AT TIME ZONE $3), date_trunc('week', $2::timestamptz AT TIME ZONE $3), '1 week'::interval)",
      [filters.since, filters.until, tz]
    ).rows
    |> Enum.map(fn [week] ->
      week = NaiveDateTime.truncate(week, :second)
      {week, Map.get(counts, week, 0)}
    end)
  end

  @doc """
  The sessions of each person in the window, with start, end and agent, and
  the times of their commits and of the links to pull requests that merged.
  For the session loom. A subagent thread is part of its main session.
  """
  def loom(filters) do
    sessions =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT root AS id, person, max(agent) AS agent, min(first) AS start, max(last) AS finish
        FROM rows WHERE events > 0 GROUP BY root, person
        """
      )
      |> Enum.map(&%{&1 | start: utc(&1.start), finish: utc(&1.finish)})

    ids = Enum.map(sessions, & &1.id)

    marks =
      from(e in Event,
        left_join: p in Geared.Outcomes.PullRequest,
        on: e.kind == "pull_request" and p.url == fragment("?->>'url'", e.data),
        where:
          e.session_id in ^ids and
            (e.kind == "commit" or (e.kind == "pull_request" and p.state == "merged")),
        select: {e.session_id, e.kind, e.time}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), fn {_, kind, time} -> {kind, time} end)

    sessions
    |> Enum.map(&Map.put(&1, :marks, Map.get(marks, &1.id, [])))
    |> Enum.group_by(& &1.person)
  end

  @min_deliveries 10
  @min_hours 10

  @doc """
  Leverage, Cost and Slip of each person in the filters, from
  `Geared.Analytics.Overview.by_person/1`, so a person has the same
  numbers as on the person page. Each row also has:

  - `sessions`: the sessions of the person in the window.
  - `previous`: the row of the person in the previous window of the same
    length (`Geared.Analytics.previous_window/1`). Nil when the data does
    not cover that window, or when the person had no row in it.
  - `small`: for each of `:leverage`, `:cost`, `:slip` and `:size`,
    whether the number comes from a small sample (`small_sample/1`).

  `human` is the result of `human_seconds/1`, when the caller has it.

  The role rules decide who may see these rows: a member gets only their
  own row through the person filter (`Geared.Accounts.analytics_filters/3`).
  """
  def numbers(filters, human \\ nil) do
    window = Geared.Analytics.previous_window(filters)
    human = human || human_seconds(filters)
    # The two windows do not depend on each other, so they run at the same time.
    current = Task.async(fn -> person_rows(filters, human) end)
    before = if window, do: Map.new(person_rows(window, human), &{&1.person, &1}), else: %{}

    for row <- Task.await(current, :infinity) do
      Map.merge(row, %{previous: before[row.person], small: small_sample(row)})
    end
  end

  @doc """
  The human seconds of the window of the filters and of the previous
  window (`Geared.Analytics.previous_window/1`), from one read of the spans
  (`Geared.Analytics.Timing.human_seconds_windows/2`). The people page
  gives them to `numbers/2` and to the supervision load.
  """
  def human_seconds(filters) do
    window = Geared.Analytics.previous_window(filters)
    human_seconds(filters, [filters | if(window, do: [window], else: [])])
  end

  defp human_seconds(filters, windows),
    do: Timing.human_seconds_windows(filters, Enum.map(windows, &{&1.since, &1.until}))

  defp person_rows(filters, human) do
    sessions =
      Rollups.all(
        "session_hours",
        filters,
        "SELECT person, count(DISTINCT root) AS sessions FROM rows WHERE events > 0 GROUP BY person"
      )
      |> Map.new(&{&1.person, &1.sessions})

    for row <- Overview.by_person(filters, human[{filters.since, filters.until}]),
        do: Map.put(row, :sessions, Map.get(sessions, row.person, 0))
  end

  @doc """
  Whether each ratio of a row of `numbers/1` comes from a small sample.
  A count of `n` events has a relative error of about 1/√n, so a ratio
  from fewer than #{@min_deliveries} deliveries has an error of about a third
  or more.

  - `leverage`: fewer than #{@min_deliveries} deliveries of interactive
    sessions, or fewer than #{@min_hours} human hours.
  - `cost` and `slip`: fewer than #{@min_deliveries} deliveries.
  - `size`: fewer than #{@min_deliveries} pull requests in the median
    size (`sized`).
  """
  def small_sample(row) do
    few = row.deliveries < @min_deliveries

    %{
      leverage:
        row.deliveries - row.autonomous_deliveries < @min_deliveries or
          row.human_hours < @min_hours,
      cost: few,
      slip: few,
      size: row.sized < @min_deliveries
    }
  end

  @doc "The smallest sample for a stable ratio: `{deliveries, human_hours}`."
  def min_sample, do: {@min_deliveries, @min_hours}

  @doc """
  The row of `numbers/1` of the person in the filters for each of the
  last `weeks` weeks of 7 days, oldest first, as `{until, row}`. The row
  is nil for a week without numbers. Four weeks run at the same time.
  """
  def trend(%{person: person} = filters, weeks \\ 8) when is_binary(person) do
    windows =
      for k <- (weeks - 1)..0//-1 do
        until = DateTime.add(filters.until, -k * 7 * 86_400)
        %{filters | since: DateTime.add(until, -7 * 86_400), until: until}
      end

    human = human_seconds(filters, windows)

    windows
    |> Task.async_stream(
      fn week ->
        row =
          week
          |> Overview.by_person(human[{week.since, week.until}])
          |> Enum.find(&(&1.person == person))

        {week.until, row && Map.put(row, :small, small_sample(row))}
      end,
      max_concurrency: 4,
      timeout: :infinity
    )
    |> Enum.map(fn {:ok, week} -> week end)
  end

  @doc "The agent pull requests from the sessions of one person, newest first."
  def pull_requests(%{person: person} = filters) when is_binary(person) do
    teams = if filters.teams == :all, do: nil, else: filters.teams

    %{rows: rows} =
      Repo.query!(
        """
        SELECT session_id FROM (#{SessionFacts.merged_sql("SELECT session_id FROM session_facts WHERE otel_person = $1 OR person = $1")}) f
        WHERE coalesce(otel_person, person) = $1
          AND ($2::text[] IS NULL OR coalesce(otel_team, team) = ANY($2))
          AND ($3::text IS NULL OR agent = $3)
        """,
        [person, teams, filters[:agent]]
      )

    sessions = Enum.map(rows, &hd/1)

    from(p in Geared.Outcomes.PullRequest,
      join: e in Event,
      on: e.kind == "pull_request" and fragment("?->>'url'", e.data) == p.url,
      where: e.session_id in ^sessions,
      distinct: p.id,
      order_by: [p.id, desc: p.opened_at],
      select: p
    )
    |> Repo.all()
    |> Enum.sort_by(& &1.opened_at, {:desc, DateTime})
  end

  @doc """
  Seat use, for each agent in `seats` (a map of agent to paid seats):

  - `active`: the people who used the agent in the 30 days before `now`.
  - `idle`: the people who last used the agent 30 to 90 days before `now`,
    with the time of their last row, oldest first.

  Both read the last row of each person, so no person is active and idle.

  Geared knows the number of seats, not who holds them, so a person who
  used an agent counts as a holder. The person of a row is `user.email`,
  also on hook rows (Cursor sends it). OpenCode rows carry no person.
  """
  def seats(filters, seats, now) do
    last =
      filters
      |> Map.merge(%{since: DateTime.add(now, -90 * 86_400), until: now})
      |> last_use(Map.keys(seats))
      |> Enum.group_by(& &1.agent)

    for {agent, count} <- Enum.sort(seats) do
      {active, idle} =
        last
        |> Map.get(agent, [])
        |> Enum.split_with(&(DateTime.diff(now, &1.last) < 30 * 86_400))

      %{
        agent: agent,
        seats: count,
        active: length(active),
        idle: Enum.sort_by(idle, & &1.last, DateTime)
      }
    end
  end

  @doc """
  The last row of each person with each agent in `agents`, in the filters,
  as `%{agent, person, last, interactive}`. `interactive` is true when the
  person had an interactive session of the agent (`Geared.Analytics.Modes`).
  Rows without a person do not count.
  """
  def last_use(filters, agents) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT agent, person, max(last) AS last, bool_or(interactive) AS interactive FROM rows
      WHERE events > 0 AND person IS NOT NULL AND agent = ANY($9)
      GROUP BY agent, person
      """,
      [agents]
    )
    |> Enum.map(&%{&1 | last: utc(&1.last)})
  end
end

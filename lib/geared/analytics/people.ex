defmodule Geared.Analytics.People do
  @moduledoc """
  Adoption: who uses the agents, how often and with which agent. A person
  is `user.email` from OpenTelemetry, or the account ID when the email is
  missing. Sessions without either count as `nil` (unknown).

  This module shows adoption (sessions, active days, adoption stages and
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
  alias Geared.Analytics.{Overview, Practices, Stages, Timing}

  @doc """
  The people in the filters, their rows by team, and the count of active
  people in total and for each week.

  A person used the agents when they had an active day (`active_days/2`),
  the same rule as the adoption stages (`Geared.Analytics.Stages`). So
  `active` and `weekly` count the people with an active day, and a person
  with only agent work, for example `claude -p`, does not count. `people`
  lists every person with a session, with their `active_days`, and
  `agent_only` counts the people with a session and no active day.
  """
  def people(filters) do
    tz = Geared.Analytics.timezone()

    active =
      filters |> active_days(tz) |> Enum.uniq_by(fn {_team, person, date} -> {person, date} end)

    days = Enum.frequencies_by(active, fn {_team, person, _date} -> person end)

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

    %{
      people: rows,
      active: Enum.count(Map.keys(days), &(&1 != nil)),
      agent_only: Enum.count(known, &(&1.active_days == 0)),
      weekly: weekly(filters, active, tz),
      teams:
        known
        |> Enum.group_by(& &1.team)
        |> Enum.map(fn {team, ps} ->
          %{team: team, people: length(ps), sessions: Enum.sum_by(ps, & &1.sessions)}
        end)
        |> Enum.sort_by(&(&1.team || "~"))
    }
  end

  defp utc(%NaiveDateTime{} = t), do: DateTime.from_naive!(t, "Etc/UTC")
  defp utc(t), do: t

  @doc "The people with at least one active day in the filters, the `active` of `people/1`."
  def active_people(filters) do
    filters
    |> active_days(Geared.Analytics.timezone())
    |> Enum.map(fn {_team, person, _date} -> person end)
    |> Enum.uniq()
  end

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
        WHERE interactive AND NOT coalesce(agent_started, false) AND person IS NOT NULL
          AND started_at >= $1 AND started_at < $2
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

  @doc """
  Where the people of the filters get stuck, from the telemetry, for the
  person page:

  - `calls` and `failures`: all tool calls and the failed ones, and
    `tools`, the 3 tools with the most failures (`Geared.Analytics.tool_results/1`).
  - `approvals`: the approvals by hand
    (`Geared.Analytics.Permissions.approvals_by_hand/1`).
  - `turns`: the turns that a person started in interactive sessions in
    the window, and `long_waits`: those whose answer came more than
    #{div(Timing.away(), 60)} minutes after the end of the turn, the
    threshold of `Geared.Analytics.Timing`.
  - `ended`: the turns with a known end (`end_status`, from the hook), and
    `interrupted`: those that ended with an interrupt. Without the hook,
    `ended` is 0 and the interrupts are not collected.
  """
  def stuck(filters) do
    tools = Geared.Analytics.tool_results(filters)

    [turns] =
      Rollups.all(
        "session_turns",
        filters,
        """
        SELECT count(*) AS turns, count(*) FILTER (WHERE end_status IS NOT NULL) AS ended,
          count(*) FILTER (WHERE end_status = 'interrupted') AS interrupted,
          count(*) FILTER (WHERE answer_at - ended_at > interval '#{Timing.away()} seconds') AS long_waits
        FROM rows
        WHERE interactive AND NOT coalesce(agent_started, false)
          AND started_at >= $1 AND started_at < $2
        """
      )

    Map.merge(turns, %{
      calls: Enum.sum_by(tools, & &1.calls),
      failures: Enum.sum_by(tools, & &1.failures),
      tools: tools |> Enum.filter(&(&1.failures > 0)) |> Enum.take(3),
      approvals: Geared.Analytics.Permissions.approvals_by_hand(filters)
    })
  end

  @doc """
  Adoption by team at the end of the window of the filters, from the
  stage of each person (`Geared.Analytics.Stages.people/3`). `extra`
  names more people as `{email, team}`, for example the rows of a table:

  - `stages`: how many people of the team are in each stage. A person
    counts for each team of their stage (`teams` of the stages).
  - `people`: the people of the team in an active stage (tried to daily).
  - `names`: the people in the `lapsed` and `not_started` stages, by
    stage, in name order. Only a lead or an admin opens the people page.
  - `coverage`: the people of the team roster (`team_members`) in the
    `regular` or `daily` stage, divided by the roster. `:no_roster` when
    the team has no roster.

  `everyone` is one row of the same shape for all people, each person
  once, for an org without teams. `persons` is the stage of each person,
  by lower case email.
  """
  def adoption(filters, extra \\ []) do
    rosters = rosters(filters)
    persons = Stages.people(filters, rosters, extra)

    teams =
      for {_key, p} <- persons, team <- p.teams, reduce: %{} do
        acc -> Map.update(acc, team, [p], &[p | &1])
      end

    rows =
      (Map.keys(teams) ++ Map.keys(rosters))
      |> Enum.uniq()
      |> Enum.sort_by(&{is_nil(&1), &1})
      |> Enum.map(&row(&1, Map.get(teams, &1, []), coverage(Map.get(rosters, &1), persons)))

    %{teams: rows, everyone: row(nil, Map.values(persons), :no_roster), persons: persons}
  end

  defp row(team, ps, coverage) do
    counts = Enum.frequencies_by(ps, & &1.stage)

    %{
      team: team,
      people: Enum.count(ps, &(&1.stage in Stages.active_stages())),
      stages: Map.new(Stages.stages(), &{&1, Map.get(counts, &1, 0)}),
      names:
        Map.new(~w(lapsed not_started), fn stage ->
          {stage, ps |> Enum.filter(&(&1.stage == stage)) |> Enum.map(& &1.person) |> Enum.sort()}
        end),
      coverage: coverage
    }
  end

  defp coverage(nil, _persons), do: :no_roster

  defp coverage(roster, persons),
    do: {Enum.count(roster, &(persons[&1].stage in ["regular", "daily"])), length(roster)}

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

  # The people with an active day in each week of the window, in the
  # dashboard time zone. A week starts on Monday, as `date_trunc`.
  defp weekly(filters, active, tz) do
    counts =
      active
      |> Enum.reject(fn {_team, person, _date} -> is_nil(person) end)
      |> Enum.group_by(
        fn {_team, _person, date} ->
          NaiveDateTime.new!(Date.beginning_of_week(date), ~T[00:00:00])
        end,
        fn {_team, person, _date} -> person end
      )
      |> Map.new(fn {week, people} -> {week, people |> Enum.uniq() |> length()} end)

    Repo.query!(
      "SELECT generate_series(date_trunc('week', $1::timestamptz AT TIME ZONE $3), date_trunc('week', $2::timestamptz AT TIME ZONE $3), '1 week'::interval)",
      [filters.since, filters.until, tz]
    ).rows
    |> Enum.map(fn [week] ->
      week = NaiveDateTime.truncate(week, :second)
      {week, Map.get(counts, week, 0)}
    end)
  end

  # The versioned threshold of the low confidence label (`config.exs`).
  @low_confidence Application.compile_env!(:geared, :low_confidence)
  @min_deliveries @low_confidence[:events]
  @min_hours @low_confidence[:human_hours]

  @doc """
  Leverage, Cost and Slip of each person in the filters, from
  `Geared.Analytics.Overview.by_person/1`, so a person has the same
  numbers as on the person page. Every person with a session in the
  window has a row (`Geared.Analytics.Overview.blank_person/1` without a
  delivery, human time or spend). Each row also has:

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
  The row of `numbers/2` for a person without a session in the window,
  for example a person on a roster: no delivery, human time or spend.
  """
  def blank_row(person) do
    row = Map.put(Overview.blank_person(person), :sessions, 0)
    Map.merge(row, %{previous: nil, small: small_sample(row)})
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

    rows = Overview.by_person(filters, human[{filters.since, filters.until}])
    known = MapSet.new(rows, & &1.person)

    # Every person with a session has a row, also without a delivery,
    # human time or spend.
    blank =
      for {person, _} <- sessions,
          person != nil,
          not MapSet.member?(known, person),
          do: Overview.blank_person(person)

    for row <- rows ++ blank, do: Map.put(row, :sessions, Map.get(sessions, row.person, 0))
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

  @doc """
  The medians of the ratios of the people of `team` in the filters, for
  the coaching summary of the person page: `%{leverage: %{median, people},
  cost_per_change: %{median, people}}`. Each median is over the people with
  a value, and `people` is their count. The person filter goes away, and
  the sessions without a person do not count. A nil team gives the medians
  over everyone in the teams of the filters. No rank: the result has no
  value of another person.
  """
  def medians(filters, team) do
    rows =
      %{filters | person: nil, teams: if(team, do: [team], else: filters.teams)}
      |> Overview.by_person()
      |> Enum.filter(& &1.person)

    Map.new([leverage: :ratio, cost_per_change: :spend_per_delivery], fn {metric, field} ->
      values = for r <- rows, v = Map.fetch!(r, field), v != nil, do: v
      {metric, %{median: Practices.median(values), people: length(values)}}
    end)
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
      Rollups.all(
        "session_hours",
        Map.merge(filters, %{since: DateTime.add(now, -90 * 86_400), until: now}),
        """
        SELECT agent, person, max(last) AS last FROM rows
        WHERE events > 0 AND person IS NOT NULL AND agent = ANY($9)
        GROUP BY agent, person
        """,
        [Map.keys(seats)]
      )
      |> Enum.map(&%{&1 | last: utc(&1.last)})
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
end

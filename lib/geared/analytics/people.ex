defmodule Geared.Analytics.People do
  @moduledoc """
  Adoption: who uses the agents, how often and with which agent. A person
  is `user.email` from OpenTelemetry, or the account ID when the email is
  missing. Sessions without either count as `nil` (unknown).

  This module shows adoption (sessions, active days and agents) and seat
  use. `Geared.Analytics.Supervision` has the supervision load.
  """

  import Ecto.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.{Event, SessionFacts}

  def people(filters) do
    tz = Geared.Analytics.timezone()

    rows =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT person, max(team) AS team, array_agg(DISTINCT agent) AS agents,
          count(DISTINCT root) AS sessions,
          count(DISTINCT ((hour AT TIME ZONE 'UTC') AT TIME ZONE $9)::date) AS active_days,
          max(last) AS last_active
        FROM rows WHERE events > 0 GROUP BY person
        """,
        [tz],
        hours: true
      )
      |> Enum.map(fn row ->
        %{row | agents: Enum.reject(row.agents, &is_nil/1), last_active: utc(row.last_active)}
      end)
      |> Enum.sort_by(&{is_nil(&1.person), &1.person})

    known = Enum.reject(rows, &is_nil(&1.person))

    %{
      people: rows,
      active: length(known),
      weekly: weekly(filters, tz),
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

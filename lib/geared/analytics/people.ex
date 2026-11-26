defmodule Geared.Analytics.People do
  @moduledoc """
  Adoption: who uses the agents, how often and with which agent. A person
  is `user.email` from OpenTelemetry, or the account ID when the email is
  missing. Sessions without either count as `nil` (unknown).

  This module shows adoption only: sessions, active days and agents. Ratio,
  Friction and Slip stay at team level.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.Event

  def people(filters) do
    tz = Geared.Analytics.timezone()

    rows =
      from(e in Event,
        where: e.source == "otel" and not is_nil(e.session_id),
        group_by: selected_as(:person),
        select: %{
          person: selected_as(person_sql(e.attributes), :person),
          team: max(team_sql(e.attributes)),
          agents: fragment("array_agg(DISTINCT ?)", e.agent),
          sessions: count(e.session_id, :distinct),
          active_days:
            fragment(
              "count(DISTINCT ((? AT TIME ZONE 'UTC') AT TIME ZONE ?)::date)",
              e.time,
              ^tz
            ),
          last_active: max(e.time)
        }
      )
      |> scope(filters)
      |> Repo.all()
      |> Enum.map(fn row -> %{row | agents: Enum.reject(row.agents, &is_nil/1)} end)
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

  # Distinct people for each week of the window, in the dashboard time zone.
  defp weekly(filters, tz) do
    counts =
      from(e in Event,
        where: e.source == "otel" and not is_nil(person_sql(e.attributes)),
        group_by: selected_as(:week),
        select: {
          selected_as(
            type(
              fragment("date_trunc('week', (? AT TIME ZONE 'UTC') AT TIME ZONE ?)", e.time, ^tz),
              :naive_datetime_usec
            ),
            :week
          ),
          fragment("count(DISTINCT ?)", person_sql(e.attributes))
        }
      )
      |> scope(filters)
      |> Repo.all()
      |> Map.new(fn {week, n} -> {NaiveDateTime.truncate(week, :second), n} end)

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
  For the session loom.
  """
  def loom(filters) do
    sessions =
      from(e in Event,
        where: e.source == "otel" and not is_nil(e.session_id),
        group_by: [e.session_id, selected_as(:person)],
        select: %{
          id: e.session_id,
          person: selected_as(person_sql(e.attributes), :person),
          agent: max(e.agent),
          start: min(e.time),
          finish: max(e.time)
        }
      )
      |> scope(filters)
      |> Repo.all()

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
  def pull_requests(person) do
    sessions =
      from(e in Event,
        where: e.source == "otel" and person_sql(e.attributes) == ^person,
        distinct: true,
        select: e.session_id
      )

    from(p in Geared.Outcomes.PullRequest,
      join: e in Event,
      on: e.kind == "pull_request" and fragment("?->>'url'", e.data) == p.url,
      where: e.session_id in subquery(sessions),
      distinct: p.id,
      order_by: [p.id, desc: p.opened_at],
      select: p
    )
    |> Repo.all()
    |> Enum.sort_by(& &1.opened_at, {:desc, DateTime})
  end
end

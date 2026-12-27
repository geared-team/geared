defmodule Geared.Analytics.Freshness do
  @moduledoc "Finds the latest activity for the organization or a filtered view."
  import Ecto.Query
  alias Geared.{Analytics, Repo, Rollups}
  alias Geared.Activity.Event

  def organization(now) do
    zone = Analytics.timezone()
    events = from e in Event, where: not is_nil(e.kind)
    # Compare with the same hour yesterday, with an hour of tolerance.
    yesterday =
      from e in events,
        where:
          e.time >= ^DateTime.add(now, -25, :hour) and e.time < ^DateTime.add(now, -23, :hour)

    Repo.one!(
      from e in events,
        select: %{
          at: type(max(e.time), :naive_datetime_usec),
          local: fragment("(? AT TIME ZONE 'UTC') AT TIME ZONE ?", max(e.time), ^zone),
          today: fragment("(?::timestamptz AT TIME ZONE ?)::date", ^now, ^zone),
          active: exists(yesterday)
        }
    )
  end

  def view(now, filters) do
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
        [Analytics.timezone(), now]
      )

    row
  end
end

defmodule Geared.Analytics.SeatCost do
  @moduledoc """
  The seat cost of a window: the part of the paid seats (`Geared.Seats`)
  that belongs to the window and to the view of the filters. One rule for
  every view, for each agent with a price:

      seats × price × months × share

  - The price is for one seat and one calendar month, as on the invoice.
    `months` adds, for each calendar month that the window touches, the
    time of the window in that month divided by the length of that month.
    Months are in the dashboard time zone. So a whole month gives exactly
    the price, and November 1 to 15 gives half of it.
  - The active people of an agent are the people with an interactive
    session of the agent in the window (`Geared.Analytics.People.last_use/2`).
  - The share is the active people of the view divided by the active
    people of the organization in the same window. So a team view gets
    the share of its people, and a person view gets 1 / active people.
  - A view without a team filter and without a person filter is the
    organization. Its share is 1, also when nobody used the agent, because
    the seats cost the same. Another view gets 0 when nobody in the
    organization used the agent.
  - With an agent filter, only that agent counts.

  OpenCode sends no person, so it has no active people. Only the
  organization view has its seat cost.
  """

  alias Geared.Repo
  alias Geared.Analytics.People

  @doc """
  The seat cost in USD of the window and view of `filters`, from `seats`
  (`Geared.Seats.priced/0`). Nil when no agent of the view has a price.
  """
  def cost(filters, seats \\ Geared.Seats.priced()) do
    case Enum.filter(seats, &(filters[:agent] in [nil, &1.agent])) do
      [] ->
        nil

      seats ->
        agents = Enum.map(seats, & &1.agent)
        org? = filters.teams == :all and is_nil(filters[:person])
        view = active(filters, agents)

        org =
          if org?, do: view, else: active(Map.merge(filters, %{teams: :all, person: nil}), agents)

        months = months(filters.since, filters.until)

        Enum.sum_by(seats, fn s ->
          s.count * s.price * months * share(org?, view[s.agent] || 0, org[s.agent] || 0)
        end)
    end
  end

  @doc """
  The calendar months from `since` to `until`: for each local month that
  the window touches, the part of that month inside the window. Postgres
  converts the times, so Geared needs no time zone database.
  """
  def months(since, until) do
    %{rows: [[months]]} =
      Repo.query!(
        """
        SELECT coalesce(sum(
          extract(epoch FROM least($2, m_end) - greatest($1, m_start)) / extract(epoch FROM m_end - m_start)
        ), 0)::float8
        FROM (
          SELECT m AT TIME ZONE $3 AS m_start, (m + interval '1 month') AT TIME ZONE $3 AS m_end
          FROM generate_series(
            date_trunc('month', $1::timestamptz AT TIME ZONE $3),
            date_trunc('month', $2::timestamptz AT TIME ZONE $3),
            interval '1 month'
          ) m
        ) months
        WHERE m_end > $1 AND m_start < $2
        """,
        [since, until, Geared.Analytics.timezone()]
      )

    months
  end

  defp share(true, _view, _org), do: 1.0
  defp share(false, _view, 0), do: 0.0
  defp share(false, view, org), do: view / org

  # The count of active people of each agent.
  defp active(filters, agents) do
    filters
    |> People.last_use(agents)
    |> Enum.filter(& &1.interactive)
    |> Enum.frequencies_by(& &1.agent)
  end
end

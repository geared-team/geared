defmodule Geared.Analytics.SeatCost do
  @moduledoc """
  The seat cost of a window: the part of the paid seats (`Geared.Seats`)
  that belongs to the window and to the view of the filters. One rule for
  every view, for each agent with a price:

      seats × price × window days / (365.25 / 12) × share

  - The price is for one seat and one month. A month is 365.25 / 12 days,
    so a window of any length gets its part of the monthly price.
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

  alias Geared.Analytics.People

  @month 365.25 / 12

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

        months = DateTime.diff(filters.until, filters.since) / 86_400 / @month

        Enum.sum_by(seats, fn s ->
          s.count * s.price * months * share(org?, view[s.agent] || 0, org[s.agent] || 0)
        end)
    end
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

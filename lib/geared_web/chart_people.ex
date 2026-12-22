defmodule GearedWeb.ChartPeople do
  @moduledoc "One row per person, using the same time intervals as Attention and Adoption."
  alias Geared.Analytics.{Overview, Supervision, Timing}

  def rows(filters) do
    human = Timing.human_seconds(filters)
    activity = Map.new(Supervision.load(filters, human), &{&1.person, &1})
    outcomes = Map.new(Overview.by_person(filters, human), &{&1.person, &1})

    names =
      (Map.keys(activity) ++ Map.keys(outcomes))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()
      |> Enum.sort()

    for person <- names do
      summary = Map.get_lazy(outcomes, person, fn -> Overview.blank_person(person) end)
      time = Map.get(activity, person, %{team: nil, agent_hours: 0.0})
      Map.merge(summary, Map.take(time, [:team, :agent_hours]))
    end
  end
end

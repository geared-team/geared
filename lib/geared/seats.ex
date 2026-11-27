defmodule Geared.Seats do
  @moduledoc """
  The number of paid seats of each agent, for the whole organization, and
  the monthly price of one seat in USD. An admin enters them on the
  settings page. A blank or zero count removes the agent from the seat
  report. A blank price means no price, so the agent has no seat cost
  (`Geared.Analytics.SeatCost`).
  """

  import Ecto.Query
  alias Geared.Repo
  alias Geared.Seats.Seat

  @agents ~w(claude_code codex cursor gemini_cli opencode)a
  @prices Map.new(@agents, &{&1, :"#{&1}_price"})

  def agents, do: Enum.map(@agents, &Atom.to_string/1)

  @doc "The form field of the price of `agent`."
  def price_field(agent), do: Map.fetch!(@prices, String.to_existing_atom(agent))

  @doc "The seats of each agent that has seats, as a map of agent to count."
  def counts, do: Repo.all(from s in Seat, select: {s.agent, s.count}) |> Map.new()

  @doc "The agents with seats and a price, as a list of `%{agent, count, price}`."
  def priced do
    Repo.all(
      from s in Seat,
        where: not is_nil(s.price_usd),
        order_by: s.agent,
        select: %{agent: s.agent, count: s.count, price: s.price_usd}
    )
  end

  @doc "A changeset for the seat form. Without params, it has the stored counts and prices."
  def change(params \\ nil) do
    types =
      Map.new(@agents, &{&1, :integer})
      |> Map.merge(Map.new(Map.values(@prices), &{&1, :float}))

    {%{}, types}
    |> Ecto.Changeset.cast(params || stored(), Map.keys(types))
    |> then(fn changeset ->
      Enum.reduce(@agents, changeset, fn agent, cs ->
        cs
        |> Ecto.Changeset.validate_number(agent, greater_than_or_equal_to: 0)
        |> Ecto.Changeset.validate_number(@prices[agent], greater_than: 0)
      end)
    end)
  end

  defp stored do
    Repo.all(Seat)
    |> Enum.flat_map(&[{&1.agent, &1.count}, {"#{&1.agent}_price", &1.price_usd}])
    |> Map.new()
  end

  @doc "Saves the counts and prices in `params`. Returns `{:ok, counts}` or `{:error, changeset}`."
  def save(params) do
    with {:ok, data} <- Ecto.Changeset.apply_action(change(params), :update) do
      now = DateTime.utc_now(:second)

      Repo.transaction(fn ->
        for key <- @agents, agent = Atom.to_string(key) do
          price = data[@prices[key]]

          case data[key] do
            n when is_integer(n) and n > 0 ->
              Repo.insert!(
                %Seat{
                  agent: agent,
                  count: n,
                  price_usd: price,
                  inserted_at: now,
                  updated_at: now
                },
                on_conflict: [set: [count: n, price_usd: price, updated_at: now]],
                conflict_target: :agent
              )

            _blank_or_zero ->
              Repo.delete_all(from s in Seat, where: s.agent == ^agent)
          end
        end
      end)

      {:ok, counts()}
    end
  end
end

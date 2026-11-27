defmodule Geared.Seats do
  @moduledoc """
  The number of paid seats of each agent, for the whole organization. An
  admin enters them on the settings page. A blank or zero count removes the
  agent from the seat report.
  """

  import Ecto.Query
  alias Geared.Repo
  alias Geared.Seats.Seat

  @agents ~w(claude_code codex cursor gemini_cli opencode)a

  def agents, do: Enum.map(@agents, &Atom.to_string/1)

  @doc "The seats of each agent that has seats, as a map of agent to count."
  def counts, do: Repo.all(from s in Seat, select: {s.agent, s.count}) |> Map.new()

  @doc "A changeset for the seat form. Without params, it has the stored counts."
  def change(params \\ nil) do
    {%{}, Map.new(@agents, &{&1, :integer})}
    |> Ecto.Changeset.cast(params || counts(), @agents)
    |> then(fn changeset ->
      Enum.reduce(@agents, changeset, fn agent, cs ->
        Ecto.Changeset.validate_number(cs, agent, greater_than_or_equal_to: 0)
      end)
    end)
  end

  @doc "Saves the counts in `params`. Returns `{:ok, counts}` or `{:error, changeset}`."
  def save(params) do
    with {:ok, data} <- Ecto.Changeset.apply_action(change(params), :update) do
      now = DateTime.utc_now(:second)

      Repo.transaction(fn ->
        for key <- @agents, agent = Atom.to_string(key) do
          case data[key] do
            n when is_integer(n) and n > 0 ->
              Repo.insert!(%Seat{agent: agent, count: n, inserted_at: now, updated_at: now},
                on_conflict: [set: [count: n, updated_at: now]],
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

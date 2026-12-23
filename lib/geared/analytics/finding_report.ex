defmodule Geared.Analytics.FindingReport do
  @moduledoc """
  Shares ranked findings across pages on one node. Filters include the exact
  UTC bounds, visibility and comparison step. A PostgreSQL snapshot identifies
  the transactions visible to the report. Unrelated writes can also cause a miss.
  """

  use Agent

  alias Geared.{Accounts, Analytics, Repo}
  alias Geared.Accounts.{Scope, User}
  alias Geared.Activity.Prices

  @capacity 32

  def start_link(_opts), do: Agent.start_link(fn -> [] end, name: __MODULE__)

  def load(scope, filters) do
    selection = {Repo.get_dynamic_repo(), filters}

    # Wait outside the connection pool. Each reader checks access after the
    # calculation, so a role change during a slow query takes effect too.
    :global.trans(
      {{__MODULE__, selection}, self()},
      fn ->
        {:ok, findings} =
          Repo.transact(
            fn ->
              key =
                {selection, revision(), Date.utc_today(), Analytics.timezone(),
                 Prices.fingerprint(), Application.get_env(:geared, :cheaper_models, %{})}

              {:ok, cached(key, filters)}
            end,
            timeout: :timer.minutes(2)
          )

        if authorized?(scope, filters), do: {:ok, findings}, else: {:error, :forbidden}
      end,
      [node()]
    )
  end

  defp revision do
    if Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox do
      # Sandbox writes stay in the outer transaction and never advance its snapshot.
      Repo.query!("""
      SELECT txid_current(), sum(n_tup_ins + n_tup_upd + n_tup_del)
      FROM pg_stat_xact_user_tables
      """).rows
    else
      Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY")
      Repo.query!("SELECT pg_current_snapshot()::text").rows
    end
  end

  defp cached(key, filters) do
    entry = Agent.get(__MODULE__, &List.keyfind(&1, key, 0))
    :telemetry.execute([:geared, :analytics, :findings], %{count: 1}, %{hit: entry != nil})

    case entry do
      nil ->
        findings = Analytics.Trim.area_findings(filters)
        Agent.update(__MODULE__, &Enum.take([{key, findings} | &1], @capacity))
        findings

      {^key, findings} ->
        findings
    end
  end

  defp authorized?(%Scope{user: nil}, filters),
    do: not Accounts.users?() and filters.visible == :all

  defp authorized?(%Scope{user: user}, filters) do
    level = if filters.person, do: :person, else: :team

    with %User{} = current <- Repo.get(User, user.id),
         {:ok, access} <-
           Accounts.analytics_filters(
             Scope.for_user(current),
             %{"person" => filters.person},
             level
           ) do
      access.visible == filters.visible and access.person == filters.person
    else
      _ -> false
    end
  end
end

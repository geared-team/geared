defmodule Geared.Analytics.Readiness do
  @moduledoc "Checks chart inputs without rebuilding sessions or counting the backlog."

  import Ecto.Query
  alias Geared.Activity.{Event, Prices}
  alias Geared.Analytics.Query
  alias Geared.{Repo, Rollups}

  def pending? do
    Repo.exists?("rollup_queue") or not Rollups.backfilled?()
  end

  def pricing(filters) do
    # Limit the indexed (kind, time) scan before filtering for a sparse team or person.
    recent =
      from e in Event,
        where: e.kind == "request" and e.time >= ^filters.since and e.time < ^filters.until,
        order_by: [desc: e.time],
        limit: 500,
        select: %{
          kind: e.kind,
          time: e.time,
          data: e.data,
          attributes: e.attributes,
          agent: e.agent
        }

    scoped =
      recent
      |> subquery()
      |> Query.access(filters)
      |> select([r], {r.kind, r.time, r.agent, r.attributes, r.data})

    {sql, params} = Repo.to_sql(:all, scoped)

    %{rows: requests} =
      Repo.query!(
        """
        WITH e(kind, time, agent, attributes, data) AS (#{sql}), pr AS (#{Prices.sql()})
        SELECT e.data->>'model', #{Prices.cost_sql("e", "pr")}
        FROM e #{Prices.join_sql("e", "pr")}
        """,
        params
      )

    missing = for [model, nil] <- requests, uniq: true, do: model || "Unknown model"

    %{checked: length(requests), missing: missing}
  end
end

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
          time: e.time,
          data: e.data,
          attributes: e.attributes,
          agent: e.agent
        }

    requests =
      recent
      |> subquery()
      |> Query.access(filters)
      |> select([r], {r.data, r.time})
      |> Repo.all()

    missing =
      for {data, time} <- requests,
          is_nil(Prices.reported(data)),
          model = data["model"] || "Unknown model",
          is_nil(Prices.estimate(model, %{}, DateTime.to_date(time))),
          uniq: true,
          do: model

    %{checked: length(requests), missing: missing}
  end
end

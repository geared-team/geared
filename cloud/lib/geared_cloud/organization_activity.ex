defmodule GearedCloud.OrganizationActivity do
  @moduledoc "Aggregate report visits and chart use for the Cloud operator."
  use Ecto.Schema
  import Ecto.Query
  alias Geared.Repo
  alias GearedCloud.{AuditEvent, Invitation, Organization}

  @schema_prefix "public"
  schema "organization_activity_totals" do
    belongs_to :org, Organization
    field :metric, :string
    field :first_at, :utc_datetime
    field :last_at, :utc_datetime
    field :visits, :integer
    field :drills, :integer
  end

  def record(org, metric, visit, drill, now) do
    update =
      from t in __MODULE__,
        update: [
          inc: [visits: ^visit, drills: ^drill],
          set: [
            first_at: fragment("LEAST(?, ?)", t.first_at, type(^now, :utc_datetime)),
            last_at: fragment("GREATEST(?, ?)", t.last_at, type(^now, :utc_datetime))
          ]
        ]

    Repo.insert_all(
      __MODULE__,
      [%{org_id: org, metric: metric, visits: visit, drills: drill, first_at: now, last_at: now}],
      conflict_target: [:org_id, :metric],
      on_conflict: update
    )
  end

  def funnel do
    opened = from a in AuditEvent, where: a.action == :opened, select: a.org_id
    activated = from t in __MODULE__, where: t.metric == "activation", select: t.org_id

    Repo.one!(
      from i in Invitation,
        where: i.delivery == :submitted or not is_nil(i.accepted_at),
        left_join: o in Organization,
        on: o.request_id == i.request_id,
        select: %{
          invited: count(i.request_id, :distinct),
          accepted: filter(count(i.request_id, :distinct), not is_nil(i.accepted_at)),
          opened:
            filter(count(o.id, :distinct), not is_nil(i.accepted_at) and o.id in subquery(opened)),
          activated:
            filter(
              count(o.id, :distinct),
              not is_nil(i.accepted_at) and o.id in subquery(opened) and
                o.id in subquery(activated)
            )
        }
    )
  end

  def details(id, usage) do
    rows =
      Repo.all(
        from t in __MODULE__,
          where: t.org_id == ^id,
          order_by: [desc: t.drills, desc: t.visits, asc: t.metric]
      )

    totals = Map.new(rows, &{&1.metric, &1})
    first = if row = totals["activation"], do: row.first_at
    last = if row = totals["report"], do: row.last_at

    quiet =
      usage != nil and not usage.stale? and usage.last_payload != nil and first != nil and
        last != nil and DateTime.diff(DateTime.utc_now(), last) >= 7 * 86400

    %{
      first: first,
      last: last,
      quiet?: quiet,
      charts: Enum.filter(rows, &String.starts_with?(&1.metric, "chart:"))
    }
  end
end

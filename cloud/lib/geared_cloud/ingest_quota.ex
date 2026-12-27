defmodule GearedCloud.IngestQuota do
  @moduledoc "The request limit shared by all ingest tokens in one Cloud organization."
  import Ecto.Changeset
  import Ecto.Query
  alias Geared.{Repo, Tenant}
  alias GearedCloud.Organization

  def limit!(id) do
    Repo.one!(from o in Organization, where: o.id == ^id, select: o.ingest_requests_per_minute)
  end

  def current do
    id = Tenant.id()
    limit = Tenant.run(nil, fn -> limit!(id) end)
    Map.put(GearedWeb.IngestAuth.organization_usage(id), :limit, limit)
  end

  def changeset(org, attrs) do
    org
    |> cast(attrs, [:ingest_requests_per_minute])
    |> validate_required([:ingest_requests_per_minute])
    |> validate_number(:ingest_requests_per_minute,
      greater_than: 0,
      less_than_or_equal_to: 2_147_483_647
    )
  end
end

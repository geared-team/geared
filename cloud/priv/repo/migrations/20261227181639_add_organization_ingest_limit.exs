defmodule Geared.Repo.Migrations.AddOrganizationIngestLimit do
  use Ecto.Migration

  def change do
    alter table(:organizations) do
      add :ingest_requests_per_minute, :integer, null: false, default: 6000
    end

    create constraint(:organizations, :positive_ingest_limit,
             check: "ingest_requests_per_minute > 0"
           )
  end
end

defmodule Geared.Repo.Migrations.CreateOrganizationActivityTotals do
  use Ecto.Migration

  def change do
    create table(:organization_activity_totals) do
      add :org_id, references(:organizations, on_delete: :delete_all), null: false
      add :metric, :string, null: false
      add :first_at, :utc_datetime, null: false
      add :last_at, :utc_datetime, null: false
      add :visits, :bigint, null: false
      add :drills, :bigint, null: false
    end

    create unique_index(:organization_activity_totals, [:org_id, :metric])
  end
end

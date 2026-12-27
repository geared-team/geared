defmodule Geared.Repo.Migrations.CreateOrganizationsAndMemberships do
  use Ecto.Migration

  def change do
    create table(:organizations) do
      add :name, :string, null: false
      add :slug, :string, null: false
      add :request_id, references(:cloud_access_requests)
      timestamps(type: :utc_datetime)
    end

    create unique_index(:organizations, [:slug])
    create unique_index(:organizations, [:request_id])

    create table(:memberships) do
      add :org_id, references(:organizations), null: false
      add :email, :citext, null: false
      add :role, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:memberships, [:org_id, :email])
    create index(:memberships, [:email])

    execute(
      "INSERT INTO organizations (name, slug, inserted_at, updated_at) VALUES ('Original organization', 'original', now(), now())",
      "DELETE FROM organizations WHERE slug='original'"
    )

    execute(
      """
      INSERT INTO memberships (org_id, email, role, inserted_at, updated_at)
      SELECT o.id, u.email, u.role, now(), now() FROM users u CROSS JOIN organizations o WHERE o.slug='original'
      """,
      "DELETE FROM memberships WHERE org_id IN (SELECT id FROM organizations WHERE slug='original')"
    )
  end
end

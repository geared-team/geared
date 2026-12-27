defmodule Geared.Repo.Migrations.CreateWaitlistEntries do
  use Ecto.Migration

  def change do
    create table(:cloud_waitlist) do
      add :contact_id, :string, null: false
      add :email, :string
      add :event_time, :bigint, null: false
      add :request_id, references(:cloud_access_requests)
    end

    create unique_index(:cloud_waitlist, [:contact_id])
  end
end
